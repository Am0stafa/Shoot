import Foundation

/// Decides what a take's keystroke track stores for one key press, so the
/// file never holds more than the keystroke mode the user chose.
///
/// All Keystrokes records every key with its typed text. Shortcuts Only keeps
/// the text of key combinations (`KeystrokeTimeline.isShortcut`: ⌘ or ⌃
/// held, or ⌥ with a named key such as ⌥← or ⌥Space) and of special keys
/// (Return, Tab, arrows, function keys…). Every other key is stored as a
/// timing-only press: no text, key code 0, no modifiers. That includes
/// characters typed with ⌥, which many layouts use for ordinary typing (⌥L
/// is "@" on German). The key code and Shift alone would let anyone rebuild
/// the typed text through the keyboard layout, so neither survives. The
/// press times keep Studio's typing features working (auto zoom on typing
/// bursts, hiding the pointer while typing), and `KeystrokeTimeline` never
/// shows a press without text.
nonisolated enum KeystrokeCapturePolicy {
    struct RecordedKey: Equatable, Sendable {
        var keyCode: UInt16
        var modifiers: UInt32
        var characters: String

        /// A press kept only for its time.
        static let timingOnly = RecordedKey(keyCode: 0, modifiers: 0, characters: "")

        var isTimingOnly: Bool { characters.isEmpty }
    }

    /// What to record for a key press.
    /// - Parameters:
    ///   - modifiers: Device-independent modifier flags (`NSEvent.ModifierFlags`
    ///     raw values, the masks in `KeystrokeTimeline`).
    ///   - text: The press's display text: the typed character or a special
    ///     key's symbol. Empty for bare modifier presses, which are never
    ///     recorded.
    ///   - allKeys: The take's keystroke mode is All Keystrokes.
    static func recordable(keyCode: UInt16, modifiers: UInt32, text: String, allKeys: Bool) -> RecordedKey? {
        guard !text.isEmpty else { return nil }
        let key = RecordedKey(keyCode: keyCode, modifiers: modifiers, characters: text)
        if allKeys { return key }
        let keepsText = KeystrokeTimeline.isShortcut(modifiers: modifiers, key: text)
            || KeystrokeTimeline.commandSymbols.contains(text)
        return keepsText ? key : .timingOnly
    }
}
