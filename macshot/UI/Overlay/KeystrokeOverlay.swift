import Cocoa
import Carbon.HIToolbox

/// Transparent fullscreen overlay that shows pressed keys during recording.
/// Displays a pill-shaped HUD at the bottom center of the recording area.
class KeystrokeOverlay: NSPanel {

    private let keystrokeView: KeystrokeView
    private var recordingRect: NSRect = .zero

    init(screen: NSScreen) {
        keystrokeView = KeystrokeView()
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar + 1  // above normal windows, captured by SCStream
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        keystrokeView.frame = NSRect(origin: .zero, size: screen.frame.size)
        keystrokeView.autoresizingMask = [.width, .height]
        contentView = keystrokeView
    }

    func setRecordingRect(_ rect: NSRect) {
        recordingRect = rect
        keystrokeView.recordingRect = NSRect(
            x: rect.minX - frame.minX,
            y: rect.minY - frame.minY,
            width: rect.width,
            height: rect.height)
    }

    /// Receives every key press (key code, device-independent modifier
    /// flags, display text) for the editor's keystroke track, as
    /// `KeystrokeCapturePolicy` allows it for the take's keystroke mode: in
    /// Shortcuts Only mode typing arrives without its text. Called on the
    /// main thread.
    var onKey: ((UInt16, UInt32, String) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapContext: Unmanaged<EventTapContext>?

    /// Check if Input Monitoring permission is granted.
    static var hasInputMonitoringPermission: Bool {
        return CGPreflightListenEventAccess()
    }

    /// Request Input Monitoring permission (shows system dialog).
    static func requestInputMonitoringPermission() {
        CGRequestListenEventAccess()
    }

    /// - Parameter mode: The take's keystroke mode, fixed when it starts. It
    ///   decides what `onKey` receives; the live pill keeps following the
    ///   current setting.
    func startMonitoring(mode: CursorTelemetry.KeystrokeMode) {
        guard eventTap == nil else { return }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)

        // Store a weak reference via a helper so the C callback can access self
        let context = Unmanaged.passRetained(EventTapContext(overlay: self, mode: mode))

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let ctx = Unmanaged<EventTapContext>.fromOpaque(refcon).takeUnretainedValue()
                switch type {
                case .tapDisabledByTimeout, .tapDisabledByUserInput:
                    // macOS switches a tap off when it seems stuck. Switch it
                    // back on, or the rest of the take loses its keystrokes.
                    if let tap = ctx.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                default:
                    ctx.overlay?.handleCGEvent(type: type, event: event, mode: ctx.mode)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: context.toOpaque()
        ) else {
            context.release()
            return
        }

        context.takeUnretainedValue().tap = tap
        tapContext = context
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stopMonitoring() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            // Removes the tap from the session right away.
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
        // The callback runs on the main run loop, which no longer has the
        // tap's source, so nothing can use the context after this.
        tapContext?.release()
        tapContext = nil
        keystrokeView.clear()
    }

    nonisolated private func handleCGEvent(type: CGEventType, event: CGEvent, mode: CursorTelemetry.KeystrokeMode) {
        // The pill follows the current setting; the record follows the take's mode.
        let showAll = UserDefaults.standard.bool(forKey: "keystrokeShowAll")
        if type == .flagsChanged {
            guard showAll else { return }
            let mods = Self.modifierSymbols(for: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)))
            DispatchQueue.main.async { [weak self] in
                self?.keystrokeView.updateModifiers(mods)
            }
            return
        }

        guard type == .keyDown else { return }
        let press = Self.press(from: event, mode: mode, pillShowsAll: showAll)
        if let key = press.recorded {
            DispatchQueue.main.async { [weak self] in self?.onKey?(key.keyCode, key.modifiers, key.characters) }
        }
        if let pill = press.pill {
            DispatchQueue.main.async { [weak self] in
                self?.keystrokeView.showKeystroke(pill)
            }
        }
    }

    /// What one key-down event leaves behind: the press for the take's
    /// keystroke track, as `KeystrokeCapturePolicy` allows it for the take's
    /// `mode`, and the text of the live pill. The pill shows key caps: every
    /// key when `pillShowsAll` is on, otherwise only key combinations
    /// (`KeystrokeTimeline.isShortcut`), so a character typed with ⌥ never
    /// shows. Takes that don't open with an editable pointer keep the pill in
    /// their pixels. An autorepeat leaves nothing, and a bare modifier press
    /// is never recorded. Reads only the event's own fields, so it is safe
    /// off the main thread.
    nonisolated static func press(from event: CGEvent, mode: CursorTelemetry.KeystrokeMode,
                                  pillShowsAll: Bool) -> (recorded: KeystrokeCapturePolicy.RecordedKey?, pill: String?) {
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return (nil, nil) }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))

        // Recorded keystrokes keep the typed case; the live pill shows key
        // caps. In Shortcuts Only mode typing is recorded for its timing
        // alone, never its text.
        let mods = UInt32(truncatingIfNeeded: flags.intersection([.command, .control, .option, .shift]).rawValue)
        let recorded = KeystrokeCapturePolicy.recordable(keyCode: keyCode, modifiers: mods,
                                                         text: typedText(keyCode, event: event),
                                                         allKeys: mode.includesTyping)

        let keyCap = keyNameFromCode(keyCode, event: event)
        guard pillShowsAll || KeystrokeTimeline.isShortcut(modifiers: mods, key: keyCap) else { return (recorded, nil) }
        // Built from CGEvent fields: NSEvent(cgEvent:) can crash off the main thread.
        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        if !keyCap.isEmpty { parts.append(keyCap) }
        let pill = parts.joined(separator: " ")
        return (recorded, pill.isEmpty ? nil : pill)
    }

    // MARK: - Key Display Formatting

    nonisolated private static func modifierSymbols(for flags: NSEvent.ModifierFlags) -> String {
        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        if flags.contains(.capsLock) { parts.append("⇪") }
        return parts.joined(separator: " ")
    }

    /// Display text for a recorded key: the name of a named key (Return,
    /// arrows, function keys, Space), the typed character (with its case)
    /// otherwise.
    nonisolated private static func typedText(_ keyCode: UInt16, event: CGEvent) -> String {
        let name = keyNameFromCode(keyCode, event: event)
        // Named keys keep their name whatever they type (Forward Delete types
        // U+007F, which isn't below U+0020).
        guard !name.isEmpty, !KeystrokeTimeline.namedKeys.contains(name) else { return name }
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        let typed = length > 0 ? String(utf16CodeUnits: chars, count: length) : name
        // Control characters (from ⌃-combinations) fall back to the key cap.
        return typed.unicodeScalars.contains { $0.properties.generalCategory == .control } ? name : typed
    }

    /// Convert a key code to a display name. For printable keys, uses CGEvent's
    /// Unicode string which works safely from any thread (unlike NSEvent.characters).
    nonisolated private static func keyNameFromCode(_ keyCode: UInt16, event: CGEvent) -> String {
        switch Int(keyCode) {
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_Shift, kVK_RightShift,
             kVK_Command, kVK_RightCommand,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            return ""
        default:
            // Get the character from CGEvent (thread-safe, unlike NSEvent.characters)
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
            guard length > 0 else { return "" }
            // ⌃ turns a key into a control character (⌃C types U+0003); the
            // key cap is the character 64 above it.
            if length == 1, chars[0] < 0x20, event.flags.contains(.maskControl),
               let cap = Unicode.Scalar(chars[0] | 0x40) {
                return String(Character(cap))
            }
            let typed = String(utf16CodeUnits: chars, count: length)
            // A key cap stays one character: "ß" doesn't become "SS".
            let cap = typed.uppercased()
            return cap.count == typed.count ? cap : typed
        }
    }
}

// MARK: - Event Tap Context

/// What the event tap's C callback needs. The overlay is weak, so the tap
/// never keeps it alive; the tap itself is kept so a tap macOS switched off
/// can be switched back on. Used on the main thread only.
private class EventTapContext {
    weak var overlay: KeystrokeOverlay?
    /// The take's keystroke mode, fixed when it starts.
    let mode: CursorTelemetry.KeystrokeMode
    var tap: CFMachPort?
    init(overlay: KeystrokeOverlay, mode: CursorTelemetry.KeystrokeMode) {
        self.overlay = overlay
        self.mode = mode
    }
}

// MARK: - Keystroke View

private class KeystrokeView: NSView {

    var recordingRect: NSRect = .zero
    private var currentText: String = ""
    private var modifierText: String = ""
    private var fadeTimer: Timer?
    private var opacity: CGFloat = 0

    override var isFlipped: Bool { false }

    func showKeystroke(_ text: String) {
        guard !text.isEmpty else { return }
        currentText = text
        modifierText = ""
        opacity = 1.0
        needsDisplay = true

        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.fadeOut()
        }
    }

    func updateModifiers(_ mods: String) {
        // Only show modifiers when no key combo is visible
        if currentText.isEmpty || opacity < 0.1 {
            if mods.isEmpty {
                modifierText = ""
                opacity = 0
            } else {
                modifierText = mods
                currentText = ""
                opacity = 1.0
                fadeTimer?.invalidate()
            }
            needsDisplay = true
        }
    }

    func clear() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        currentText = ""
        modifierText = ""
        opacity = 0
        needsDisplay = true
    }

    private func fadeOut() {
        fadeTimer?.invalidate()
        // Animate opacity down
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            self.opacity -= 0.05
            if self.opacity <= 0 {
                self.opacity = 0
                self.currentText = ""
                self.modifierText = ""
                timer.invalidate()
                self.fadeTimer = nil
            }
            self.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard opacity > 0 else { return }

        let text = currentText.isEmpty ? modifierText : currentText
        guard !text.isEmpty else { return }

        let font = NSFont.systemFont(ofSize: 28, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(opacity),
        ]

        let str = text as NSString
        let textSize = str.size(withAttributes: attrs)
        let padH: CGFloat = 24
        let padV: CGFloat = 14
        let pillW = textSize.width + padH * 2
        let pillH = textSize.height + padV * 2
        let cornerRadius: CGFloat = 14

        // Position at bottom center of recording rect
        let area = recordingRect.isEmpty ? bounds : recordingRect
        let pillX = area.midX - pillW / 2
        let pillY = area.minY + 40

        let pillRect = NSRect(x: pillX, y: pillY, width: pillW, height: pillH)

        // Background pill
        NSColor.black.withAlphaComponent(0.65 * opacity).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()

        // Subtle border
        NSColor.white.withAlphaComponent(0.15 * opacity).setStroke()
        let border = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: cornerRadius, yRadius: cornerRadius)
        border.lineWidth = 1
        border.stroke()

        // Text
        let textX = pillRect.midX - textSize.width / 2
        let textY = pillRect.midY - textSize.height / 2
        str.draw(at: NSPoint(x: textX, y: textY), withAttributes: attrs)
    }
}
