import Accelerate
import AudioToolbox
import CoreMedia

/// Writes a voice-over while it is spoken. The file can be read at any moment,
/// so a crash or an empty battery keeps what was said until then.
///
/// The microphone runs before the recording starts and after it ended; only
/// what is said in between is kept, everything else just moves the level.
nonisolated final class VoiceoverWriter: @unchecked Sendable {
    static let sampleRate = 48_000.0

    enum WriterError: Error { case cannotCreate(OSStatus) }

    /// What is known of the microphone and the file so far.
    struct Status {
        /// Host time at which samples last arrived; nil before the first.
        var lastArrival: Double?
        /// The loudest sample since the last time someone asked, 0 to 1.
        var peak: Float = 0
        /// Whether any sample was not zero. A microphone that is muted or
        /// broken sends zeros, and nothing else ever is that quiet.
        var hasSignal = false
        /// Host time of the file's first sample, and how long the file is.
        var fileStart: Double?
        var length = 0.0
        /// The disk is full, for one.
        var cannotWrite = false
    }

    let url: URL
    /// Where samples have to be handed in.
    let queue = DispatchQueue(label: "macshot.voiceover", qos: .userInitiated)
    private let lock = NSLock()
    private var shared = Status()

    // On `queue`.
    private var file: AudioFileID?
    /// Host time from which on samples are kept.
    private var opening: Double?
    private var frames = 0
    /// Host time at which the last samples ended.
    private var reached = 0.0
    /// Shorter gaps and overlaps are only timestamps that jitter.
    private static let jitter = 0.02
    /// The longest gap that is filled in: more is a clock that jumped.
    private static let longestGap = 60.0

    init(url: URL) throws {
        self.url = url
        var format = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        let created = AudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &format, .eraseFile, &file)
        guard created == noErr, let file else { throw WriterError.cannotCreate(created) }
        // The file says how long it is after every write, not only once it is
        // closed.
        var defers: UInt32 = 0
        AudioFileSetProperty(file, kAudioFilePropertyDeferSizeUpdates, UInt32(MemoryLayout<UInt32>.size), &defers)
    }

    deinit { if let file { AudioFileClose(file) } }

    /// Keeps what is said from this host time on.
    func begin(at host: Double) {
        queue.async { if self.opening == nil { self.opening = host } }
    }

    /// Takes in samples stamped with the host's clock: one channel of Float32
    /// at 48 kHz. Call it on `queue`.
    func append(_ sample: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let data = sample.dataBuffer, sample.presentationTimeStamp.isNumeric else { return }
        var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / MemoryLayout<Float>.size)
        guard !samples.isEmpty, samples.withUnsafeMutableBytes({
            CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }) == kCMBlockBufferNoErr else { return }
        let peak = vDSP.maximumMagnitude(samples)
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        update { status in
            status.lastArrival = now
            if peak.isFinite { status.peak = max(status.peak, min(1, peak)) }
            if peak > 0 { status.hasSignal = true }
        }
        keep(samples, at: sample.presentationTimeStamp.seconds)
    }

    private func keep(_ samples: [Float], at time: Double) {
        guard let opening, file != nil else { return }
        let end = time + Double(samples.count) / Self.sampleRate
        // Said before it began.
        guard end > opening else { return }
        if frames == 0 {
            // The recording starts with it even if the microphone was late.
            let start = min(time, opening)
            reached = start
            update { $0.fileStart = start }
        }
        let gap = time - reached
        var dropped = 0
        if gap > Self.jitter, gap < Self.longestGap {
            write([Float](repeating: 0, count: Int((gap * Self.sampleRate).rounded())))
        } else if gap < -Self.jitter {
            dropped = min(samples.count, Int((-gap * Self.sampleRate).rounded()))
        }
        if dropped < samples.count { write(dropped == 0 ? samples : Array(samples[dropped...])) }
        reached = max(reached, end)
    }

    private func write(_ samples: [Float]) {
        guard let file, !samples.isEmpty else { return }
        var scaled = [Float](repeating: 0, count: samples.count)
        var factor: Float = 32_767, low: Float = -32_768, high: Float = 32_767
        vDSP_vsmul(samples, 1, &factor, &scaled, 1, vDSP_Length(samples.count))
        vDSP_vclip(scaled, 1, &low, &high, &scaled, 1, vDSP_Length(samples.count))
        var words = [Int16](repeating: 0, count: samples.count)
        vDSP_vfixr16(scaled, 1, &words, 1, vDSP_Length(samples.count))
        var count = UInt32(words.count * 2)
        guard AudioFileWriteBytes(file, false, Int64(frames * 2), &count, &words) == noErr, count == words.count * 2 else {
            update { $0.cannotWrite = true }
            return
        }
        frames += words.count
        let length = Double(frames) / Self.sampleRate
        update { $0.length = length }
    }

    private func update(_ change: (inout Status) -> Void) {
        lock.lock()
        change(&shared)
        lock.unlock()
    }

    /// What is known by now. The peak starts over.
    func status() -> Status {
        lock.lock()
        defer { shared.peak = 0; lock.unlock() }
        return shared
    }

    /// Closes the file. Samples that still arrive are ignored.
    func finish() {
        queue.sync {
            if let file { AudioFileClose(file) }
            file = nil
        }
    }

    /// Closes the file and removes it.
    func discard() {
        finish()
        try? FileManager.default.removeItem(at: url)
    }
}
