import Foundation

/// macshot:// links let Raycast, Alfred, Shortcuts and scripts drive macshot.
/// Any app can open them, and so can any web page after one browser prompt,
/// and `capture-fullscreen` copies the whole screen without any interaction.
/// So they do nothing until the user turns them on in Settings › General.
enum URLSchemeAccess {
    static let enabledKey = "urlSchemeEnabled"

    /// Off when the setting was never stored.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false
    }
}
