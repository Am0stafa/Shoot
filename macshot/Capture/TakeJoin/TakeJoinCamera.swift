import AVFoundation
import Foundation

/// The webcam file of a take, as it goes into a joined one. It reads the file,
/// so make it on a worker queue.
nonisolated struct TakeJoinCameraClip: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let formats: [CMFormatDescription]
    let geometry: VideoRenderGeometry.Layout
    /// When there are pictures, on the take's clock.
    let pictures: [CMTimeRange]
    let byteCount: Int64

    /// Nil when there is no camera file beside the movie, or none that shows
    /// anything during the `duration` of its picture.
    init?(besideMovie movie: URL, duration: CMTime) {
        let file = movie.deletingLastPathComponent().appendingPathComponent(VideoCameraRecorder.filename)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = asset.tracks(withMediaType: .video).first,
              let formats = track.formatDescriptions as? [CMFormatDescription], !formats.isEmpty,
              let geometry = VideoRenderGeometry.layout(sourceSize: track.naturalSize, preferredTransform: track.preferredTransform)
        else { return nil }
        self.track = track
        self.formats = formats
        self.geometry = geometry
        let take = CMTimeRange(start: .zero, duration: duration)
        pictures = track.segments.filter { !$0.isEmpty }.map { $0.timeMapping.target.intersection(take) }
            .filter { $0.duration.isNumeric && $0.duration > .zero }
        guard !pictures.isEmpty else { return nil }
        byteCount = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    var size: CGSize {
        CGSize(width: geometry.uprightSize.width.rounded(), height: geometry.uprightSize.height.rounded())
    }

    func sharesFormat(with other: TakeJoinCameraClip) -> Bool {
        guard formats.count == 1, other.formats.count == 1, !track.requiresFrameReordering else { return false }
        return CMFormatDescriptionEqual(formats[0], otherFormatDescription: other.formats[0])
            && track.naturalSize == other.track.naturalSize && track.preferredTransform == other.track.preferredTransform
    }
}

/// Writes the webcams of several takes into one file on the joined clock. It
/// stays empty where a take has no webcam, and Studio shows none there.
nonisolated enum TakeJoinCamera {
    /// Pictures that follow each other without a break: of the camera's file,
    /// and on the joined clock.
    struct Stretch: Equatable {
        let pictures: CMTimeRange
        /// With the first and last one held up to the cut.
        let shown: CMTimeRange
        /// How long the first one is shown before its own time.
        let lead: CMTime
    }

    /// The camera delivers its first frame a moment after the screen does, and
    /// its last one a moment before: the webcam would blink at every cut. A
    /// longer break is a camera that wasn't running.
    static let longestHold = CMTime(value: 1, timescale: 4)

    static func stretches(of pictures: [CMTimeRange], in part: TakeJoinClock.Part) -> [Stretch] {
        pictures.enumerated().map { index, range in
            let start = index == 0 && range.start <= longestHold ? .zero : range.start
            let end = index == pictures.count - 1 && part.duration - range.end <= longestHold ? part.duration : range.end
            return Stretch(pictures: range, shown: CMTimeRange(start: part.start + start, end: part.start + end), lead: range.start - start)
        }
    }

    /// Where the picture of another camera goes: centered, with the shorter
    /// sides equally long. The square in the middle, which is what most
    /// webcam shapes show, stays exactly as it was.
    static func box(for size: CGSize, in canvas: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let scale = min(canvas.width, canvas.height) / min(size.width, size.height)
        let width = (size.width * scale).rounded(), height = (size.height * scale).rounded()
        return CGRect(x: ((canvas.width - width) / 2).rounded(.down), y: ((canvas.height - height) / 2).rounded(.down),
                      width: width, height: height)
    }

    /// Every stretch goes into a file of its own in `scratch` first, exactly
    /// as long as it is shown. A break can then only be made in one way: by
    /// putting those files on one timeline and copying it. An encoder has no
    /// way to write one.
    static func write(_ clips: [TakeJoinCameraClip?], on clock: TakeJoinClock, to url: URL, scratch: URL,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard clips.count == clock.parts.count, let first = clips.compactMap({ $0 }).first else { throw MediaExportPump.ExportError.invalidSetup }
        let copies = clips.allSatisfy { $0?.sharesFormat(with: first) ?? true }
        let canvas = copies ? nil : CGSize(width: max(2, (first.size.width / 2).rounded(.down) * 2),
                                           height: max(2, (first.size.height / 2).rounded(.down) * 2))
        let work = zip(clips, clock.parts).flatMap { clip, part in
            clip.map { clip in stretches(of: clip.pictures, in: part).map { (clip: clip, stretch: $0) } } ?? []
        }
        let total = work.reduce(0) { $0 + $1.stretch.shown.duration.seconds }
        var files: [(url: URL, shown: CMTimeRange)] = [], done = 0.0
        for (index, item) in work.enumerated() {
            let file = scratch.appendingPathComponent("camera-\(index).mp4"), before = done
            let prepared = try await MediaExportIO.perform { try prepare(item.stretch, of: item.clip, canvas: canvas, to: file) {
                progress(0.9 * (before + $0 * item.stretch.shown.duration.seconds) / total)
            } }
            try await run(prepared)
            files.append((file, item.stretch.shown))
            done += item.stretch.shown.duration.seconds
        }
        let parts = files
        try await run(try await MediaExportIO.perform { try prepare(parts, to: url) { progress(0.9 + 0.1 * $0) } })
    }

    private struct Prepared: @unchecked Sendable {
        let pump: MediaExportPump
        var frames: CameraFrames?
    }

    private static func run(_ prepared: Prepared) async throws {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            do { try await prepared.pump.run() } catch { throw prepared.frames?.error ?? error }
        }, onCancel: { prepared.pump.cancel() })
        if let error = prepared.frames?.error { throw error }
    }

    /// One stretch, from 0 on. The frames are copied, or drawn into `canvas`.
    private static func prepare(_ stretch: Stretch, of clip: TakeJoinCameraClip, canvas: CGSize?, to url: URL,
                                progress: @escaping @Sendable (Double) -> Void) throws -> Prepared {
        let input: AVAssetWriterInput
        if let canvas {
            // As the recorder writes them.
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(canvas.width), AVVideoHeightKey: Int(canvas.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000, AVVideoAllowFrameReorderingKey: false],
            ])
        } else {
            input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: clip.formats[0])
            input.transform = clip.track.preferredTransform
        }
        let output = AVAssetReaderTrackOutput(track: clip.track, outputSettings: canvas == nil ? nil : FrameCanvas.pixelSettings)
        let frames = CameraFrames(output: output, stretch: stretch, canvas: canvas, upright: clip.geometry.coreImageTransform,
                                  box: canvas.map { box(for: clip.size, in: $0) } ?? .zero)
        return Prepared(pump: try pump(from: clip.asset, output: output, frames: frames, range: stretch.pictures, to: input, at: url,
                                       duration: stretch.shown.duration, progress: progress), frames: frames)
    }

    /// The stretches at their places, copied with the breaks between them.
    private static func prepare(_ files: [(url: URL, shown: CMTimeRange)], to url: URL,
                                progress: @escaping @Sendable (Double) -> Void) throws -> Prepared {
        let timeline = AVMutableComposition()
        guard let track = timeline.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        track.naturalTimeScale = VideoFrameCadence.captureTimeScale
        var end = CMTime.zero, hint: CMFormatDescription?, transform = CGAffineTransform.identity
        for file in files {
            let asset = AVURLAsset(url: file.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = asset.tracks(withMediaType: .video).first else { throw MediaExportPump.ExportError.emptyTrack }
            if end < file.shown.start { track.insertEmptyTimeRange(CMTimeRange(start: end, end: file.shown.start)) }
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: file.shown.duration), of: source, at: file.shown.start)
            end = file.shown.end
            if hint == nil {
                hint = (source.formatDescriptions as? [CMFormatDescription])?.first
                transform = source.preferredTransform
            }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
        input.transform = transform
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        return Prepared(pump: try pump(from: timeline, output: output, frames: output, range: CMTimeRange(start: .zero, end: end), to: input,
                                       at: url, duration: end, progress: progress))
    }

    private static func pump(from asset: AVAsset, output: AVAssetReaderTrackOutput, frames: any MediaSampleSource, range: CMTimeRange,
                             to input: AVAssetWriterInput, at url: URL, duration: CMTime,
                             progress: @escaping @Sendable (Double) -> Void) throws -> MediaExportPump {
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        reader.timeRange = range
        output.alwaysCopiesSampleData = false
        writer.movieTimeScale = VideoFrameCadence.captureTimeScale
        input.mediaTimeScale = VideoFrameCadence.captureTimeScale
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { throw MediaExportPump.ExportError.invalidSetup }
        reader.add(output)
        writer.add(input)
        return MediaExportPump(reader: reader, writer: writer, tracks: [.init(output: frames, input: input, requiresSamples: true)],
                               timeRange: CMTimeRange(start: .zero, duration: duration), progress: progress)
    }
}

/// The pictures of one stretch from 0 on, each with the time it is shown.
nonisolated final class CameraFrames: MediaSampleSource, @unchecked Sendable {
    let readerOutputs: [AVAssetReaderOutput]
    private let stretch: TakeJoinCamera.Stretch
    /// Nil when the pictures are copied as they are.
    private let canvas: FrameCanvas?
    private let upright: CGAffineTransform
    private let box: CGRect
    private var waiting: (sample: CMSampleBuffer, start: CMTime)?
    /// Why the pictures ended early. The pump only sees that they ended.
    private(set) var error: Error?

    init(output: AVAssetReaderOutput, stretch: TakeJoinCamera.Stretch, canvas: CGSize?, upright: CGAffineTransform, box: CGRect) {
        readerOutputs = [output]
        self.stretch = stretch
        self.canvas = canvas.map(FrameCanvas.init(size:))
        self.upright = upright
        self.box = box
    }

    /// One picture behind the reader: how long a picture is shown depends on
    /// the next one.
    func copyNextSampleBuffer() -> CMSampleBuffer? {
        while error == nil {
            guard let next = nextPicture() else {
                defer { waiting = nil }
                return waiting.flatMap { finish($0, until: stretch.shown.duration) }
            }
            guard let previous = waiting else {
                waiting = (next.sample, .zero)
                continue
            }
            waiting = next
            return finish(previous, until: next.start)
        }
        return nil
    }

    /// The reader also announces cuts, with buffers that hold no picture, and
    /// gives an empty picture for a break.
    private func nextPicture() -> (sample: CMSampleBuffer, start: CMTime)? {
        while let sample = readerOutputs[0].copyNextSampleBuffer() {
            // A copied frame has the time of its place in the file, whatever
            // comes before that. Where it plays is its output time.
            let time = sample.outputPresentationTimeStamp
            guard sample.numSamples > 0, canvas == nil || sample.imageBuffer != nil, stretch.pictures.containsTime(time) else { continue }
            return (sample, time - stretch.pictures.start + stretch.lead)
        }
        return nil
    }

    private func finish(_ picture: (sample: CMSampleBuffer, start: CMTime), until end: CMTime) -> CMSampleBuffer? {
        do {
            let duration = end - picture.start
            if let canvas, let frame = picture.sample.imageBuffer {
                // Every one of them, so that all files get the same colors and format.
                return try FrameCanvas.sample(of: canvas.draw(frame, upright: upright, in: box), at: picture.start, duration: duration)
            }
            var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: picture.start, decodeTimeStamp: .invalid)
            var result: CMSampleBuffer?
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: picture.sample, sampleTimingEntryCount: 1,
                                                        sampleTimingArray: &timing, sampleBufferOut: &result) == noErr, let result else {
                throw MediaExportPump.ExportError.writerFailed
            }
            // What the reader said about its place in the camera's own file.
            for key in [kCMSampleBufferAttachmentKey_TrimDurationAtStart, kCMSampleBufferAttachmentKey_TrimDurationAtEnd] {
                CMRemoveAttachment(result, key: key)
            }
            CMSampleBufferSetOutputPresentationTimeStamp(result, newValue: picture.start)
            return result
        } catch {
            self.error = error
            return nil
        }
    }
}
