import AVFoundation
import CoreGraphics

/// Keeps the colors of a movie where its tags would get lost: a decoded frame
/// says what its values mean only in them, and they are not sRGB's.
nonisolated enum VideoColor {
    /// How a player shows the values in a frame; nil when nothing says so.
    ///
    /// `CGColorSpace.itur_709` is not it: its curve is another one than
    /// players use, and makes a picture darker.
    static func space(of frame: CVPixelBuffer) -> CGColorSpace? {
        CVBufferCopyAttachments(frame, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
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

extension AVMutableVideoComposition {
    /// Draws a movie with wide colors (Display P3) in its own colors.
    ///
    /// Left to itself, AVFoundation turns every frame into Rec. 709 before
    /// the scene is drawn, and grays come out lighter: 139 became 149, in the
    /// preview and in every export. The writer's conversion at the end of an
    /// export keeps them.
    func keepWideColors(of track: AVAssetTrack) {
        guard let format = (track.formatDescriptions as? [CMFormatDescription])?.first else { return }
        func tag(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
        }
        guard tag(kCMFormatDescriptionExtension_ColorPrimaries) == AVVideoColorPrimaries_P3_D65,
              tag(kCMFormatDescriptionExtension_TransferFunction) == AVVideoTransferFunction_ITU_R_709_2,
              tag(kCMFormatDescriptionExtension_YCbCrMatrix) == AVVideoYCbCrMatrix_ITU_R_709_2 else { return }
        colorPrimaries = AVVideoColorPrimaries_P3_D65
        colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    }
}
