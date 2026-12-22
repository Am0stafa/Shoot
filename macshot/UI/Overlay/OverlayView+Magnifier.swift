import Cocoa

/// Reading the capture's own pixels, for the magnifier and the Color Sampler.
extension OverlayView {

    private var capturedPicture: CGImage? { (captureSourceImage ?? screenshotImage)?.backingCGImage }

    private func pixelGrid(of picture: CGImage) -> CapturePixelGrid? {
        CapturePixelGrid(frame: captureDrawRect, width: picture.width, height: picture.height)
    }

    /// The captured picture's pixels where this canvas draws them. nil until
    /// the capture has landed.
    var capturePixelGrid: CapturePixelGrid? { capturedPicture.flatMap(pixelGrid(of:)) }

    /// `rect` of the capture the way it would be saved: the picture and the
    /// committed annotations, without the overlay's chrome. In the picture's
    /// own pixels, y down; clear where `rect` leaves the picture.
    ///
    /// Renders only `rect`, so it keeps up with the pointer. `compositedImage()`
    /// redraws the whole display after every change, and at the scale of the
    /// sharpest one connected.
    func capturedPixels(in rect: CGRect) -> CGImage? {
        guard let picture = capturedPicture, let grid = pixelGrid(of: picture),
              let context = CGContext(
                data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: picture.rgbaContextColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        let visible = rect.intersection(CGRect(x: 0, y: 0, width: grid.width, height: grid.height))
        if !visible.isEmpty, let piece = picture.cropping(to: visible) {
            context.draw(piece, in: CGRect(x: visible.minX - rect.minX, y: rect.maxY - visible.maxY,
                                           width: visible.width, height: visible.height))
        }
        guard !annotations.isEmpty else { return context.makeImage() }

        // From the canvas's points to this context's pixels.
        context.translateBy(x: -rect.minX, y: rect.maxY - CGFloat(grid.height))
        context.scaleBy(x: CGFloat(grid.width) / grid.frame.width, y: CGFloat(grid.height) / grid.frame.height)
        context.translateBy(x: -grid.frame.minX, y: -grid.frame.minY)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        // In the order of `captureSelectedRegion()`.
        for annotation in annotations where annotation.tool == .pixelate {
            annotation.draw(in: graphics)
        }
        Annotation.drawHighlightDim(for: annotations, in: highlightDimBounds)
        for annotation in annotations where annotation.tool != .pixelate {
            annotation.draw(in: graphics)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// The color under a point of the canvas, as the Color Sampler shows and
    /// copies it.
    func sampleCanvasColor(at canvasPoint: NSPoint) -> (color: NSColor, hex: String)? {
        guard let pixel = capturePixelGrid?.pixel(at: canvasPoint),
              let picked = capturedPixels(in: CGRect(x: pixel.x, y: pixel.y, width: 1, height: 1)),
              let color = PixelColor(picked, x: 0, y: 0) else { return nil }
        return (color.color, MagnifierColorFormat.hexHash.format(color))
    }

    /// Whether a key with one of these characters picks a tool or an action
    /// here, as `keyDown` does with it.
    func hasToolShortcut(for characters: [String]) -> Bool {
        state == .selected && characters.contains {
            ToolShortcutManager.lookupAction(for: $0, inEditor: isEditorMode) != nil
        }
    }
}

/// One pixel's sRGB values, the ones other tools report for it.
nonisolated struct PixelColor: Equatable {
    let red: Int
    let green: Int
    let blue: Int

    /// nil outside the picture and where it is fully transparent.
    init?(_ picture: CGImage, x: Int, y: Int) {
        guard let pixel = picture.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self), bytes[3] > 0 else { return nil }
        let alpha = CGFloat(bytes[3]) / 255
        func value(_ byte: UInt8) -> Int { Int(min(255, (CGFloat(byte) / alpha).rounded())) }
        red = value(bytes[0])
        green = value(bytes[1])
        blue = value(bytes[2])
    }

    var color: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

extension MagnifierColorFormat {
    nonisolated func format(_ color: PixelColor) -> String { format(r: color.red, g: color.green, b: color.blue) }
}
