import Cocoa

extension OverlayView {

    /// The look a capture starts with: Beautify and the image effects as they
    /// are set now. A pooled overlay keeps what it was last used with, on a
    /// second display perhaps something older, and nobody sees an instant
    /// capture before it is saved. `reset()` reads the rest of Beautify.
    func loadRememberedLook(from defaults: UserDefaults = .standard) {
        func value(_ key: String, or neutral: Float) -> Float {
            (defaults.object(forKey: key) as? Double).map { Float($0) } ?? neutral
        }
        beautifyBackgroundBlur = CGFloat(value("beautifyBgBlur", or: 0))
        effectsPreset = ImageEffectPreset(rawValue: defaults.integer(forKey: "effectsPreset")) ?? .none
        effectsBrightness = value("effectsBrightness", or: 0)
        effectsContrast = value("effectsContrast", or: 1)
        effectsSaturation = value("effectsSaturation", or: 1)
        effectsSharpness = value("effectsSharpness", or: 0)
        cachedEffectsScreenshot = nil
    }
}
