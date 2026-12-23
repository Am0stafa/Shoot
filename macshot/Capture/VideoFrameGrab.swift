import AppKit
import AVFoundation

/// One picture of an edited video: the frame an export shows at a moment,
/// drawn by the same composition.
nonisolated enum VideoFrameGrab {
    /// Like a movie's request, it owns its media objects.
    struct Request: @unchecked Sendable {
        /// The edit, a composition, like `videoTracks`.
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let videoTracks: [AVAssetTrack]
        let composition: AVVideoComposition
        /// The frame's place in the export, on its clock.
        let time: CMTime
        /// Size on screen, which decides the picture's resolution.
        let pointSize: CGSize
        /// Whether the canvas has no background.
        let isTransparent: Bool
        var sourceLease: TemporaryMediaLease?
    }

    /// When the frame starts that shows at `seconds` in a movie of
    /// `duration`: the last one for anything after it.
    static func frameTime(at seconds: Double, frameDuration: CMTime, duration: Double) -> CMTime {
        let frames = VideoExportCheck.frameCount(duration: duration, frameDuration: frameDuration.seconds)
        guard frames > 0, seconds.isFinite, seconds > 0 else { return .zero }
        // A playhead put on a frame can be a hair before it.
        let index = Int(min(seconds / frameDuration.seconds + 0.001, Double(frames - 1)))
        return CMTimeMultiply(frameDuration, multiplier: Int32(clamping: index))
    }

    /// Reads one frame, off the main actor.
    static func image(_ request: Request, stallLimits: MediaExportPump.StallLimits = (first: 10, second: MediaExportPump.stallLimit)) async throws -> CGImage {
        // Before anything is read: a reader that waits looks stuck.
        try await CameraMatte.needed(by: request.composition)?.warmUp()
        return try await MediaExportIO.perform {
            defer { withExtendedLifetime(request.sourceLease) {} }
            do {
                return try read(request, stallLimit: stallLimits.first)
            } catch MediaExportPump.ExportError.stalled {
                return try read(request, stallLimit: stallLimits.second)
            }
        }
    }

    private static func read(_ request: Request, stallLimit: TimeInterval) throws -> CGImage {
        let moment = try moment(of: request)
        let reader = try AVAssetReader(asset: moment.film)
        reader.timeRange = moment.range
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: moment.film.tracks(withMediaType: .video), videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = request.composition
        guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaExportPump.ExportError.readerFailed }
        let samples = WatchedReads(output, of: reader, limit: stallLimit)
        while let sample = try samples.next() {
            if let pixels = sample.imageBuffer { return try image(of: pixels, isTransparent: request.isTransparent) }
        }
        throw reader.error ?? MediaExportPump.ExportError.readerFailed
    }

    /// The film for as long as the wanted frame shows, and nothing else of it:
    /// on each track the one frame of a file that plays then.
    ///
    /// AVFoundation never delivers the first frame of a read that starts at
    /// certain places inside a stretched piece (macOS 27.2). In a freeze, a
    /// still picture or a part at 1.5× those are up to half of all frames,
    /// always the same ones. At the start of a piece there is no such place.
    private static func moment(of request: Request) throws -> (film: AVComposition, range: CMTimeRange) {
        let film = AVMutableComposition()
        // The clock of the edit, which its pieces and frames lie on. A frame
        // that doesn't quite may start a tick early.
        let clock = request.videoTracks.first.map(\.naturalTimeScale) ?? 0
        let start = clock > 0 ? CMTimeConvertScale(request.time, timescale: clock, method: .roundTowardNegativeInfinity) : request.time
        // Rounding can end a timeline a hair before its last frame does, and
        // the reader refuses a range the composition says nothing about.
        let end = CMTimeMinimum(CMTimeAdd(request.time, request.composition.frameDuration), request.asset.duration)
        let range = CMTimeRange(start: start, end: end)
        guard range.isValid, range.duration.isNumeric, range.duration.value > 0 else { throw MediaExportPump.ExportError.invalidSetup }
        for track in request.videoTracks {
            // The composition knows a track by its number.
            guard let copy = film.addMutableTrack(withMediaType: .video, preferredTrackID: track.trackID), copy.trackID == track.trackID else {
                throw MediaExportPump.ExportError.invalidSetup
            }
            guard let edited = track as? AVCompositionTrack else { throw MediaExportPump.ExportError.invalidSetup }
            copy.naturalTimeScale = clock > 0 ? clock : track.naturalTimeScale
            copy.preferredTransform = track.preferredTransform
            // Nothing plays there on some tracks: a webcam that starts later,
            // a clip that is over.
            guard let piece = edited.segments.first(where: { !$0.isEmpty && $0.timeMapping.target.containsTime(start) }) else { continue }
            if start > .zero { copy.insertEmptyTimeRange(CMTimeRange(start: .zero, end: start)) }
            if piece.timeMapping.source.duration == piece.timeMapping.target.duration {
                try copy.insertTimeRange(range, of: track, at: start)
            } else {
                try insertFrame(of: piece, at: request.time, into: copy, over: range, frameDuration: request.composition.frameDuration)
            }
        }
        return (film, range)
    }

    /// Puts the whole frame that `piece` shows at `time` on `track`, for as
    /// long as `range`.
    private static func insertFrame(of piece: AVCompositionTrackSegment, at time: CMTime, into track: AVMutableCompositionTrack,
                                    over range: CMTimeRange, frameDuration: CMTime) throws {
        guard let url = piece.sourceURL else { throw MediaExportPump.ExportError.invalidSetup }
        let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        // A track doesn't keep its file open by itself.
        defer { withExtendedLifetime(file) {} }
        guard let source = file.track(withTrackID: piece.sourceTrackID) else { throw MediaExportPump.ExportError.readerFailed }
        // When a frame starts at just this moment, rounding decides whether the
        // film has it already, here as in AVFoundation. It must not lead past
        // the piece, though: what comes next in the file may be cut out.
        let played = piece.timeMapping
        let last = CMTimeSubtract(played.source.end, CMTime(value: 1, timescale: 100_000))
        let moment = CMTimeMinimum(CMTimeMapTimeFromRangeToRange(time, fromRange: played.target, toRange: played.source), last)
        let shown = try VideoCompositionBuilder.frameRange(at: CMTimeMaximum(moment, played.source.start), in: source, fallbackDuration: frameDuration)
        try track.insertTimeRange(shown, of: source, at: range.start)
        track.scaleTimeRange(CMTimeRange(start: range.start, end: track.timeRange.end), toDuration: range.duration)
    }

    /// The pixels as a player shows them, in sRGB: a chat app or web site
    /// that drops a picture's profile would show a movie's values darker.
    private static func image(of pixels: CVPixelBuffer, isTransparent: Bool) throws -> CGImage {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let alpha: CGImageAlphaInfo = isTransparent ? .premultipliedFirst : .noneSkipFirst
        guard let base = CVPixelBufferGetBaseAddress(pixels), CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let space = VideoColor.playerSpace(of: pixels) ?? CGColorSpace(name: CGColorSpace.sRGB),
              let data = CGDataProvider(data: Data(bytes: base, count: stride * height) as CFData),
              let frame = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let image = VideoColor.inSRGB(frame)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    /// The pixels of `image` at `rect`, from the top left. A cropped recording
    /// reaches beyond its canvas: black there.
    static func part(_ rect: CGRect, of image: CGImage) -> CGImage? {
        let place = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
        guard !CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(place) else { return image.cropping(to: place) }
        guard place.width >= 1, place.height >= 1,
              let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(place.width), height: Int(place.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: -place.minX, y: place.maxY - CGFloat(image.height),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage()
    }

    /// A PNG that opens at the size the take had on screen.
    static func png(_ image: CGImage, pointSize: CGSize) -> Data? { encode(image, as: "public.png", pointSize: pointSize) }

    /// What goes on the clipboard: image data only, as for a screenshot.
    static func clipboardFlavors(_ image: CGImage, pointSize: CGSize) throws -> [(type: NSPasteboard.PasteboardType, data: Data)] {
        guard let png = png(image, pointSize: pointSize), let tiff = encode(image, as: "public.tiff", pointSize: pointSize) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return [(.png, png), (.tiff, tiff)]
    }

    private static func encode(_ image: CGImage, as type: String, pointSize: CGSize) -> Data? {
        ImageEncoder.encodeWithCGImageDestination(
            cgImage: image, type: type, lossyQuality: nil,
            dpi: ImageEncoder.dpi(pixelWidth: image.width, pixelHeight: image.height, pointSize: pointSize))
    }
}
