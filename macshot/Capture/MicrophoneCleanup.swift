import Accelerate
import AVFoundation
import CryptoKit

/// Cleans up a recording's microphone into a file of its own: steady noise
/// out, an even level, no clipped peaks. It is written once and then played
/// instead of the recorded track; the recording is never touched.
///
/// The file keeps the recording's clock: the sample at time t is the one the
/// recording has at t, whatever the filters on the way hold back.
///
/// (One-click clean-up with a limiter was first done in
/// mrimpossible1/macshot-fork, bd299e08 and 5eb76eca.)
nonisolated final class MicrophoneCleanup: MediaSampleSource, @unchecked Sendable {
    static let sampleRate = AudioMixdown.sampleRate
    private static let blockSize = 4_096
    /// Part of the file's name: files made by an older way of cleaning up are
    /// made again.
    private static let version = 1

    let readerOutputs: [AVAssetReaderOutput]
    private let output: AVAssetReaderOutput
    private let channels: Int
    private let frameCount: Int
    private let format: CMAudioFormatDescription

    /// Cuts rumble below voices.
    private var highPass: vDSP.Biquad<Float>?
    private let isolation: (any VoiceFilter)?
    private let volume: VolumeCurve
    private let limiter: PeakLimiter

    /// Samples read and not used yet, and the frame after the last one read.
    private var waiting: [Float] = []
    private var reached = 0
    private var ended = false
    /// Frames put into the filters, and handed out.
    private var position = 0
    private var delivered = 0
    /// The voice filter gave up.
    private(set) var hasFailed = false

    /// - Parameters:
    ///   - track: The microphone's track of `asset`; `reader` reads it.
    ///   - levels: The levels of that track, and where someone speaks in it.
    ///   - isolation: Nil where the system can't isolate voices: the pauses
    ///     between phrases are then turned down instead.
    init(track: AVAssetTrack, levels: SoundLevels, speech: [ClosedRange<Double>], isolation: (any VoiceFilter)?, reader: AVAssetReader) throws {
        // Both sides of a stereo microphone, whose mean is one voice in the
        // middle; AVFoundation's own mono is 3 dB louder.
        channels = 2
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), let format = AudioMixdown.format(channels: 1), Self.frames(of: track) > 0 else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        reader.add(output)
        self.output = output
        readerOutputs = [output]
        self.format = format
        frameCount = Self.frames(of: track)
        highPass = vDSP.Biquad(coefficients: BiquadCoefficients.highPass(frequency: 80, sampleRate: Double(Self.sampleRate)).values,
                               channelCount: 1, sectionCount: 1, ofType: Float.self)
        self.isolation = isolation
        volume = VoiceLeveler.curve(for: levels.voice, speech: speech, quietsPauses: isolation == nil)
        limiter = PeakLimiter(channels: 1, sampleRate: Double(Self.sampleRate))
    }

    /// Frames from the start of the recording to the end of its microphone.
    private static func frames(of track: AVAssetTrack) -> Int {
        let end = track.timeRange.end
        guard end.isNumeric, end.seconds > 0 else { return 0 }
        return Int(CMTimeConvertScale(end, timescale: CMTimeScale(sampleRate), method: .roundTowardPositiveInfinity).value)
    }

    func copyNextSampleBuffer() -> CMSampleBuffer? {
        while delivered < frameCount, !hasFailed {
            var samples = nextBlock()
            // Where in the recording this block came from, and then where what
            // comes out of each filter did.
            var origin = position
            position += samples.count
            if let filtered = highPass?.apply(input: samples) { samples = filtered }
            if let isolation {
                do { try isolation.process(&samples) } catch { hasFailed = true; return nil }
                origin -= isolation.latency
            }
            apply(volume, to: &samples, from: origin)
            samples.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, nil, stride: 1, frames: $0.count) }
            origin -= limiter.latency
            // What is left of the time before the recording began.
            let early = min(samples.count, max(0, delivered - origin))
            let count = min(samples.count - early, frameCount - delivered)
            guard count > 0 else { continue }
            let time = CMTime(value: CMTimeValue(delivered), timescale: CMTimeScale(Self.sampleRate))
            delivered += count
            return AudioMixdown.buffer(of: Array(samples[early..<early + count]), channels: 1, format: format, at: time)
        }
        // The reader counts as completed only when it was read to the end.
        if !ended { while output.copyNextSampleBuffer() != nil {}; ended = true }
        return nil
    }

    /// The recording's next samples as one channel, silent after its end.
    private func nextBlock() -> [Float] {
        while !ended, waiting.count < Self.blockSize { read() }
        var block = Array(waiting.prefix(Self.blockSize))
        waiting.removeFirst(block.count)
        if block.count < Self.blockSize { block += [Float](repeating: 0, count: Self.blockSize - block.count) }
        return block
    }

    /// Takes in one more buffer, where its timestamp puts it.
    private func read() {
        guard let sample = output.copyNextSampleBuffer() else { ended = true; return }
        let start = CMTimeConvertScale(sample.presentationTimeStamp, timescale: CMTimeScale(Self.sampleRate), method: .roundHalfAwayFromZero)
        guard let data = sample.dataBuffer, start.isNumeric else { return }
        let frames = CMBlockBufferGetDataLength(data) / (MemoryLayout<Float>.size * channels)
        let skipped = max(0, reached - Int(start.value))
        guard frames > skipped else { return }
        var samples = [Float](repeating: 0, count: (frames - skipped) * channels)
        let status = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(data, atOffset: skipped * channels * MemoryLayout<Float>.size,
                                       dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        // A microphone that began late, or paused, leaves silence.
        let gap = min(max(0, Int(start.value) - reached), max(0, frameCount - reached))
        if gap > 0 { waiting += [Float](repeating: 0, count: gap) }
        var mono = [Float](repeating: 0, count: samples.count / 2)
        samples.withUnsafeBufferPointer { source in
            var half: Float = 0.5
            vDSP_vasm(source.baseAddress!, 2, source.baseAddress! + 1, 2, &half, &mono, 1, vDSP_Length(mono.count))
        }
        waiting += mono
        reached = max(reached, Int(start.value)) + frames - skipped
    }

    /// Follows the curve in steps of about 5 ms.
    private func apply(_ curve: VolumeCurve, to samples: inout [Float], from origin: Int) {
        let step = 256
        samples.withUnsafeMutableBufferPointer { buffer in
            for start in stride(from: 0, to: buffer.count, by: step) {
                let count = min(step, buffer.count - start)
                var from = Float(curve.value(after: Double(origin + start) / Double(Self.sampleRate)))
                let to = Float(curve.value(after: Double(origin + start + count) / Double(Self.sampleRate)))
                var slope = (to - from) / Float(count)
                let place = buffer.baseAddress! + start
                vDSP_vrampmul(place, 1, &from, &slope, place, 1, vDSP_Length(count))
            }
        }
    }

    // MARK: Into a file

    /// The name of a recording's cleaned-up microphone. It stands for the
    /// recording's content: replaced by another one, it gets another file.
    static func fileName(for source: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        var hash = SHA256()
        hash.update(data: Data("\(version)|\(size)".utf8))
        // The beginning, the middle and the end: an hour of video is gigabytes.
        let part: UInt64 = 262_144
        for start in [0, size / 2, size > part ? size - part : 0] {
            try file.seek(toOffset: start)
            hash.update(data: try file.read(upToCount: Int(part)) ?? Data())
        }
        return namePrefix + hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined() + ".m4a"
    }

    static let namePrefix = "clean-"

    /// Makes the filter that isolates voices, for a sample rate and a block
    /// size; nil where there is none.
    typealias Isolation = @Sendable (Double, Int) -> (any VoiceFilter)?
    static let systemIsolation: Isolation = { VoiceIsolation(sampleRate: $0, blockSize: $1) }

    /// Cleans up the microphone of a recording: the first track a player
    /// plays. Without loss, so that exports encode it once. When isolating the
    /// voice fails part way, the plain filters do it.
    static func write(_ source: URL, levels: SoundLevels, speech: [ClosedRange<Double>], to url: URL,
                      isolation: @escaping Isolation = systemIsolation, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        do {
            try await render(source, levels: levels, speech: speech, to: url, isolation: isolation, progress: progress)
        } catch is IsolationFailure {
            try? FileManager.default.removeItem(at: url)
            try await render(source, levels: levels, speech: speech, to: url, isolation: { _, _ in nil }, progress: progress)
        }
    }

    private struct IsolationFailure: Error {}

    private static func render(_ source: URL, levels: SoundLevels, speech: [ClosedRange<Double>], to url: URL,
                               isolation: @escaping Isolation, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let (pump, cleanup, duration): (MediaExportPump, MicrophoneCleanup, CMTime) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    let played = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
                    guard let track = played.first else { throw MediaExportPump.ExportError.emptyTrack }
                    let reader = try AVAssetReader(asset: asset)
                    let cleanup = try MicrophoneCleanup(track: track, levels: levels, speech: speech,
                                                        isolation: isolation(Double(sampleRate), blockSize), reader: reader)
                    let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                        AVEncoderBitDepthHintKey: 16])
                    input.expectsMediaDataInRealTime = false
                    guard writer.canAdd(input) else { throw MediaExportPump.ExportError.invalidSetup }
                    writer.add(input)
                    let duration = CMTime(value: CMTimeValue(cleanup.frameCount), timescale: CMTimeScale(sampleRate))
                    let pump = MediaExportPump(reader: reader, writer: writer, tracks: [.init(output: cleanup, input: input, requiresSamples: true)],
                                               timeRange: CMTimeRange(start: .zero, duration: duration), progress: progress)
                    return (pump, cleanup, duration)
                })
            }
        }
        // A filter that gave up ends the file early, with or without an error
        // of the writer's.
        do {
            try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                try await pump.run()
            }, onCancel: { pump.cancel() })
        } catch {
            throw cleanup.hasFailed ? IsolationFailure() : error
        }
        if cleanup.hasFailed { throw IsolationFailure() }
        let written = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await written.loadTracks(withMediaType: .audio).first,
              abs(CMTimeSubtract(try await track.load(.timeRange).end, duration).seconds) < 0.001 else {
            throw MediaExportPump.ExportError.writerFailed
        }
    }
}
