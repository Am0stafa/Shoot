import AppKit
import AVFoundation

/// One picture of an edited video: the frame an export shows at a moment,
/// drawn by the same composition.
nonisolated enum VideoFrameGrab {
    /// Like a movie's request, it owns its media objects.
    struct Request: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let videoTracks: [AVAssetTrack]
        nonisolated(unsafe) let composition: AVVideoComposition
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
    static func image(_ request: Request) async throws -> CGImage {
        try await MediaExportIO.perform { try read(request) }
    }

    private static func read(_ request: Request) throws -> CGImage {
        defer { withExtendedLifetime(request.sourceLease) {} }
        let reader = try AVAssetReader(asset: request.asset)
        // Rounding can end a timeline a hair before its last frame does, and
        // the reader refuses a range the composition says nothing about.
        reader.timeRange = CMTimeRange(start: request.time,
                                       end: CMTimeMinimum(CMTimeAdd(request.time, request.composition.frameDuration), request.asset.duration))
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: request.videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = request.composition
        guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaExportPump.ExportError.readerFailed }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            if let pixels = sample.imageBuffer { return try image(of: pixels, isTransparent: request.isTransparent) }
        }
        throw reader.error ?? MediaExportPump.ExportError.readerFailed
    }

    /// The pixels as a player shows them, in sRGB: a chat app or web site
    /// that drops a picture's profile would show a movie's values darker.
    private static func image(of pixels: CVPixelBuffer, isTransparent: Bool) throws -> CGImage {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let bitmap = (isTransparent ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        // Only the frame's tags say what its values mean. Core Graphics' own
        // Rec. 709 has another curve than players use.
        let movie = CVBufferCopyAttachments(pixels, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
        guard let base = CVPixelBufferGetBaseAddress(pixels), CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let screen = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CGDataProvider(data: Data(bytes: base, count: stride * height) as CFData),
              let frame = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: movie ?? screen,
                                  bitmapInfo: CGBitmapInfo(rawValue: bitmap), provider: data, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: screen, bitmapInfo: bitmap)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
        return image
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
