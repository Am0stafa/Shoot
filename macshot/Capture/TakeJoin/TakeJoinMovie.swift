import AVFoundation
import CoreImage
import Foundation

/// Writes the movies of several takes into one, one after the other.
///
/// The frames are copied as they are when all takes share one format and
/// size. Otherwise every take is drawn into the picture of the first. Sound is
/// decoded either way: compressed audio comes in packets of 21 ms, and a take
/// ends anywhere.
nonisolated enum TakeJoinMovie {
    /// The encoder's settings for a picture that has to be drawn, the
    /// preferred ones first.
    struct Encoding: @unchecked Sendable {
        let candidates: [[String: Any]]

        /// Of the largest one, for the space the movie takes.
        var bitRate: Int {
            candidates.compactMap { ($0[AVVideoCompressionPropertiesKey] as? [String: Any])?[AVVideoAverageBitRateKey] as? Int }.max() ?? 0
        }
    }

    private struct Prepared: @unchecked Sendable {
        let pump: MediaExportPump
        let frames: FittedFrames?
    }

    /// The picture all takes go into: the first one's, in the even sizes an
    /// encoder takes.
    static func canvas(of clips: [TakeJoinClip]) -> CGSize {
        guard let first = clips.first else { return .zero }
        if copiesFrames(of: clips) { return first.size }
        return CGSize(width: max(2, (first.size.width / 2).rounded(.down) * 2), height: max(2, (first.size.height / 2).rounded(.down) * 2))
    }

    static func copiesFrames(of clips: [TakeJoinClip]) -> Bool {
        guard let first = clips.first else { return false }
        return clips.allSatisfy { $0.sharesFormat(with: first) }
    }

    /// The finest of the frame rates, so that no take loses frames.
    static func frameDuration(of clips: [TakeJoinClip]) -> CMTime {
        clips.map(\.frameDuration).filter(VideoFrameCadence.isUsable).min() ?? CMTime(value: 1, timescale: 30)
    }

    static func frameRate(of clips: [TakeJoinClip]) -> Int {
        max(1, min(240, Int((1 / frameDuration(of: clips).seconds).rounded())))
    }

    /// A recording's own settings, for the picture of the first take.
    @MainActor static func encoding(for clips: [TakeJoinClip]) -> Encoding? {
        guard let first = clips.first, !copiesFrames(of: clips) else { return nil }
        let isHEVC = CMFormatDescriptionGetMediaSubType(first.formats[0]) == kCMVideoCodecType_HEVC
        let size = canvas(of: clips), rate = frameRate(of: clips)
        return Encoding(candidates: (isHEVC ? [.hevc, .h264] : [VideoCodec.h264]).map {
            VideoEncodingSettings.outputSettings(width: Int(size.width), height: Int(size.height), fps: rate, codec: $0, quality: .high)
        })
    }

    static func write(_ clips: [TakeJoinClip], on clock: TakeJoinClock, encoding: Encoding?, to url: URL,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let prepared = try await MediaExportIO.perform {
            try prepare(clips, on: clock, encoding: encoding, to: url, progress: progress)
        }
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            do { try await prepared.pump.run() } catch { throw prepared.frames?.error ?? error }
        }, onCancel: { prepared.pump.cancel() })
        if let error = prepared.frames?.error { throw error }
    }

    private static func prepare(_ clips: [TakeJoinClip], on clock: TakeJoinClock, encoding: Encoding?, to url: URL,
                                progress: @escaping @Sendable (Double) -> Void) throws -> Prepared {
        guard let first = clips.first, clips.count == clock.parts.count else { throw MediaExportPump.ExportError.invalidSetup }
        let timeline = AVMutableComposition()
        func track(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let track = timeline.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw MediaExportPump.ExportError.invalidSetup
            }
            return track
        }
        let picture = try track(.video)
        picture.naturalTimeScale = VideoFrameCadence.captureTimeScale
        let microphone = clips.contains { $0.microphone != nil } ? try track(.audio) : nil
        let systemAudio = try (0..<(clips.map(\.systemAudio.count).max() ?? 0)).map { _ in try track(.audio) }
        for (clip, part) in zip(clips, clock.parts) {
            try picture.insertTimeRange(CMTimeRange(start: .zero, duration: part.duration), of: clip.picture, at: part.start)
            var sounds: [(AVAssetTrack, AVMutableCompositionTrack)] = zip(clip.systemAudio, systemAudio).map { ($0, $1) }
            if let source = clip.microphone, let microphone { sounds.append((source, microphone)) }
            for (source, destination) in sounds {
                // Sound can run on a little after the picture. It would play
                // over the next take.
                let heard = source.timeRange.intersection(CMTimeRange(start: .zero, duration: part.duration))
                guard heard.duration.isNumeric, heard.duration > .zero else { continue }
                try destination.insertTimeRange(heard, of: source, at: part.start + heard.start)
            }
        }
        guard picture.timeRange == CMTimeRange(start: .zero, duration: clock.duration) else {
            throw MediaExportPump.ExportError.invalidSetup
        }

        let range = CMTimeRange(start: .zero, duration: clock.duration)
        let reader = try AVAssetReader(asset: timeline)
        reader.timeRange = range
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true   // fast start (#452)
        writer.movieTimeScale = VideoFrameCadence.captureTimeScale
        writer.metadata = VideoFrameCadence.metadata(for: frameDuration(of: clips))

        let pictureInput: AVAssetWriterInput
        let frames: FittedFrames?
        let pictureOutput: AVAssetReaderTrackOutput
        if copiesFrames(of: clips) {
            pictureOutput = AVAssetReaderTrackOutput(track: picture, outputSettings: nil)
            pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: first.formats[0])
            pictureInput.transform = first.picture.preferredTransform
            frames = nil
        } else {
            pictureOutput = AVAssetReaderTrackOutput(track: picture, outputSettings: FrameCanvas.pixelSettings)
            guard let settings = encoding?.candidates.first(where: { writer.canApply(outputSettings: $0, forMediaType: .video) }) else {
                throw MediaExportPump.ExportError.invalidSetup
            }
            pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            let canvas = canvas(of: clips)
            frames = FittedFrames(output: pictureOutput, canvas: canvas, places: zip(clips, clock.parts).map { clip, part in
                .init(start: part.start, upright: clip.geometry.coreImageTransform, fit: TakeFit(clip.size, in: canvas))
            })
        }
        pictureOutput.alwaysCopiesSampleData = false
        pictureInput.mediaTimeScale = VideoFrameCadence.captureTimeScale
        pictureInput.expectsMediaDataInRealTime = false
        guard reader.canAdd(pictureOutput), writer.canAdd(pictureInput) else { throw MediaExportPump.ExportError.invalidSetup }
        reader.add(pictureOutput)
        writer.add(pictureInput)
        var tracks = [MediaExportPump.Track(output: frames ?? pictureOutput, input: pictureInput, requiresSamples: true)]
        // As a recording has them: the microphone first, in mono.
        for (sources, channels, bitRate) in [(microphone.map { [$0] } ?? [], 1, 128_000), (systemAudio, 2, 256_000)] where !sources.isEmpty {
            let output = try AudioMixdown(tracks: sources, mix: nil, channels: channels, timeRange: range, reader: reader)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixdown.sampleRate,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitRate,
            ])
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaExportPump.ExportError.invalidSetup }
            writer.add(input)
            tracks.append(.init(output: output, input: input, requiresSamples: true))
        }
        return Prepared(pump: MediaExportPump(reader: reader, writer: writer, tracks: tracks, timeRange: range, progress: progress),
                        frames: frames)
    }
}

/// The frames of a timeline whose takes have different sizes, all in one. A
/// frame that already has it is handed on untouched.
nonisolated final class FittedFrames: MediaSampleSource, @unchecked Sendable {
    /// One take: how its frames get into the picture.
    struct Place {
        let start: CMTime
        let upright: CGAffineTransform
        let fit: TakeFit
    }

    let readerOutputs: [AVAssetReaderOutput]
    private let canvas: FrameCanvas
    private let places: [Place]
    /// Why the frames ended early. The pump only sees that they ended.
    private(set) var error: Error?

    init(output: AVAssetReaderOutput, canvas: CGSize, places: [Place]) {
        readerOutputs = [output]
        self.canvas = FrameCanvas(size: canvas)
        self.places = places
    }

    func copyNextSampleBuffer() -> CMSampleBuffer? {
        while error == nil, let sample = readerOutputs[0].copyNextSampleBuffer() {
            // The timeline also announces its cuts, with buffers that hold no frame.
            guard let frame = sample.imageBuffer else { continue }
            let time = sample.presentationTimeStamp
            guard let place = places.last(where: { $0.start <= time }) ?? places.first else { return nil }
            if canvas.isAlready(frame, upright: place.upright, in: place.fit.frame) { return sample }
            do {
                return try FrameCanvas.sample(of: canvas.draw(frame, upright: place.upright, in: place.fit.frame),
                                              at: time, duration: sample.duration)
            } catch { self.error = error }
        }
        return nil
    }
}
