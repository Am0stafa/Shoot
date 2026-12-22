import Cocoa

/// Draws annotations onto an image's own pixels, the way the canvas shows
/// them, for outputs the canvas doesn't render itself: a selection stitched
/// from several displays, and a project saved with its redactions baked in.
@MainActor
enum AnnotationCompositor {

    /// `image` with `annotations` drawn on it, at the image's own pixel size.
    /// The annotations are in the image's coordinates: points, from its
    /// bottom-left corner. Censors without a finished cover are finished first.
    static func render(_ annotations: [Annotation], over image: NSImage) -> NSImage? {
        guard !annotations.isEmpty else { return image }
        guard let pixels = image.backingCGImage, image.size.width > 0, image.size.height > 0,
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: pixels.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The image's pixels are copied as they are.
        context.interpolationQuality = .none
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        context.scaleBy(x: CGFloat(pixels.width) / image.size.width, y: CGFloat(pixels.height) / image.size.height)

        let bounds = NSRect(origin: .zero, size: image.size)
        for annotation in annotations { annotation.sealCensor(from: image, bounds: bounds) }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(annotations, dimBounds: bounds, in: graphics)
        NSGraphicsContext.restoreGraphicsState()

        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: image.size)
    }

    /// The canvas's order: censors, then the spotlight dim, then everything
    /// else on top.
    private static func draw(_ annotations: [Annotation], dimBounds: NSRect, in context: NSGraphicsContext) {
        for annotation in annotations where annotation.tool == .pixelate { annotation.draw(in: context) }
        Annotation.drawHighlightDim(for: annotations, in: dimBounds)
        for annotation in annotations where annotation.tool != .pixelate { annotation.draw(in: context) }
    }

    /// Copies whose censors and loupes are made from `image` instead of the
    /// image they were drawn on. A censor's cover is only as large as the
    /// pixels it was made from, so one that reaches over the edge of its
    /// display needs the stitched image to cover the rest.
    static func remade(_ annotations: [Annotation], from image: NSImage) -> [Annotation] {
        annotations.map { annotation in
            let copy = annotation.clone()
            guard copy.isCensor || copy.tool == .loupe else { return copy }
            copy.sourceImage = image
            copy.sourceImageBounds = NSRect(origin: .zero, size: image.size)
            copy.bakedBlurNSImage = nil
            if copy.tool == .loupe { copy.bakeLoupe() } else { copy.bakePixelate() }
            return copy
        }
    }
}
