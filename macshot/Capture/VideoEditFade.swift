import CoreImage
import Foundation

/// The fade of the whole edit in from a color and out to it, on the
/// composition clock. Pure, so preview, scrubbing and export agree.
///
/// The first frame of a faded-in edit and the last frame of a faded-out one
/// are nothing but the color. Both are found on the composition's own frame
/// grid: the edit's end itself is never shown.
nonisolated struct VideoEditFade: Equatable, Sendable {
    /// Times of the edit's first and last frame.
    let first: Double
    let last: Double
    /// Where the edit ends.
    let end: Double
    /// Seconds, shortened together when the edit is too short for both.
    let fadeIn: Double
    let fadeOut: Double
    let color: VideoRGBA
    /// Fades to nothing instead: in a file without a background the color
    /// would cover whatever the video is laid over.
    let isTransparent: Bool

    /// The preview may stop just past the edit's end; it stays faded there.
    static let overrun: Double = 0.1

    /// - Parameters:
    ///   - start: Composition time the trimmed edit starts at (0 in an
    ///     export; the preview plays the whole recording).
    ///   - duration: The trimmed edit's length on the same clock.
    /// - Returns: nil when nothing fades.
    init?(start: Double, duration: Double, fadeIn: Double, fadeOut: Double, frameDuration: Double,
          color: VideoRGBA = .black, isTransparent: Bool = false) {
        guard start.isFinite, duration.isFinite, frameDuration.isFinite, frameDuration > 0,
              fadeIn > 0 || fadeOut > 0 else { return nil }
        let rounding = 0.000001
        // A frame shows from its time on, so the one the edit starts in may
        // begin a little earlier.
        first = (start / frameDuration + rounding).rounded(.down) * frameDuration
        end = start + duration
        last = ((end / frameDuration - rounding).rounded(.up) - 1) * frameDuration
        let span = last - first
        guard span > 0 else { return nil }
        let fit = min(1, span / (max(0, fadeIn) + max(0, fadeOut)))
        self.fadeIn = max(0, fadeIn) * fit
        self.fadeOut = max(0, fadeOut) * fit
        self.color = color
        self.isTransparent = isTransparent
    }

    /// How much of the picture shows at a composition time: 0 is only the
    /// color, 1 the untouched picture. What was trimmed away shows plainly.
    func level(at time: Double) -> Double {
        let tolerance = 0.0001
        guard time >= first - tolerance, time <= end + Self.overrun else { return 1 }
        var level = 1.0
        if fadeIn > 0 { level = min(level, (time - first) / fadeIn) }
        if fadeOut > 0 { level = min(level, (last - time) / fadeOut) }
        // A frame time off by a hair must not leave a trace of picture.
        return level < tolerance ? 0 : level > 1 - tolerance ? 1 : level
    }

    /// `image` faded for `time`. Mixes gamma-encoded values, so the fade
    /// looks even from start to end; the compositor works in linear light.
    func apply(to image: CIImage, at time: Double) -> CIImage {
        let level = level(at: time)
        guard level < 1 else { return image }
        if isTransparent { return VideoSceneRenderer.withOpacity(image, CGFloat(level)) }
        guard level > 0 else {
            return CIImage(color: CIColor(red: color.r, green: color.g, blue: color.b)).cropped(to: image.extent)
        }
        let rest = 1 - level
        return image.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: level, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: level, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: level, w: 0),
                "inputBiasVector": CIVector(x: color.r * rest, y: color.g * rest, z: color.b * rest, w: 0),
            ])
            .applyingFilter("CISRGBToneCurveToLinear")
            .cropped(to: image.extent)
    }
}
