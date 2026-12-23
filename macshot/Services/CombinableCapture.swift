import Cocoa
import ImageIO

/// A finished capture that can go into a `CombinedPicture`: a file of the history, or what an
/// open editor would copy. Never what is under its annotations and redactions.
nonisolated struct CombinableCapture: @unchecked Sendable {
    let part: CombinedPicture.Part
    let colorSpace: CGColorSpace
    /// Pixelate or Blur is on it. Large letters can still be made out under them.
    var isFaintlyCovered = false
    /// Decodes a file every time. Nil when it is damaged.
    let pixels: @Sendable () -> CGImage?
    /// At most so many pixels wide and high.
    let preview: @Sendable (_ side: Int) -> CGImage?

    /// Reads only the size and the colors of `file` for now. It may be replaced or deleted
    /// meanwhile, this still has the pixels.
    init?(file: URL) {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, noCache),
              let image = CGImageSourceCreateImageAtIndex(source, 0, noCache), image.width > 0, image.height > 0
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any]
        let dpi = (properties?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        self.init(size: PictureSize(width: image.width, height: image.height), density: CGFloat(dpi / 72),
                  colorSpace: image.rgbaContextColorSpace, pixels: {
            CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }, preview: { side in
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ] as CFDictionary)
        })
    }

    @MainActor init?(image: NSImage) {
        guard let pixels = image.backingCGImage, image.size.width > 0 else { return nil }
        let size = PictureSize(width: pixels.width, height: pixels.height)
        self.init(size: size, density: CGFloat(pixels.width) / image.size.width, colorSpace: pixels.rgbaContextColorSpace,
                  pixels: { pixels }, preview: { side in
            guard side < size.longSide, let smaller = size.scaled(toLongSide: side) else { return pixels }
            return PictureResampler.resample(pixels, to: smaller)?.makeImage()
        })
    }

    init(size: PictureSize, density: CGFloat, colorSpace: CGColorSpace,
         pixels: @escaping @Sendable () -> CGImage?, preview: @escaping @Sendable (Int) -> CGImage?) {
        // Displays have one or two pixels per point. Files with another number in them come from
        // elsewhere, like a scan with 300 dpi, and would make every other capture larger.
        part = CombinedPicture.Part(size: size, density: density.isFinite ? max(1, min(2, density)) : 1)
        self.colorSpace = colorSpace
        self.pixels = pixels
        self.preview = preview
    }
}
