import Carbon
import Foundation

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
