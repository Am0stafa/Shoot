import CoreImage

/// Gentle correction of the recording's own picture, for a take that came out
/// too dark or too pale. It belongs to the take, not to the look: the next
/// recording needs its own.
nonisolated struct VideoColorAdjustment: Codable, Equatable, Sendable {
    /// Each -1…1; 0 changes nothing.
    var brightness: Double = 0
    var contrast: Double = 0
    /// -1 is gray.
    var saturation: Double = 0

    static let range: ClosedRange<Double> = -1...1

    init(brightness: Double = 0, contrast: Double = 0, saturation: Double = 0) {
        self.brightness = VideoProjectLimits.clamp(brightness, Self.range, 0)
        self.contrast = VideoProjectLimits.clamp(contrast, Self.range, 0)
        self.saturation = VideoProjectLimits.clamp(saturation, Self.range, 0)
    }

    private enum CodingKeys: String, CodingKey { case brightness, contrast, saturation }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(brightness: c.decode(.brightness, or: 0), contrast: c.decode(.contrast, or: 0),
                  saturation: c.decode(.saturation, or: 0))
    }

    /// Below what a slider can show or an 8-bit pixel can hold.
    var isNeutral: Bool { max(abs(brightness), abs(contrast), abs(saturation)) < 0.004 }

    /// The recording with the correction, or the very same image when there
    /// is none. Works on gamma-encoded values, as every photo editor does: in
    /// the compositor's linear light the same amounts would crush shadows.
    func apply(to image: CIImage) -> CIImage {
        guard !isNeutral else { return image }
        return image.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: brightness * 0.25,
                kCIInputContrastKey: contrast < 0 ? 1 + contrast * 0.5 : 1 + contrast * 0.6,
                kCIInputSaturationKey: saturation < 0 ? 1 + saturation : 1 + saturation * 0.8,
            ])
            // Values past black and white would bleed into a blurred censor.
            .applyingFilter("CIColorClamp")
            .applyingFilter("CISRGBToneCurveToLinear")
            .cropped(to: image.extent)
    }
}
