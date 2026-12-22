import Accelerate
import CoreMedia
import Foundation

/// How loud some audio is, in dB below full scale: 0 is the loudest a sample
/// can be, and every number is negative.
nonisolated struct AudioLevel: Equatable, Sendable {
    /// Digital silence, and anything quieter than 24-bit audio can hold.
    static let floor: Float = -144

    /// The loudest sample.
    var peak = Self.floor
    /// The average power, closer to how loud it sounds.
    var rms = Self.floor
}

nonisolated extension AudioLevel {
    /// Reads linear PCM, Float32 or Int16. Every channel counts, so it makes
    /// no difference whether they are interleaved or one after the other. The
    /// samples are only read, where they are. Nil when there is nothing to
    /// read, or the buffer holds broken numbers.
    init?(_ sample: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let pcm = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              pcm.mFormatID == kAudioFormatLinearPCM,
              pcm.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let data = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let isFloat = pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard (isFloat && pcm.mBitsPerChannel == 32)
                || (pcm.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && pcm.mBitsPerChannel == 16) else { return nil }
        let sampleSize = isFloat ? MemoryLayout<Float>.size : MemoryLayout<Int16>.size

        var loudest: Float = 0
        var energy = 0.0
        var count = 0
        // The channels of planar audio can sit in memory blocks of their own.
        let length = CMBlockBufferGetDataLength(data)
        var offset = 0
        while offset < length {
            var available = 0
            var bytes: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(data, atOffset: offset, lengthAtOffsetOut: &available,
                                              totalLengthOut: nil, dataPointerOut: &bytes) == kCMBlockBufferNoErr,
                  let bytes, available >= sampleSize else { break }
            let samples = available / sampleSize
            let block = isFloat
                ? Self.measure(UnsafeRawPointer(bytes).assumingMemoryBound(to: Float.self), count: samples)
                : Self.measure(UnsafeRawPointer(bytes).assumingMemoryBound(to: Int16.self), count: samples)
            loudest = max(loudest, block.peak)
            energy += block.energy
            count += samples
            offset += samples * sampleSize
        }
        guard count > 0, loudest.isFinite, energy.isFinite else { return nil }
        peak = Self.decibels(loudest)
        rms = Self.decibels(Float((energy / Double(count)).squareRoot()))
    }

    private static func measure(_ samples: UnsafePointer<Float>, count: Int) -> (peak: Float, energy: Double) {
        var peak: Float = 0
        var meanSquare: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(count))
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(count))
        return (peak, Double(meanSquare) * Double(count))
    }

    private static func measure(_ samples: UnsafePointer<Int16>, count: Int) -> (peak: Float, energy: Double) {
        var peak: Float = 0
        var energy = 0.0
        for index in 0..<count {
            let value = Float(samples[index]) / 32_768
            peak = max(peak, abs(value))
            energy += Double(value * value)
        }
        return (peak, energy)
    }

    private static func decibels(_ amplitude: Float) -> Float {
        amplitude > 0 ? max(floor, 20 * log10(amplitude)) : floor
    }
}

/// The microphone's level since someone last looked. About a hundred buffers
/// a second are measured on the recording queue; the recording bar looks ten
/// times a second, and gets the loudest of what came in between.
nonisolated final class MicrophoneLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var loudest: AudioLevel?

    func measure(_ sample: CMSampleBuffer) {
        guard let level = AudioLevel(sample) else { return }
        lock.lock()
        defer { lock.unlock() }
        loudest = AudioLevel(peak: max(level.peak, loudest?.peak ?? AudioLevel.floor),
                             rms: max(level.rms, loudest?.rms ?? AudioLevel.floor))
    }

    /// The loudest since the last call. Nil when no audio came in at all.
    func takeLoudest() -> AudioLevel? {
        lock.lock()
        defer { lock.unlock() }
        defer { loudest = nil }
        return loudest
    }
}

/// Notices a microphone nothing is heard from: muted, turned down, or not
/// the one the presenter speaks into.
nonisolated struct MicrophoneSilenceDetector: Equatable, Sendable {
    /// Speech peaks well above this even from across a room. A muted
    /// microphone, and most quiet rooms, stay below it.
    static let threshold: Float = -50
    /// Recorded seconds without a sound before the warning, as long as the
    /// take has none yet: whoever narrates starts right away, and a take that
    /// has just begun is easy to start over.
    static let limitAtStart: TimeInterval = 6
    /// The same once something was heard. Presenters also stop talking for a
    /// while.
    static let limitMidTake: TimeInterval = 20

    private(set) var isSilent = false
    private(set) var hasHeardSound = false
    private var lastSound: TimeInterval = 0

    /// - Parameters:
    ///   - peak: The loudest sample since the last call, nil when no audio
    ///     came in, which is just as silent.
    ///   - recordedSeconds: How much of the take is recorded so far. It
    ///     stands still while the take is paused, so a pause never counts.
    mutating func update(peak: Float?, recordedSeconds: TimeInterval) {
        if let peak, peak >= Self.threshold {
            hasHeardSound = true
            lastSound = recordedSeconds
            isSilent = false
        } else {
            isSilent = recordedSeconds - lastSound >= (hasHeardSound ? Self.limitMidTake : Self.limitAtStart)
        }
    }
}

/// What the recording bar shows about the take's microphone.
nonisolated struct MicrophoneState: Equatable, Sendable {
    /// From 0 to 1, for a meter.
    var level = 0.0
    /// Nothing has been heard for a while.
    var isSilent = false

    init(level: Double = 0, isSilent: Bool = false) {
        self.level = level
        self.isSilent = isSilent
    }

    /// The range a meter shows starts at -60 dB, about where a quiet room is.
    init(_ sound: AudioLevel?, isSilent: Bool) {
        self.init(level: min(1, max(0, Double((sound?.rms ?? AudioLevel.floor) + 60) / 60)), isSilent: isSilent)
    }
}

/// Follows the microphone of the running take. It only listens: the take goes
/// on whatever is heard, and no sample is changed.
@MainActor
final class MicrophoneWatch {
    /// Fed from the recording queue.
    nonisolated let meter = MicrophoneLevelMeter()

    private var detector = MicrophoneSilenceDetector()
    private var timer: Timer?
    private let recordedSeconds: () -> TimeInterval
    private let onChange: (MicrophoneState) -> Void

    /// Not one sound came from the microphone, for long enough to say so.
    var heardNothing: Bool { detector.isSilent && !detector.hasHeardSound }

    /// `onChange` is called about ten times a second between `start()` and
    /// `stop()`, also while the take is paused: whoever fixes the microphone
    /// during a pause sees that it works.
    init(recordedSeconds: @escaping () -> TimeInterval, onChange: @escaping (MicrophoneState) -> Void) {
        self.recordedSeconds = recordedSeconds
        self.onChange = onChange
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func look() {
        let sound = meter.takeLoudest()
        detector.update(peak: sound?.peak, recordedSeconds: recordedSeconds())
        onChange(MicrophoneState(sound, isSilent: detector.isSilent))
    }
}
