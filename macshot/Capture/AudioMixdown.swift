import Accelerate
import AVFoundation

/// What a `MediaExportPump` copies samples from: one reader output, or
/// several added up.
nonisolated protocol MediaSampleSource: AnyObject {
    /// Every output it reads. They belong to the pump's reader.
    var readerOutputs: [AVAssetReaderOutput] { get }
    func copyNextSampleBuffer() -> CMSampleBuffer?
}

nonisolated extension AVAssetReaderOutput: MediaSampleSource {
    var readerOutputs: [AVAssetReaderOutput] { [self] }
}

/// Plays several sounds as one: every track is read from an output of its
/// own, at its own volume, and added up here.
///
/// AVFoundation mixes by itself too (one `AVAssetReaderAudioMixOutput` over
/// several tracks, or an export session with an audio mix), but its offline
/// mixer sometimes deadlocks once one of the tracks changes speed: on macOS
/// 27.2, 35 of 1,400 reads of a two-second timeline never returned and 11 of
/// 600 export sessions never finished. Reading one track at a time never hung
/// (0 of 2,400), and neither did tracks without a speed change. Don't hand
/// AVFoundation more than one sound of an edited timeline to mix.
nonisolated final class AudioMixdown: MediaSampleSource, @unchecked Sendable {
    static let sampleRate = 48_000
    private static let framesPerBuffer = 8_192

    /// One track, read a little ahead of the mix.
    private struct Voice {
        let output: AVAssetReaderOutput
        /// Read but not completely mixed yet, in order and never overlapping.
        var blocks: [Block] = []
        /// The frame after the last one read.
        var reached = Int.min
        var ended = false
    }

    private struct Block {
        let start: Int
        let end: Int
        /// Interleaved.
        let samples: [Float]
    }

    let readerOutputs: [AVAssetReaderOutput]
    private let channels: Int
    private let start: CMTime
    private let frameCount: Int
    private let format: CMAudioFormatDescription
    private var voices: [Voice]
    private let limiter: PeakLimiter
    /// Frames added up, given to the limiter and handed out so far.
    private var position = 0
    private var limited = 0
    private var delivered = 0
    private var finished = false

    /// Adds an output to `reader` for each track. `mix` holds their volumes
    /// (everything plays at full volume without one).
    init(tracks: [AVAssetTrack], mix: AVAudioMix?, channels: Int = 2, timeRange: CMTimeRange, reader: AVAssetReader) throws {
        let duration = CMTimeConvertScale(timeRange.duration, timescale: CMTimeScale(Self.sampleRate), method: .roundTowardPositiveInfinity)
        guard !tracks.isEmpty, (1...2).contains(channels), timeRange.start.isNumeric, duration.isNumeric, duration.value > 0 else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        var outputs: [AVAssetReaderOutput] = []
        for track in tracks {
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            if let parameters = mix?.inputParameters.first(where: { $0.trackID == track.trackID }) {
                let own = AVMutableAudioMix()
                own.inputParameters = [parameters]
                output.audioMix = own
            }
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
            reader.add(output)
            outputs.append(output)
        }
        guard let format = Self.format(channels: channels) else { throw MediaExportPump.ExportError.invalidSetup }
        self.format = format
        self.channels = channels
        limiter = PeakLimiter(channels: channels, sampleRate: Double(Self.sampleRate))
        start = CMTimeConvertScale(timeRange.start, timescale: CMTimeScale(Self.sampleRate), method: .roundHalfAwayFromZero)
        frameCount = Int(duration.value)
        readerOutputs = outputs
        voices = outputs.map { Voice(output: $0) }
    }

    /// The next stretch of the mix; nil after the last sound ended, and when
    /// the reader failed (its status says which).
    func copyNextSampleBuffer() -> CMSampleBuffer? {
        while !finished {
            var samples = mixNext()
            if samples.isEmpty {
                finish()
                // What the limiter still holds back.
                samples = [Float](repeating: 0, count: limiter.latency * channels)
            }
            let frames = samples.count / channels
            samples.withUnsafeMutableBufferPointer { buffer in
                guard let left = buffer.baseAddress else { return }
                limiter.process(left, channels == 2 ? left + 1 : nil, stride: channels, frames: frames)
            }
            // The first frames out of the limiter are from before the mix.
            let early = min(frames, max(0, limiter.latency - limited))
            limited += frames
            guard frames > early else { continue }
            let time = CMTimeAdd(start, CMTime(value: CMTimeValue(delivered), timescale: CMTimeScale(Self.sampleRate)))
            delivered += frames - early
            return Self.buffer(of: Array(samples[(early * channels)...]), channels: channels, format: format, at: time)
        }
        return nil
    }

    /// Adds up the next stretch of every sound; empty after the last one.
    private func mixNext() -> [Float] {
        let end = min(position + Self.framesPerBuffer, frameCount)
        var mixed = [Float](repeating: 0, count: max(0, end - position) * channels)
        var reached = position
        for index in voices.indices {
            while !voices[index].ended, voices[index].reached < end { read(index) }
            reached = max(reached, add(index, to: &mixed, until: end))
        }
        // The mix is as long as its longest sound.
        if voices.contains(where: { !$0.ended || !$0.blocks.isEmpty }) { reached = end }
        guard reached > position else { return [] }
        mixed.removeLast((end - reached) * channels)
        position = reached
        return mixed
    }

    /// Outputs run a little past the range after a speed change. The reader
    /// counts as completed only when they were read to the end.
    private func finish() {
        finished = true
        for voice in voices where !voice.ended { while voice.output.copyNextSampleBuffer() != nil {} }
        voices = []
    }

    /// Queues one more buffer of a voice, where its timestamp puts it.
    private func read(_ index: Int) {
        guard let sample = voices[index].output.copyNextSampleBuffer() else { voices[index].ended = true; return }
        let offset = CMTimeConvertScale(CMTimeSubtract(sample.presentationTimeStamp, start),
                                        timescale: CMTimeScale(Self.sampleRate), method: .roundHalfAwayFromZero)
        guard let data = sample.dataBuffer, offset.isNumeric else { return }
        let frames = CMBlockBufferGetDataLength(data) / (MemoryLayout<Float>.size * channels)
        // Whatever overlaps the previous buffer has played already.
        let first = max(Int(offset.value), voices[index].reached)
        let skipped = first - Int(offset.value)
        guard frames > skipped else { return }
        var samples = [Float](repeating: 0, count: (frames - skipped) * channels)
        let status = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(data, atOffset: skipped * channels * MemoryLayout<Float>.size,
                                       dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        voices[index].reached = first + frames - skipped
        voices[index].blocks.append(Block(start: first, end: voices[index].reached, samples: samples))
    }

    /// Adds what a voice plays from `position` to `end`, and returns the
    /// frame it got to.
    private func add(_ index: Int, to mixed: inout [Float], until end: Int) -> Int {
        var reached = position
        while let block = voices[index].blocks.first, block.start < end {
            let from = max(position, block.start), to = min(end, block.end)
            if to > from {
                block.samples.withUnsafeBufferPointer { source in
                    mixed.withUnsafeMutableBufferPointer { target in
                        let voice = source.baseAddress! + (from - block.start) * channels
                        let place = target.baseAddress! + (from - position) * channels
                        vDSP_vadd(voice, 1, place, 1, place, 1, vDSP_Length((to - from) * channels))
                    }
                }
                reached = to
            }
            guard block.end <= end else { break }
            voices[index].blocks.removeFirst()
        }
        return reached
    }

    /// Interleaved Float32 at `sampleRate`.
    static func format(channels: Int) -> CMAudioFormatDescription? {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        return format
    }

    /// A buffer of samples in `format`.
    static func buffer(of samples: [Float], channels: Int, format: CMAudioFormatDescription, at time: CMTime) -> CMSampleBuffer? {
        let length = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
              samples.withUnsafeBytes({ bytes in
                  bytes.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0,
                                                                       dataLength: length) } ?? -1
              }) == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / channels,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }

    // MARK: Into a file

    /// The sounds of a timeline, for `write`. The caller hands them over.
    struct Request: @unchecked Sendable {
        let asset: AVAsset
        let tracks: [AVAssetTrack]
        let mix: AVAudioMix?
        let timeRange: CMTimeRange
    }

    /// Mixes into an uncompressed file, for an `AVAssetExportSession`: it can
    /// then play one plain track instead of mixing several.
    static func write(_ request: Request, to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let pump: MediaExportPump = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let reader = try AVAssetReader(asset: request.asset)
                    reader.timeRange = request.timeRange
                    let mixdown = try AudioMixdown(tracks: request.tracks, mix: request.mix, timeRange: request.timeRange, reader: reader)
                    let writer = try AVAssetWriter(outputURL: url, fileType: .caf)
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                        AVLinearPCMIsNonInterleaved: false,
                    ])
                    input.expectsMediaDataInRealTime = false
                    guard writer.canAdd(input) else { throw MediaExportPump.ExportError.invalidSetup }
                    writer.add(input)
                    return MediaExportPump(reader: reader, writer: writer,
                                           tracks: [.init(output: mixdown, input: input, requiresSamples: true)],
                                           timeRange: request.timeRange, progress: progress)
                })
            }
        }
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            try await pump.run()
        }, onCancel: { pump.cancel() })
    }
}
