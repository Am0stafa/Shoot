import Cocoa

/// A selection that spans displays, drawn from each display's frozen
/// screenshot onto the pixel grid of the display it was started on.
enum CrossScreenStitch {
    struct Screen {
        /// The display's frame, in global AppKit coordinates.
        let frame: NSRect
        /// Its screenshot, which covers `frame`.
        let image: NSImage
    }

    /// Pixels per point of a screenshot, nil when it has no bitmap.
    static func pixelScale(of image: NSImage) -> CGFloat? {
        guard image.size.width > 0,
              let cgImage = image.backingCGImage else { return nil }
        return CGFloat(cgImage.width) / image.size.width
    }

    /// - Parameters:
    ///   - selection: global coordinates. Snapped to the output's pixel grid,
    ///     so a display at `scale` maps onto it pixel for pixel instead of
    ///     being shifted by part of a pixel and resampled.
    ///   - scale: output pixels per point.
    static func render(selection rawSelection: NSRect, scale: CGFloat, colorSpace: CGColorSpace,
                       screens: [Screen]) -> NSImage? {
        let selection = OverlayView.pixelSnapped(rawSelection, scale: scale)
        let pixelW = OverlayView.pixelCount(selection.width, scale: scale)
        let pixelH = OverlayView.pixelCount(selection.height, scale: scale)
        guard pixelW > 0, pixelH > 0,
              let context = CGContext(data: nil, width: pixelW, height: pixelH,
                                      bitsPerComponent: 8, bytesPerRow: pixelW * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        let bounds = CGRect(origin: .zero, size: selection.size)

        for screen in screens {
            context.saveGState()
            context.clip(to: bounds)
            // On the same pixel grid the pixels are copied; any filtering
            // would blur them. A display at another scale has to be
            // resampled, as before.
            context.interpolationQuality = pixelScale(of: screen.image) == scale ? .none : .default
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            screen.image.draw(in: screen.frame.offsetBy(dx: -selection.minX, dy: -selection.minY),
                              from: .zero, operation: .copy, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }

        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(pixelW) / scale,
                                                      height: CGFloat(pixelH) / scale))
    }
}

extension OverlayWindowController {
    /// This overlay's selection, stitched with the parts of it the `others`
    /// show. The same snapped rect as a single-display capture, so Copy and
    /// Open in Editor never resample the display it was started on.
    func crossScreenImage(with others: [OverlayWindowController]) -> NSImage? {
        let screenshot = screenshotImage
        let scale = screenshot.flatMap(CrossScreenStitch.pixelScale(of:)) ?? screen.backingScaleFactor
        let colorSpace = screenshot?.backingCGImage?.rgbaContextColorSpace
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let selection = pixelSnappedSelectionRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let screens = ([self] + others).compactMap { controller in
            controller.screenshotImage.map { CrossScreenStitch.Screen(frame: controller.screen.frame, image: $0) }
        }
        return CrossScreenStitch.render(selection: selection, scale: scale, colorSpace: colorSpace, screens: screens)
    }
}
