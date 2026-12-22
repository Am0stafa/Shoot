import Cocoa

/// What shows a take while it runs: the recording bar, and the menu bar item
/// that stands in for it when the bar is hidden.
@MainActor
protocol RecordingTakeDisplay: AnyObject {
    /// A take is being set up, the first one or a restart. Nothing on screen
    /// is recorded until `takeStarted()`.
    func prepareForTake()
    func takeStarted()
    func setPaused(_ paused: Bool)
    func update(elapsedSeconds: Int)
    /// Giving up a long take waits for a second request, or no longer does.
    /// Only one display shows it: the menu bar is part of a full-screen
    /// recording, so its item does only while the controls are hidden.
    func show(_ question: TakeConfirmation.Question?)
    /// How the microphone sounds, for a take that records one. Shown, like a
    /// question, by one display only.
    func update(microphone: MicrophoneState)
    /// What the take leaves out, and whether it can. Also for one display
    /// only.
    func update(exclusions: TakeExclusionState)
}

/// The menu bar item while a take runs: a stop button with the elapsed time
/// beside it. A click stops the take. A right-click or Control-click opens a
/// menu with everything else that can be done to it.
@MainActor
final class RecordingStatusItem: NSObject, RecordingTakeDisplay {
    private let button: NSButton
    private let onAction: (TakeAction, TakeActionSource) -> Void
    private let onSpeakerNotes: () -> Void
    var areNotesOpen = false
    /// Rows for the end of the menu that aren't about the take.
    var extraItems: () -> [NSMenuItem] = { [] }
    /// How the button looked and listened before the take.
    private let normal: (font: NSFont?, imagePosition: NSControl.ImagePosition, toolTip: String?, eventMask: Int)
    private let font = UIFonts.monospacedDigit(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    private let usualToolTip = L("Click to stop recording. Right-click for more.")

    private var hasStarted = false
    private var isPaused = false
    private var elapsedSeconds = 0
    private var question: TakeConfirmation.Question?
    private var isMicrophoneSilent = false
    private var exclusions = TakeExclusionState()
    private weak var openMenu: NSMenu?

    /// Takes over `button` until `end()`.
    init(button: NSButton, onSpeakerNotes: @escaping () -> Void = {},
         onAction: @escaping (TakeAction, TakeActionSource) -> Void) {
        self.button = button
        self.onAction = onAction
        self.onSpeakerNotes = onSpeakerNotes
        normal = (button.font, button.imagePosition, button.toolTip,
                  button.sendAction(on: [.leftMouseUp, .rightMouseUp]))
        super.init()
        let icon = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: L("Stop Recording"))
        icon?.isTemplate = true
        icon?.size = NSSize(width: 22, height: 22)
        button.image = icon
        button.imagePosition = .imageLeading
        button.font = font
        button.toolTip = usualToolTip
        button.target = self
        button.action = #selector(clicked)
        refresh()
    }

    /// Gives the button back. Its icon and action are for the caller to set.
    func end() {
        openMenu?.cancelTracking()
        button.title = ""
        button.font = normal.font
        button.imagePosition = normal.imagePosition
        button.toolTip = normal.toolTip
        button.target = nil
        button.action = nil
        button.sendAction(on: NSEvent.EventTypeMask(rawValue: UInt64(bitPattern: Int64(normal.eventMask))))
    }

    // MARK: - The take

    func prepareForTake() {
        hasStarted = false
        isPaused = false
        elapsedSeconds = 0
        question = nil
        isMicrophoneSilent = false
        exclusions = TakeExclusionState()
        refresh()
    }

    func takeStarted() {
        hasStarted = true
        refresh()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        refresh()
    }

    func update(elapsedSeconds: Int) {
        self.elapsedSeconds = elapsedSeconds
        refresh()
    }

    func show(_ question: TakeConfirmation.Question?) {
        self.question = question
        refresh()
    }

    /// A small orange microphone stands beside the time while no sound comes
    /// from it. There is no meter: it would move in a full-screen recording.
    func update(microphone: MicrophoneState) {
        guard microphone.isSilent != isMicrophoneSilent else { return }
        isMicrophoneSilent = microphone.isSilent
        refresh()
    }

    /// A small orange crossed-out eye stands beside the time while something
    /// that should stay out can't be left out. The menu counts the hidden apps.
    func update(exclusions: TakeExclusionState) {
        guard exclusions != self.exclusions else { return }
        self.exclusions = exclusions
        refresh()
    }

    private func refresh() {
        // No time until something is recorded: a running clock would say the
        // take has begun.
        let text = question?.title ?? (hasStarted ? RecordingTimeText.string(seconds: elapsedSeconds) : nil)
        let canWarn = hasStarted && question == nil
        let warnsOfSilence = isMicrophoneSilent && canWarn, warning = canWarn ? exclusions.warning : nil
        let glyphs = [warnsOfSilence ? Self.glyph("mic.slash.fill", label: RecordingMicrophoneView.silenceWarning, font: font) : nil,
                      warning.map { Self.glyph("eye.slash.fill", label: $0.menuBarText, font: font) }].compactMap { $0 }
        let color: NSColor? = question != nil ? .systemRed : isPaused && hasStarted ? .systemOrange
            : glyphs.isEmpty ? nil : .labelColor
        if let text, let color {
            let title = NSMutableAttributedString(string: " " + text, attributes: [
                .font: font, .foregroundColor: color,
            ])
            for glyph in glyphs {
                title.append(NSAttributedString(string: " ", attributes: [.font: font]))
                title.append(NSAttributedString(attachment: glyph))
            }
            button.attributedTitle = title
        } else {
            // A plain title takes the menu bar's own text color, which follows
            // the wallpaper behind it.
            button.title = text.map { " " + $0 } ?? ""
        }
        let toolTip = question?.instruction ?? warning?.menuBarText
            ?? (warnsOfSilence ? RecordingMicrophoneView.silenceWarning : usualToolTip)
        if button.toolTip != toolTip { button.toolTip = toolTip }
    }

    /// An orange symbol the size of the time beside it.
    private static func glyph(_ symbol: String, label: String, font: NSFont) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize - 2, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(configuration) else { return attachment }
        attachment.image = glyph
        // Centred on the digits, which are as tall as the capitals.
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: (font.capHeight - glyph.size.height) / 2), size: glyph.size)
        return attachment
    }

    // MARK: - Clicks

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popUpMenu()
        } else {
            // Also while a question is up: this is the stop button, and
            // stopping keeps the take.
            onAction(.stop, .click)
        }
    }

    /// Everything that can be done to the take, with the shortcuts that do it.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func row(_ title: String, _ request: TakeRequestRow) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(menuItemChosen), keyEquivalent: "")
            item.target = self
            item.representedObject = request
            item.isEnabled = request.action.isAvailable(hasStarted: hasStarted, isPaused: isPaused)
            return item
        }
        func add(_ title: String, _ action: TakeAction, shortcut: HotkeyManager.HotkeySlot? = nil,
                 confirmation: String? = nil) {
            let item = row(title, TakeRequestRow(action: action, source: .click))
            if let confirmation, item.isEnabled,
               TakeConfirmation.isNeeded(for: action, recordedSeconds: TimeInterval(elapsedSeconds)) {
                // A long take is given up with a second click, on a row that
                // says what happens to it.
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                submenu.addItem(row(confirmation, TakeRequestRow(action: action, source: .secondClick)))
                item.submenu = submenu
            } else if let shortcut {
                HotkeyManager.applyMenuShortcut(for: shortcut, to: item)
            }
            menu.addItem(item)
        }
        add(L("Stop Recording"), .stop)
        add(isPaused ? L("Resume") : L("Pause"), .togglePause, shortcut: .pauseResumeRecording)
        add(L("Mark Moment"), .markMoment, shortcut: .markMoment)
        menu.addItem(.separator())
        add(L("Restart Recording"), .restart, shortcut: .restartRecording,
            confirmation: L("Move This Recording to the Trash and Start Over"))
        add(L("Discard Recording"), .discard, shortcut: .discardRecording,
            confirmation: L("Move This Recording to the Trash"))
        menu.addItem(.separator())
        let notes = NSMenuItem(title: L("Speaker Notes"), action: #selector(notesChosen), keyEquivalent: "")
        notes.target = self
        notes.state = areNotesOpen ? .on : .off
        menu.addItem(notes)
        if !exclusions.hiddenApps.isEmpty {
            // The number only: a recording can show the menu.
            menu.addItem(.separator())
            let count = NSMenuItem(title: String(format: L("Hidden apps: %d"), exclusions.hiddenApps.count),
                                   action: nil, keyEquivalent: "")
            count.isEnabled = false
            menu.addItem(count)
        }
        let extraItems = extraItems()
        if !extraItems.isEmpty { menu.addItem(.separator()) }
        extraItems.forEach(menu.addItem)
        return menu
    }

    @objc private func menuItemChosen(_ item: NSMenuItem) {
        guard let row = item.representedObject as? TakeRequestRow else { return }
        onAction(row.action, row.source)
    }

    @objc private func notesChosen() { onSpeakerNotes() }

    /// Pops the menu up on a later turn of the run loop, from a point on the
    /// screen: a menu opened inside the click, or attached to the status item,
    /// can hang the main thread or open behind a fullscreen app (see
    /// `AppDelegate.showStatusBarMenu`).
    private func popUpMenu() {
        guard openMenu == nil, let window = button.window else { return }
        // `RunLoop.main` runs the block below on this thread.
        nonisolated(unsafe) let menu = makeMenu()
        openMenu = menu
        let leading = NSApp.userInterfaceLayoutDirection == .rightToLeft ? button.bounds.maxX : button.bounds.minX
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        let anchor = window.convertPoint(toScreen: button.convert(NSPoint(x: leading, y: bottom), to: nil))
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
            MainActor.assumeIsolated {
                // Held here while it is open; gone if the take ended first.
                guard let self, self.button.target === self else { return }
                self.button.highlight(true)
                defer { self.button.highlight(false) }
                menu.popUp(positioning: nil, at: anchor, in: nil)
            }
        }
    }
}

/// What a row of the take's menu asks for.
private struct TakeRequestRow {
    let action: TakeAction
    let source: TakeActionSource
}
