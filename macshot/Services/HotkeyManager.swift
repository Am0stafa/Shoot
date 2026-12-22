import Cocoa
import Carbon
import os.log

private let hotkeyLog = OSLog(subsystem: "com.sw33tlie.macshot.macshot", category: "hotkey-timing")

class HotkeyManager {

    static let shared = HotkeyManager()

    /// Named hotkey slots with UserDefaults keys and defaults.
    enum HotkeySlot: Int, CaseIterable {
        case captureArea = 1
        case captureFullScreen = 2
        case recordArea = 3
        case recordScreen = 4
        case historyOverlay = 5
        case captureOCR = 6
        case quickCapture = 7
        case scrollCapture = 8
        case openFromClipboard = 9
        case captureLastArea = 10
        case pinFromClipboard = 11
        case clearHistory = 12
        case recordGIF = 13
        case editLastCapture = 14
        case captureActiveWindow = 15
        case captureFullScreenInstant = 19
        // Held only while a take runs (HotkeyManager+Take.swift).
        case pauseResumeRecording = 16
        case restartRecording = 17
        case discardRecording = 18
        case markMoment = 20

        var keyCodeKey: String {
            switch self {
            case .captureArea: return "hotkeyKeyCode"
            case .captureFullScreen: return "hotkeyFullScreenKeyCode"
            case .recordArea: return "hotkeyRecordKeyCode"
            case .recordScreen: return "hotkeyRecordFullScreenKeyCode"
            case .historyOverlay: return "hotkeyHistoryKeyCode"
            case .captureOCR: return "hotkeyOCRKeyCode"
            case .quickCapture: return "hotkeyQuickCaptureKeyCode"
            case .scrollCapture: return "hotkeyScrollCaptureKeyCode"
            case .openFromClipboard: return "hotkeyOpenClipboardKeyCode"
            case .captureLastArea: return "hotkeyCaptureLastAreaKeyCode"
            case .pinFromClipboard: return "hotkeyPinClipboardKeyCode"
            case .clearHistory: return "hotkeyClearHistoryKeyCode"
            case .recordGIF: return "hotkeyRecordGIFKeyCode"
            case .editLastCapture: return "hotkeyEditLastCaptureKeyCode"
            case .captureActiveWindow: return "hotkeyCaptureActiveWindowKeyCode"
            case .captureFullScreenInstant: return "hotkeyCaptureFullScreenInstantKeyCode"
            case .pauseResumeRecording: return "hotkeyPauseResumeRecordingKeyCode"
            case .restartRecording: return "hotkeyRestartRecordingKeyCode"
            case .discardRecording: return "hotkeyDiscardRecordingKeyCode"
            case .markMoment: return "hotkeyMarkMomentKeyCode"
            }
        }

        var modifiersKey: String {
            switch self {
            case .captureArea: return "hotkeyModifiers"
            case .captureFullScreen: return "hotkeyFullScreenModifiers"
            case .recordArea: return "hotkeyRecordModifiers"
            case .recordScreen: return "hotkeyRecordFullScreenModifiers"
            case .historyOverlay: return "hotkeyHistoryModifiers"
            case .captureOCR: return "hotkeyOCRModifiers"
            case .quickCapture: return "hotkeyQuickCaptureModifiers"
            case .scrollCapture: return "hotkeyScrollCaptureModifiers"
            case .openFromClipboard: return "hotkeyOpenClipboardModifiers"
            case .captureLastArea: return "hotkeyCaptureLastAreaModifiers"
            case .pinFromClipboard: return "hotkeyPinClipboardModifiers"
            case .clearHistory: return "hotkeyClearHistoryModifiers"
            case .recordGIF: return "hotkeyRecordGIFModifiers"
            case .editLastCapture: return "hotkeyEditLastCaptureModifiers"
            case .captureActiveWindow: return "hotkeyCaptureActiveWindowModifiers"
            case .captureFullScreenInstant: return "hotkeyCaptureFullScreenInstantModifiers"
            case .pauseResumeRecording: return "hotkeyPauseResumeRecordingModifiers"
            case .restartRecording: return "hotkeyRestartRecordingModifiers"
            case .discardRecording: return "hotkeyDiscardRecordingModifiers"
            case .markMoment: return "hotkeyMarkMomentModifiers"
            }
        }

        var disabledKey: String {
            return "hotkeyDisabled_\(rawValue)"
        }

        var label: String {
            switch self {
            case .captureArea: return L("Capture Area")
            case .captureFullScreen: return L("Capture Screen")
            case .recordArea: return L("Record Area")
            case .recordScreen: return L("Record Screen")
            case .historyOverlay: return L("History")
            case .captureOCR: return L("Capture OCR & QR")
            case .quickCapture: return L("Quick Capture")
            case .scrollCapture: return L("Scroll Capture")
            case .openFromClipboard: return L("Open from Clipboard")
            case .captureLastArea: return L("Capture Last Area")
            case .pinFromClipboard: return L("Pin from Clipboard")
            case .clearHistory: return L("Clear History")
            case .recordGIF: return "\(L("Record")) \(L("GIF"))"
            case .editLastCapture: return L("Edit Last Capture")
            case .captureActiveWindow: return L("Capture Active Window")
            case .captureFullScreenInstant: return L("Capture Full Screen Instantly")
            case .pauseResumeRecording: return L("Pause/Resume Recording")
            case .restartRecording: return L("Restart Recording")
            case .discardRecording: return L("Discard Recording")
            case .markMoment: return L("Mark Moment")
            }
        }

        var defaultKeyCode: UInt32 {
            switch self {
            case .captureArea: return UInt32(kVK_ANSI_X)
            case .captureFullScreen: return UInt32(kVK_ANSI_F)
            case .recordArea: return UInt32(kVK_ANSI_R)
            case .recordScreen: return 0
            case .historyOverlay: return UInt32(kVK_ANSI_H)
            case .captureOCR: return UInt32(kVK_ANSI_T)
            case .quickCapture: return UInt32(kVK_ANSI_S)
            case .scrollCapture: return 0
            case .openFromClipboard: return 0  // no default hotkey
            case .captureLastArea: return 0    // no default hotkey
            case .pinFromClipboard: return 0    // no default hotkey
            case .clearHistory: return 0        // no default hotkey
            case .recordGIF: return 0           // no default hotkey
            case .editLastCapture: return 0     // no default hotkey
            case .captureActiveWindow: return 0       // no default hotkey
            case .captureFullScreenInstant: return 0  // no default hotkey
            case .pauseResumeRecording, .restartRecording, .discardRecording, .markMoment: return 0
            }
        }

        /// A Carbon hotkey takes its chord away from every app, macshot's own
        /// windows included, so only Capture Area keeps the classic ⇧⌘. The
        /// other defaults use ⌃⇧⌘: ⇧⌘S is Save Project in the editor and Save
        /// As in the video editor, and ⇧⌘R/T/F/H are hard reload, reopen tab,
        /// find in files and Finder's Home elsewhere (#115).
        var defaultModifiers: UInt32 {
            // keyCode 0 is the A key: a slot without a default key must not
            // get modifiers, or it would register ⇧⌘A.
            guard defaultKeyCode != 0 else { return 0 }
            switch self {
            case .captureArea: return UInt32(cmdKey | shiftKey)
            default: return UInt32(controlKey | shiftKey | cmdKey)
            }
        }

        /// The ⇧⌘ default a slot had before its default moved to ⌃⇧⌘ (#115).
        /// When the user had already given the new default to another slot,
        /// the slot keeps this one instead of ending up with no shortcut.
        var previousDefaultModifiers: UInt32? {
            switch self {
            case .captureFullScreen, .recordArea, .historyOverlay, .captureOCR, .quickCapture:
                return UInt32(cmdKey | shiftKey)
            default:
                return nil
            }
        }
    }

    private var hotKeyRefs: [HotkeySlot: EventHotKeyRef] = [:]
    private(set) var callbacks: [HotkeySlot: () -> Void] = [:]
    /// While Settings records a shortcut, re-registration (menu reorder,
    /// settings import) only stores callbacks; `resume()` arms them.
    private(set) var isSuspended = false
    private var eventHandlerRef: EventHandlerRef?
    /// The status `RegisterEventHotKey` returned for each slot whose chord did
    /// not register at its last registration. macOS refuses some chords
    /// (15.0 and 15.1 turn down ones that use only ⌥ or ⌥⇧), and one process
    /// can't register the same chord twice. A chord another app uses is not
    /// refused: macshot registers without `kEventHotKeyExclusive`, which
    /// CarbonEvents.h says succeeds even while another app holds the chord,
    /// exclusively or not. Both apps then get the key (or only the other
    /// one, if it registered exclusively), so that conflict can't be seen here.
    private(set) var registrationFailures: [HotkeySlot: OSStatus] = [:]

    /// Slots whose chord macOS refused. Such a chord never fires, so Settings
    /// marks it, the status menu doesn't show it, and AppDelegate reports it.
    var failedSlots: Set<HotkeySlot> { Set(registrationFailures.keys) }

    /// Called once registration has taken effect: after `registerAll` when
    /// not suspended, and after `resume()`. A `registerAll` while Settings
    /// records a shortcut asks macOS nothing, so whoever shows the refused
    /// chords (the status menu, Settings) must look again only from here.
    var onDidRegister: (() -> Void)?

    /// Short-lived bindings such as Escape during a countdown
    /// (HotkeyManager+Transient.swift).
    var transients = TransientHotkeyTable()

    private init() {}

    /// Register a callback for a hotkey slot. Reads keyCode/modifiers from UserDefaults.
    func register(slot: HotkeySlot, callback: @escaping () -> Void) {
        callbacks[slot] = callback

        // Unregister existing hotkey for this slot
        if let ref = hotKeyRefs[slot] {
            UnregisterEventHotKey(ref)
            hotKeyRefs[slot] = nil
        }

        guard !isSuspended else { return }
        registrationFailures[slot] = nil
        let (keyCode, modifiers) = Self.readHotkey(for: slot)
        guard modifiers != 0 || Self.isFunctionKey(keyCode) else { return }  // no modifiers = disabled (unless function key)

        installEventHandler()
        var ref: EventHotKeyRef?
        var hotkeyID = EventHotKeyID(signature: OSType(0x4D53_4854), id: UInt32(slot.rawValue))

        let status = RegisterEventHotKey(
            keyCode, modifiers, hotkeyID,
            GetApplicationEventTarget(), 0, &ref
        )
        if status == noErr, let ref = ref {
            hotKeyRefs[slot] = ref
        } else {
            registrationFailures[slot] = status == noErr ? OSStatus(eventInternalErr) : status
            os_log("RegisterEventHotKey refused slot=%{public}d key=%{public}u modifiers=%{public}u status=%{public}d",
                   log: hotkeyLog, type: .error, slot.rawValue, keyCode, modifiers, status)
        }
    }

    /// Gives the slot's chord back and forgets its callback. A refusal stays on
    /// record: Settings still marks the chord.
    func unregister(slot: HotkeySlot) {
        callbacks[slot] = nil
        if let ref = hotKeyRefs.removeValue(forKey: slot) { UnregisterEventHotKey(ref) }
    }

    /// Register all hotkeys with their callbacks.
    func registerAll(captureArea: @escaping () -> Void, captureFullScreen: @escaping () -> Void, recordArea: @escaping () -> Void, recordScreen: @escaping () -> Void, historyOverlay: @escaping () -> Void, captureOCR: @escaping () -> Void, quickCapture: @escaping () -> Void, scrollCapture: @escaping () -> Void, openFromClipboard: @escaping () -> Void, captureLastArea: @escaping () -> Void, pinFromClipboard: @escaping () -> Void, clearHistory: @escaping () -> Void, recordGIF: @escaping () -> Void, editLastCapture: @escaping () -> Void, captureActiveWindow: @escaping () -> Void, captureFullScreenInstant: @escaping () -> Void) {
        unregisterAll()
        Self.resolveDuplicateHotkeys()
        defer { didRegister() }
        register(slot: .captureArea, callback: captureArea)
        register(slot: .captureFullScreen, callback: captureFullScreen)
        register(slot: .recordArea, callback: recordArea)
        register(slot: .recordScreen, callback: recordScreen)
        register(slot: .historyOverlay, callback: historyOverlay)
        register(slot: .captureOCR, callback: captureOCR)
        register(slot: .quickCapture, callback: quickCapture)
        register(slot: .scrollCapture, callback: scrollCapture)
        register(slot: .openFromClipboard, callback: openFromClipboard)
        register(slot: .captureLastArea, callback: captureLastArea)
        register(slot: .pinFromClipboard, callback: pinFromClipboard)
        register(slot: .clearHistory, callback: clearHistory)
        register(slot: .recordGIF, callback: recordGIF)
        register(slot: .editLastCapture, callback: editLastCapture)
        register(slot: .captureActiveWindow, callback: captureActiveWindow)
        register(slot: .captureFullScreenInstant, callback: captureFullScreenInstant)
        refreshTakeHotkeys()
    }

    func installEventHandler() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetEventDispatcherTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData = userData, let event = event else { return OSStatus(eventNotHandledErr) }
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()

                var hotkeyID = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)

                if hotkeyID.signature == HotkeyManager.transientSignature {
                    mgr.dispatchTransient(id: hotkeyID.id)
                    return noErr
                }
                if let slot = HotkeySlot(rawValue: Int(hotkeyID.id)), let callback = mgr.callbacks[slot] {
                    os_log("CARBON HANDLER ENTERED slot=%{public}d abs=%{public}.6f isMain=%{public}@",
                           log: hotkeyLog, type: .info,
                           slot.rawValue, CFAbsoluteTimeGetCurrent(),
                           Thread.isMainThread ? "YES" : "NO")
                    if NSApp.modalWindow != nil {
                        NSApp.stopModal()
                        NSApp.modalWindow?.close()
                    }
                    callback()
                    os_log("CARBON HANDLER RETURNED slot=%{public}d abs=%{public}.6f",
                           log: hotkeyLog, type: .info,
                           slot.rawValue, CFAbsoluteTimeGetCurrent())
                }
                return noErr
            },
            1, &eventType, selfPtr, &eventHandlerRef
        )
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        // While suspended, nothing is registered and nothing is asked of
        // macOS: the refusals of the last real registration stand until
        // resume() asks again, so the status menu and Settings keep them
        // instead of advertising a refused chord in the meantime.
        if !isSuspended { registrationFailures.removeAll() }
        // A countdown's Escape outlives re-registering the slots.
        if let handler = eventHandlerRef, transients.entries.isEmpty {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    /// Full teardown at quit: the slots and any transient binding.
    func unregister() {
        removeAllTransients()
        unregisterAll()
    }

    /// Stop every global hotkey without forgetting its callback. Carbon hotkeys
    /// are taken before any window sees the key, so while Settings records a
    /// shortcut they must be off, or pressing a bound chord fires its action
    /// instead of being recorded.
    func suspend() {
        isSuspended = true
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        suspendTransients()
    }

    /// Re-register every slot that has a callback, from the stored bindings.
    func resume() {
        isSuspended = false
        for (slot, callback) in callbacks {
            register(slot: slot, callback: callback)
        }
        refreshTakeHotkeys()
        resumeTransients()
        didRegister()
    }

    /// Runs a slot's action, as pressing its hotkey does.
    func trigger(_ slot: HotkeySlot) {
        callbacks[slot]?()
    }

    private func didRegister() {
        guard !isSuspended else { return }
        onDidRegister?()
    }

    deinit { unregisterAll() }

    // MARK: - UserDefaults Helpers

    /// Every slot's chord as `readHotkey` gives it, comparable: what a menu
    /// built now would show. It changes when `resolveDuplicateHotkeys`
    /// rewrites a stored chord, which nothing else announces.
    static var chordSnapshot: [[UInt32]] {
        HotkeySlot.allCases.map { slot in
            let hotkey = readHotkey(for: slot)
            return [hotkey.keyCode, hotkey.modifiers]
        }
    }

    /// Read the stored (or default) keyCode and modifiers for a slot.
    static func readHotkey(for slot: HotkeySlot) -> (keyCode: UInt32, modifiers: UInt32) {
        // If explicitly disabled, return (0, 0)
        if UserDefaults.standard.bool(forKey: slot.disabledKey) {
            return (0, 0)
        }
        let storedKey = UInt32(UserDefaults.standard.integer(forKey: slot.keyCodeKey))
        let storedMods = UInt32(UserDefaults.standard.integer(forKey: slot.modifiersKey))

        if storedKey == 0 && storedMods == 0 {
            return (slot.defaultKeyCode, slot.defaultModifiers)
        }
        return (storedKey, storedMods)
    }

    /// Bind `slot` to a chord, taking it away from any other slot that has it,
    /// including through its default. Two slots can't share a chord: the second
    /// registration fails and that slot silently does nothing. Returns the
    /// slots that lost the chord.
    @discardableResult
    static func assignHotkey(for slot: HotkeySlot, keyCode: UInt32, modifiers: UInt32) -> [HotkeySlot] {
        let displaced = HotkeySlot.allCases.filter { other in
            guard other != slot else { return false }
            let bound = readHotkey(for: other)
            return bound.keyCode == keyCode && bound.modifiers == modifiers
        }
        for other in displaced {
            disableHotkey(for: other)
        }
        saveHotkey(for: slot, keyCode: keyCode, modifiers: modifiers)
        return displaced
    }

    /// Clear any slot whose chord another slot already has. Settings import
    /// and older builds can leave duplicates behind, and a new default can land
    /// on a chord the user already gave another slot. A chord the user chose
    /// wins over a default; otherwise registration order follows `allCases`,
    /// so the slot that keeps the chord is the one that already worked. The
    /// dead one now shows "None" instead of a shortcut that never fires.
    ///
    /// A default that lost to a chosen chord first falls back to the slot's
    /// previous ⇧⌘ default, stored as its own, when that one is free: someone
    /// who bound Record Screen to ⌃⇧⌘R next to Record Area's old ⇧⌘R keeps
    /// both after the update, as before it.
    static func resolveDuplicateHotkeys() {
        var taken = Set<[UInt32]>()
        let chosen = HotkeySlot.allCases.filter { hasChosenHotkey(for: $0) }
        let defaulted = HotkeySlot.allCases.filter { !hasChosenHotkey(for: $0) }
        for slot in chosen + defaulted {
            let bound = readHotkey(for: slot)
            guard bound.modifiers != 0 || isFunctionKey(bound.keyCode) else { continue }
            if taken.insert([bound.keyCode, bound.modifiers]).inserted { continue }
            if defaulted.contains(slot), let previous = slot.previousDefaultModifiers,
               taken.insert([slot.defaultKeyCode, previous]).inserted {
                saveHotkey(for: slot, keyCode: slot.defaultKeyCode, modifiers: previous)
            } else {
                disableHotkey(for: slot)
            }
        }
    }

    /// Whether the slot's chord was stored by the user (Settings, an import,
    /// or Reset to default), rather than coming from its default.
    static func hasChosenHotkey(for slot: HotkeySlot) -> Bool {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: slot.disabledKey) else { return false }
        return defaults.integer(forKey: slot.keyCodeKey) != 0 || defaults.integer(forKey: slot.modifiersKey) != 0
    }

    /// Save a hotkey to UserDefaults.
    static func saveHotkey(for slot: HotkeySlot, keyCode: UInt32, modifiers: UInt32) {
        UserDefaults.standard.set(Int(keyCode), forKey: slot.keyCodeKey)
        UserDefaults.standard.set(Int(modifiers), forKey: slot.modifiersKey)
        UserDefaults.standard.removeObject(forKey: slot.disabledKey)
    }

    /// Explicitly disable a hotkey slot.
    static func disableHotkey(for slot: HotkeySlot) {
        UserDefaults.standard.set(true, forKey: slot.disabledKey)
    }

    /// Display string for a slot's current hotkey.
    static func displayString(for slot: HotkeySlot) -> String {
        let (keyCode, modifiers) = readHotkey(for: slot)
        if keyCode == 0 && modifiers == 0 { return L("None") }
        return modifierString(from: modifiers) + keyString(from: keyCode)
    }

    /// Whether the slot's chord has neither ⌘ nor ⌃: the kind of chord macOS
    /// is known to refuse (15.0 and 15.1 turn down ⌥- and ⌥⇧-only ones). Only
    /// then is adding ⌘ or ⌃ the advice; a refused chord that already has one
    /// needs to be a different chord.
    static func lacksCommandAndControl(_ slot: HotkeySlot) -> Bool {
        readHotkey(for: slot).modifiers & UInt32(cmdKey | controlKey) == 0
    }

    /// Shown with a refused shortcut in Settings.
    static func refusedShortcutHelp(for slot: HotkeySlot) -> String {
        lacksCommandAndControl(slot)
            ? L("macOS refused this shortcut. Choose one with ⌘ or ⌃.")
            : L("macOS refused this shortcut. Choose a different one.")
    }

    /// The toast for slots whose shortcut did not register, naming each one
    /// with its chord, in `allCases` order. Chords without ⌘ or ⌃ are told to
    /// add one; the others are asked for a different chord.
    static func failureMessage(for slots: [HotkeySlot]) -> String {
        let refused = HotkeySlot.allCases.filter(slots.contains)
        func names(_ group: [HotkeySlot]) -> String {
            group.map { "\($0.label) (\(displayString(for: $0)))" }.joined(separator: ", ")
        }
        let needModifier = refused.filter { lacksCommandAndControl($0) }
        let needOtherChord = refused.filter { !lacksCommandAndControl($0) }
        var sentences: [String] = []
        if !needModifier.isEmpty {
            sentences.append(String(format: L("macOS refused the shortcut for %@. Choose one with ⌘ or ⌃ in Settings › Shortcuts."), names(needModifier)))
        }
        if !needOtherChord.isEmpty {
            sentences.append(String(format: L("macOS refused the shortcut for %@. Choose a different one in Settings › Shortcuts."), names(needOtherChord)))
        }
        return sentences.joined(separator: " ")
    }

    /// Returns true if the keyCode is a function key (F1–F20), safe to use without modifiers.
    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        let functionKeyCodes: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
            UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
            UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
            UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
            UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
        ]
        return functionKeyCodes.contains(keyCode)
    }

    // MARK: - String Helpers

    static func modifierString(from carbonModifiers: UInt32) -> String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("\u{2303}") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("\u{2325}") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("\u{21E7}") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("\u{2318}") }
        return parts.joined()
    }

    static func keyString(from keyCode: UInt32) -> String {
        // Non-character keys have fixed, layout-independent names.
        let specialKeyMap: [UInt32: String] = [
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
            UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
            UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
            UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
            UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15",
            UInt32(kVK_F16): "F16", UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18",
            UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
            UInt32(kVK_Space): "Space",
            UInt32(kVK_Return): "Return", UInt32(kVK_Tab): "Tab",
            UInt32(kVK_Delete): "Delete", UInt32(kVK_ForwardDelete): "Fwd Del",
            UInt32(kVK_Escape): "Esc",
            UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
            UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
            UInt32(kVK_Home): "Home", UInt32(kVK_End): "End",
            UInt32(kVK_PageUp): "PgUp", UInt32(kVK_PageDown): "PgDn",
        ]
        if let name = specialKeyMap[keyCode] { return name }

        // Character keys: a virtual keycode identifies a physical key position,
        // and on Dvorak/Colemak/etc. that position types a different character
        // than on QWERTY — so the display must go through the active layout.
        if let translated = KeyboardShortcutMatcher.currentLayoutCharacter(for: keyCode) {
            // Uppercase for display, but only when it doesn't change length
            // ("ß".uppercased() == "SS" — keep the original there).
            let upper = translated.uppercased()
            return upper.count == translated.count ? upper : translated
        }

        // No usable layout data — fall back to QWERTY position names.
        let qwertyFallbackMap: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
        ]
        if let name = qwertyFallbackMap[keyCode] { return name }
        return "Key \(keyCode)"
    }

    /// Character produced by `keyCode` under the current keyboard layout, or
    /// nil when the layout has no printable mapping for it.
    /// NSMenuItem-compatible Unicode character for special keys that can't
    /// simply be lowercased from keyString(). Letters and digits are handled
    /// by lowercasing keyString() directly.
    private static let menuKeyCharMap: [UInt32: String] = [
        UInt32(kVK_F1): "\u{F704}", UInt32(kVK_F2): "\u{F705}", UInt32(kVK_F3): "\u{F706}",
        UInt32(kVK_F4): "\u{F707}", UInt32(kVK_F5): "\u{F708}", UInt32(kVK_F6): "\u{F709}",
        UInt32(kVK_F7): "\u{F70A}", UInt32(kVK_F8): "\u{F70B}", UInt32(kVK_F9): "\u{F70C}",
        UInt32(kVK_F10): "\u{F70D}", UInt32(kVK_F11): "\u{F70E}", UInt32(kVK_F12): "\u{F70F}",
        UInt32(kVK_F13): "\u{F710}", UInt32(kVK_F14): "\u{F711}", UInt32(kVK_F15): "\u{F712}",
        UInt32(kVK_F16): "\u{F713}", UInt32(kVK_F17): "\u{F714}", UInt32(kVK_F18): "\u{F715}",
        UInt32(kVK_F19): "\u{F716}", UInt32(kVK_F20): "\u{F717}",
        UInt32(kVK_Space): " ", UInt32(kVK_Return): "\r", UInt32(kVK_Tab): "\t",
        UInt32(kVK_Delete): "\u{7F}", UInt32(kVK_ForwardDelete): "\u{F728}",
        UInt32(kVK_Escape): "\u{1B}",
        UInt32(kVK_LeftArrow): "\u{F702}", UInt32(kVK_RightArrow): "\u{F703}",
        UInt32(kVK_UpArrow): "\u{F700}", UInt32(kVK_DownArrow): "\u{F701}",
        UInt32(kVK_Home): "\u{F729}", UInt32(kVK_End): "\u{F72B}",
        UInt32(kVK_PageUp): "\u{F72C}", UInt32(kVK_PageDown): "\u{F72D}",
    ]

    /// Returns the NSMenuItem keyEquivalent string and modifier mask for a slot,
    /// or nil if the slot is disabled / has no hotkey.
    static func menuKeyEquivalent(for slot: HotkeySlot) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        let (keyCode, carbonMods) = readHotkey(for: slot)
        if keyCode == 0 && carbonMods == 0 { return nil }

        // Special keys need Unicode function characters. Character keys use the
        // RAW layout character (not the uppercased display string — "ß" would
        // become "SS", an invalid multi-char NSMenuItem keyEquivalent).
        let key: String
        if let special = menuKeyCharMap[keyCode] {
            key = special
        } else if let raw = KeyboardShortcutMatcher.currentLayoutCharacter(for: keyCode), raw.count == 1 {
            key = raw.lowercased()
        } else {
            let display = keyString(from: keyCode)
            if display.hasPrefix("Key ") || display.count != 1 { return nil }
            key = display.lowercased()
        }

        // Convert Carbon modifiers to NSEvent.ModifierFlags
        var flags: NSEvent.ModifierFlags = []
        if carbonMods & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonMods & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonMods & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonMods & UInt32(controlKey) != 0 { flags.insert(.control) }

        return (key, flags)
    }

    /// Apply the configured hotkey for a slot to an NSMenuItem (if one is set).
    /// A chord macOS refused is left out: it would advertise a shortcut that
    /// does nothing.
    static func applyMenuShortcut(for slot: HotkeySlot, to item: NSMenuItem) {
        guard !shared.failedSlots.contains(slot) else { return }
        if let equiv = menuKeyEquivalent(for: slot) {
            // This shortcut is stored as a physical Carbon key code and has
            // already been translated for the active layout. Letting AppKit
            // localize it again would remap it twice on Dvorak/AZERTY/etc.
            item.allowsAutomaticKeyEquivalentLocalization = false
            item.keyEquivalent = equiv.key
            item.keyEquivalentModifierMask = equiv.modifiers
        }
    }
}

/// Picks the refused shortcuts to tell the user about. Registering again after
/// an unrelated change (another shortcut, the menu order, a settings import)
/// must not repeat the toast, so each slot is reported once per chord: again
/// only when it fails with a different chord, or after it worked in between.
struct HotkeyFailureReporter {
    private var reported: [HotkeyManager.HotkeySlot: [UInt32]] = [:]

    mutating func slotsToReport(failed: Set<HotkeyManager.HotkeySlot>) -> [HotkeyManager.HotkeySlot] {
        var nowFailing: [HotkeyManager.HotkeySlot: [UInt32]] = [:]
        var fresh: [HotkeyManager.HotkeySlot] = []
        for slot in HotkeyManager.HotkeySlot.allCases where failed.contains(slot) {
            let bound = HotkeyManager.readHotkey(for: slot)
            let chord = [bound.keyCode, bound.modifiers]
            nowFailing[slot] = chord
            if reported[slot] != chord { fresh.append(slot) }
        }
        reported = nowFailing
        return fresh
    }
}
