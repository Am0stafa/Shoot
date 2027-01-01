import Carbon
import Cocoa

/// The shortcuts that act on the running take.
///
/// A registered chord is taken from every other app, so these are held only
/// while a take runs. The rest of the time the chord belongs to the app in
/// front, even though the user chose it here.
extension HotkeyManager {

    static let takeSlots: KeyValuePairs<HotkeySlot, TakeAction> = [
        .pauseResumeRecording: .togglePause,
        .restartRecording: .restart,
        .discardRecording: .discard,
        .markMoment: .markMoment,
    ]

    /// The chords the user gave these shortcuts, as [key code, modifiers].
    /// Recorded keystrokes leave them out: they steer the recording and are
    /// not part of what it shows.
    static func takeChords() -> Set<[UInt32]> {
        Set(takeSlots.compactMap { slot, _ in
            let (keyCode, modifiers) = readHotkey(for: slot)
            // Unassigned reads as key 0, which is A.
            return modifiers != 0 || isFunctionKey(keyCode) ? [keyCode, modifiers] : nil
        })
    }

    /// A key press in the form of `takeChords()`. Caps Lock and fn don't
    /// matter to a shortcut.
    nonisolated static func chord(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> [UInt32] {
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.control) { modifiers |= controlKey }
        return [UInt32(keyCode), UInt32(modifiers)]
    }

    /// Holds the take's shortcuts until `releaseTakeHotkeys()`.
    func holdTakeHotkeys(_ perform: @escaping (TakeAction) -> Void) {
        for (slot, action) in Self.takeSlots {
            // The action can end the take, which gives the shortcut back, so
            // it runs once the key press has been handled.
            register(slot: slot) { DispatchQueue.main.async { perform(action) } }
        }
    }

    func releaseTakeHotkeys() {
        for (slot, _) in Self.takeSlots { unregister(slot: slot) }
    }

    /// Part of registering every shortcut again. During a take its shortcuts
    /// are held again. Otherwise each one is tried and given back, so Settings
    /// marks a chord macOS refuses before a take needs it.
    func refreshTakeHotkeys() {
        for (slot, _) in Self.takeSlots {
            if let callback = callbacks[slot] {
                register(slot: slot, callback: callback)
            } else {
                register(slot: slot) {}
                unregister(slot: slot)
            }
        }
    }
}
