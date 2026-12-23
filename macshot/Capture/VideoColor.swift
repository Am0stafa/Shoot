import CoreGraphics
import CoreVideo

/// What the color values of a video mean: they are not sRGB's, and a frame may
/// say so only in its tags.
nonisolated enum VideoColor {
    /// How a player shows the values in a frame; nil when its tags don't say.
    ///
    /// AVFoundation attaches a color space (`CVImageBufferGetColorSpace`) to
    /// the frames of a Rec. 709 movie. A movie with other colors (Display P3,
    /// Rec. 2020, HDR) it converts first, and those frames have only tags.
    ///
    /// `CGColorSpace.itur_709` is not it: its curve is another one than
    /// players use, and makes a picture darker.
    static func space(of frame: CVPixelBuffer) -> CGColorSpace? {
        CVBufferCopyAttachments(frame, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
    }

    /// The same for a frame that leaves its movie, as a picture or in a GIF.
    /// Players take a movie without tags for Rec. 709.
    static func playerSpace(of frame: CVPixelBuffer) -> CGColorSpace? {
        space(of: frame) ?? CVImageBufferCreateColorSpaceFromAttachments([
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ] as CFDictionary)?.takeRetainedValue()
    }

    /// The same picture in sRGB, for a file that has no place for another
    /// color space or may lose it.
    static func inSRGB(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: image.bitmapInfo.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
