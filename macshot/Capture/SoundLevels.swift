import Accelerate
import AVFoundation

/// How loud a sound is over time: enough to find speech in it and to draw its
/// waveform, in a few hundred kilobytes an hour. Computed by streaming the
/// file once, off the main thread.
nonisolated struct SoundLevels: Sendable, Equatable {
    /// Windows per second of media.
    static let rate = 50.0
    /// Loudest sample of each window, over all channels, from time 0 of the file.
    var peaks: [Float]
    /// Level (RMS) of each window in the band voices are in, without rumble
    /// and hiss.
    var voice: [Float]

    var duration: Double { Double(peaks.count) / Self.rate }

    /// The loudest sample between two moments of the media.
    func peak(from start: Double, to end: Double) -> Float {
        let first = max(0, Int((start * Self.rate).rounded(.down)))
        let last = min(peaks.count, max(first + 1, Int((end * Self.rate).rounded(.up))))
        guard first < last else { return 0 }
        return peaks.withUnsafeBufferPointer { vDSP.maximum($0[first..<last]) }
    }

    /// Samples per second it is measured at: voices end well below 8 kHz.
    private static let analysisRate = 16_000

    enum ReadError: Error { case unreadable }

    /// Reads one audio track, or several added up. Samples keep their place on
    /// the file's clock: a track that starts late begins with silence.
    static func read(_ tracks: [AVAssetTrack], of asset: AVAsset, isCancelled: () -> Bool = { false }) throws -> SoundLevels {
        // Turning stereo into mono would add 3 dB to whatever is in both.
        let channels = tracks.contains { channelCount(of: $0) > 1 } ? 2 : 1
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: analysisRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ReadError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ReadError.unreadable }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var meter = Meter(sampleRate: Double(analysisRate), channels: channels)
        while true {
            if isCancelled() { throw CancellationError() }
            // The reader's buffers would pile up until the whole file is read.
            let more = autoreleasepool { () -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let data = sample.dataBuffer, sample.presentationTimeStamp.isNumeric else { return true }
                var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / MemoryLayout<Float>.size)
                let copied = samples.withUnsafeMutableBytes { bytes in
                    bytes.baseAddress.map { CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes.count, destination: $0) }
                }
                if copied == kCMBlockBufferNoErr {
                    meter.add(samples, at: Int((sample.presentationTimeStamp.seconds * Double(analysisRate)).rounded()))
                }
                return true
            }
            if !more { break }
        }
        guard reader.status == .completed else { throw reader.error ?? ReadError.unreadable }
        return meter.finish()
    }

    private static func channelCount(of track: AVAssetTrack) -> UInt32 {
        track.formatDescriptions.map { description in
            CMAudioFormatDescriptionGetStreamBasicDescription(description as! CMAudioFormatDescription)?.pointee.mChannelsPerFrame ?? 1
        }.max() ?? 1
    }

    /// Turns samples into windows as they come in.
    struct Meter {
        private let window: Int
        private let channels: Int
        private var peaks: [Float] = []
        private var voice: [Float] = []
        /// Samples of the window that is still filling up.
        private var waiting: [Float] = []
        /// Cuts rumble and hum below voices, and hiss above them.
        private var filter: vDSP.Biquad<Float>?

        init(sampleRate: Double, channels: Int = 1) {
            self.channels = channels
            window = Int(sampleRate / SoundLevels.rate)
            let sections = [BiquadCoefficients.highPass(frequency: 150, sampleRate: sampleRate),
                            .lowPass(frequency: 4_000, sampleRate: sampleRate)]
            filter = vDSP.Biquad(coefficients: sections.flatMap(\.values), channelCount: 1, sectionCount: 2, ofType: Float.self)
        }

        private var position: Int { peaks.count * window + waiting.count / channels }

        /// Interleaved samples that begin at `start`; a gap before them is
        /// silence, and what overlaps earlier ones was already counted.
        mutating func add(_ samples: [Float], at start: Int) {
            while position < start {
                append([Float](repeating: 0, count: min(start - position, window) * channels)[...])
            }
            append(samples.dropFirst((position - start) * channels))
        }

        private mutating func append(_ samples: ArraySlice<Float>) {
            waiting += samples
            let size = window * channels, whole = waiting.count / size
            for index in 0..<whole { close(Array(waiting[index * size..<(index + 1) * size])) }
            waiting.removeFirst(whole * size)
        }

        private mutating func close(_ samples: [Float]) {
            peaks.append(vDSP.maximumMagnitude(samples))
            var mono = samples
            if channels == 2 {
                mono = stride(from: 0, to: samples.count - 1, by: 2).map { (samples[$0] + samples[$0 + 1]) / 2 }
            }
            voice.append(vDSP.rootMeanSquare(filter?.apply(input: mono) ?? mono))
        }

        mutating func finish() -> SoundLevels {
            if !waiting.isEmpty { close(waiting) }
            waiting = []
            return SoundLevels(peaks: peaks, voice: voice)
        }
    }
}

/// A second-order filter, from the Audio EQ Cookbook.
nonisolated struct BiquadCoefficients: Sendable {
    /// b0, b1, b2, a1, a2, as vDSP takes them.
    let values: [Double]

    private init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        values = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    static func highPass(frequency: Double, sampleRate: Double, q: Double = 0.5.squareRoot()) -> BiquadCoefficients {
        let w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) / (2 * q), c = cos(w)
        return .init(b0: (1 + c) / 2, b1: -(1 + c), b2: (1 + c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
    }

    static func lowPass(frequency: Double, sampleRate: Double, q: Double = 0.5.squareRoot()) -> BiquadCoefficients {
        let w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) / (2 * q), c = cos(w)
        return .init(b0: (1 - c) / 2, b1: 1 - c, b2: (1 - c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
    }
}
