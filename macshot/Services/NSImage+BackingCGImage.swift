import AppKit

extension NSImage {
    /// The bitmap behind the image, at its own pixel size.
    ///
    /// `cgImage(forProposedRect: nil, context: nil, hints: nil)` answers for
    /// the main screen: when the pixel size isn't the multiple of the point
    /// size it expects, it can return a copy re-rendered at 2x the points
    /// instead (a 404-px image of 96.96 pt comes back 194 px wide). Anything
    /// that sizes an output from the pixels, or moves them, needs these.
    /// Images without a bitmap (drawn on demand, PDF) render as before.
    var backingCGImage: CGImage? {
        ownPixels ?? cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// The largest bitmap the image holds; nil when it has none and is drawn
    /// at whatever size is asked for.
    var ownPixels: CGImage? {
        var best: CGImage?
        for rep in representations {
            let pixels: CGImage?
            if let bitmap = rep as? NSBitmapImageRep {
                pixels = bitmap.cgImage
            } else if rep is NSCustomImageRep || rep is NSPDFImageRep || rep.pixelsWide == NSImageRepMatchesDevice {
                // Resolution-independent: no pixels to preserve. A beautified
                // capture is drawn on demand, and rendering it at its point
                // size here would halve a Retina export.
                pixels = nil
            } else {
                // Pixel-backed (NSImage(cgImage:size:) and the like): an
                // identity transform asks for the rep's own pixels.
                pixels = rep.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform()])
            }
            if let pixels, pixels.width * pixels.height > (best.map { $0.width * $0.height } ?? 0) {
                best = pixels
            }
        }
        return best
    }
}

extension CGImage {
    /// The space to redraw these pixels in with an 8-bit RGBA bitmap context:
    /// their own when it is RGB, otherwise sRGB. Core Graphics has no RGBA
    /// bitmap format in a gray, CMYK, indexed or Lab space, so a context in
    /// the image's own space would be nil, and a grayscale PNG opened in the
    /// editor could not be exported, flipped or grown.
    nonisolated var rgbaContextColorSpace: CGColorSpace {
        if let space = colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}
