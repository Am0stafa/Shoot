import AVFoundation
import CoreImage

/// Draws video frames into pictures of one size.
nonisolated final class FrameCanvas: @unchecked Sendable {
    /// What a decoder gives and an encoder takes, without a detour through RGB.
    static let pixelSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    let size: CGSize
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
                                              .cacheIntermediates: false])
    private var pool: CVPixelBufferPool?

    init(size: CGSize) { self.size = size }

    /// Whether a frame drawn into `box` would come out as it went in.
    func isAlready(_ frame: CVPixelBuffer, upright: CGAffineTransform, in box: CGRect) -> Bool {
        upright.isIdentity && box == CGRect(origin: .zero, size: size)
            && CVPixelBufferGetWidth(frame) == Int(size.width) && CVPixelBufferGetHeight(frame) == Int(size.height)
    }

    /// - Parameters:
    ///   - upright: From the frame's own pixels to the upright picture, as
    ///     Core Image counts them, from the bottom.
    ///   - box: Where the picture goes, from the top-left corner. It is black
    ///     around it, and what is outside the canvas is cut off.
    func draw(_ frame: CVPixelBuffer, upright: CGAffineTransform, in box: CGRect) throws -> CVPixelBuffer {
        let target = try makeBuffer()
        let bounds = CGRect(origin: .zero, size: size)
        let place = CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height)
        let picture = CIImage(cvPixelBuffer: frame).transformed(by: upright)
        // Clamped, or the edge pixels would mix with nothing and turn dark.
        let drawn = picture.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: place.width / picture.extent.width, y: place.height / picture.extent.height),
                         highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: place.minX, y: place.minY))
            .cropped(to: place.intersection(bounds))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        context.render(drawn, to: target, bounds: bounds, colorSpace: Self.colorSpace(of: target))
        return target
    }

    /// What Core Image takes a frame with these tags for. Any other name for
    /// Rec. 709 has a slightly different curve, and drawing a frame would
    /// change its colors.
    private static func colorSpace(of buffer: CVPixelBuffer) -> CGColorSpace? {
        CVBufferCopyAttachments(buffer, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
    }

    private func makeBuffer() throws -> CVPixelBuffer {
        if pool == nil {
            var attributes = Self.pixelSettings
            attributes[kCVPixelBufferWidthKey as String] = Int(size.width)
            attributes[kCVPixelBufferHeightKey as String] = Int(size.height)
            attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
            throw MediaExportPump.ExportError.writerFailed
        }
        // Recordings are Rec. 709 throughout.
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        return buffer
    }

    static func sample(of frame: CVPixelBuffer, at time: CMTime, duration: CMTime) throws -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        guard let format, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame, formatDescription: format,
                                                                   sampleTiming: &timing, sampleBufferOut: &result) == noErr,
              let result else { throw MediaExportPump.ExportError.writerFailed }
        return result
    }
}
