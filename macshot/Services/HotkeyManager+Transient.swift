import Carbon
import Cocoa
import os.log

private let transientHotkeyLog = OSLog(subsystem: "com.sw33tlie.macshot.macshot", category: "hotkey")

/// A key bound only while something short-lived is on screen, such as Escape
/// while a capture countdown runs. Carbon delivers it while another app is
/// active, needs no Input Monitoring, and the key never reaches that app.
struct TransientHotkey: Hashable {
    let id: UInt32
}

/// The Carbon calls a transient binding makes. Replaceable so tests never take
/// a real key away from the system.
struct CarbonHotkeyCalls {
    var register: (_ keyCode: UInt32, _ modifiers: UInt32, _ id: EventHotKeyID) -> EventHotKeyRef?
    var unregister: (_ ref: EventHotKeyRef) -> Void

    static let live = CarbonHotkeyCalls(
        register: { keyCode, modifiers, id in
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else {
                // The caller falls back to a local monitor, which hears the
                // key only while macshot is active; leave a trace of why.
                os_log("RegisterEventHotKey refused transient key=%{public}u modifiers=%{public}u status=%{public}d",
                       log: transientHotkeyLog, type: .error, keyCode, modifiers, status)
                return nil
            }
            return ref
        },
        unregister: { ref in
            UnregisterEventHotKey(ref)
        })
}

/// Transient bindings, kept apart from the configurable hotkey slots: they
/// use their own signature, so their ids never collide with a slot's.
struct TransientHotkeyTable {
    struct Entry {
        let keyCode: UInt32
        let modifiers: UInt32
        let callback: () -> Void
        /// Nil while hotkeys are suspended: the binding is armed on resume.
        var ref: EventHotKeyRef?
    }

    var entries: [UInt32: Entry] = [:]
    var nextID: UInt32 = 1
    var calls = CarbonHotkeyCalls.live
}

extension HotkeyManager {

    /// 'MSHX'. Slot hotkeys use 'MSHT'.
    static let transientSignature = OSType(0x4D53_4858)

    /// Transient bindings still registered (or waiting for `resume()`).
    var transientHotkeyCount: Int { transients.entries.count }

    /// Whether the binding is live in Carbon right now, rather than parked
    /// while hotkeys are suspended.
    func isArmed(_ hotkey: TransientHotkey) -> Bool {
        transients.entries[hotkey.id]?.ref != nil
    }

    /// Binds `keyCode` + `modifiers` until `unregisterTransient(_:)`. Returns
    /// nil when Carbon refuses the chord (macOS rejects it, or this process
    /// already holds it; another app holding it does not stop a
    /// non-exclusive binding), so the caller can fall back to a local
    /// monitor. While hotkeys are suspended (Settings records a shortcut) the
    /// binding is kept, unarmed, and armed by `resume()`.
    func registerTransient(keyCode: UInt32, modifiers: UInt32,
                           callback: @escaping () -> Void) -> TransientHotkey? {
        let id = transients.nextID
        transients.nextID = id == UInt32.max ? 1 : id + 1
        var entry = TransientHotkeyTable.Entry(keyCode: keyCode, modifiers: modifiers, callback: callback, ref: nil)
        if !isSuspended {
            installEventHandler()
            let hotkeyID = EventHotKeyID(signature: Self.transientSignature, id: id)
            guard let ref = transients.calls.register(keyCode, modifiers, hotkeyID) else { return nil }
            entry.ref = ref
        }
        transients.entries[id] = entry
        return TransientHotkey(id: id)
    }

    func unregisterTransient(_ hotkey: TransientHotkey) {
        guard let entry = transients.entries.removeValue(forKey: hotkey.id) else { return }
        if let ref = entry.ref { transients.calls.unregister(ref) }
    }

    /// A transient binding was pressed. The callback runs after the Carbon
    /// handler returns, so it may unregister the binding; one unregistered in
    /// the meantime is not called.
    func dispatchTransient(id: UInt32) {
        guard transients.entries[id] != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let callback = self?.transients.entries[id]?.callback else { return }
            callback()
        }
    }

    func suspendTransients() {
        for (id, entry) in transients.entries {
            guard let ref = entry.ref else { continue }
            transients.calls.unregister(ref)
            transients.entries[id]?.ref = nil
        }
    }

    func resumeTransients() {
        for (id, entry) in transients.entries where entry.ref == nil {
            installEventHandler()
            let hotkeyID = EventHotKeyID(signature: Self.transientSignature, id: id)
            let ref = transients.calls.register(entry.keyCode, entry.modifiers, hotkeyID)
            transients.entries[id]?.ref = ref
        }
    }

    func removeAllTransients() {
        for (_, entry) in transients.entries {
            if let ref = entry.ref { transients.calls.unregister(ref) }
        }
        transients.entries.removeAll()
    }
}
