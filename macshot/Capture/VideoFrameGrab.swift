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
        // Before anything is read: a reader that waits looks stuck.
        try await CameraMatte.needed(by: request.composition)?.warmUp()
        return try await MediaExportIO.perform { try read(request) }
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
        let alpha: CGImageAlphaInfo = isTransparent ? .premultipliedFirst : .noneSkipFirst
        guard let base = CVPixelBufferGetBaseAddress(pixels), CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let space = VideoColor.space(of: pixels) ?? CGColorSpace(name: CGColorSpace.sRGB),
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
