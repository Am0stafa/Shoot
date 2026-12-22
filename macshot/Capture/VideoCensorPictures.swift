import CoreImage
import Foundation

/// Covers for the pictures of a recording that don't come out of the
/// compositor: those along the timeline, and the frame the drawing tools open.

nonisolated extension VideoCensorSnapshot {
    /// Everything this hides in a picture taken at `time`, normalized with a
    /// top-left origin. Nil when it hides nothing then. A cover that fades in
    /// counts from its first moment.
    func hides(at time: Double) -> CGRect? {
        guard time.isFinite, endTime > startTime, time >= startTime - VideoCensorPath.margin, time <= endTime + VideoCensorPath.margin else { return nil }
        return place(at: min(max(time, startTime), endTime))
    }
}

nonisolated extension VideoCensorRenderer {
    /// A frame of the recording as the finished video hides it.
    /// - Returns: `image` itself when nothing is hidden at `time`. Nil when
    ///   the covers couldn't be drawn, so that nobody takes it for covered.
    static func covered(_ image: CGImage, at time: Double, by censors: [VideoCensorSnapshot]) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height), bounds = CGRect(origin: .zero, size: size)
        let hidden = censors.compactMap { censor in censor.hides(at: time).map { (censor, $0) } }
        guard !hidden.isEmpty else { return image }
        var picture = CIImage(cgImage: image)
        for (censor, _) in hidden {
            let at = min(max(time, censor.startTime), censor.endTime)
            picture = apply(style: censor.style, opacity: 1, rect: censor.pixels(at: at, in: size), to: picture, bounds: bounds)
        }
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any, .cacheIntermediates: false])
        return context.createCGImage(picture, from: bounds, format: .RGBA8, colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
    }
}

nonisolated extension VideoCensorSnapshot {
    /// Paints over what is hidden in a small picture of the recording, drawn in
    /// `rect` of a context whose y grows downwards. In black whatever the
    /// style: a blur of a picture this small would hide too little.
    /// - Parameters:
    ///   - shown: The moment of the frame that is on the picture.
    ///   - time: The moment it stands for. The frame may have been on screen
    ///     since long before the cover starts.
    static func paint(_ covers: [VideoCensorSnapshot], over rect: CGRect, shown: Double, for time: Double, in context: CGContext) {
        let hidden = covers.compactMap { $0.hides(at: shown) ?? $0.hides(at: time) }
        guard !hidden.isEmpty else { return }
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for place in hidden {
            // A pixel of the picture is many of the recording.
            context.fill(CGRect(x: rect.minX + place.minX * rect.width, y: rect.minY + place.minY * rect.height,
                                width: place.width * rect.width, height: place.height * rect.height).insetBy(dx: -1.5, dy: -1.5).intersection(rect))
        }
        context.restoreGState()
    }
}
