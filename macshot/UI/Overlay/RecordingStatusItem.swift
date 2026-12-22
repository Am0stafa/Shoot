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
}

/// The menu bar item while a take runs: a stop button with the elapsed time
/// beside it. A click stops the take. A right-click or Control-click opens a
/// menu with everything else that can be done to it.
@MainActor
final class RecordingStatusItem: NSObject, RecordingTakeDisplay {
    private let button: NSButton
    private let onAction: (TakeAction) -> Void
    /// How the button looked and listened before the take.
    private let normal: (font: NSFont?, imagePosition: NSControl.ImagePosition, toolTip: String?, eventMask: Int)
    private let font = UIFonts.monospacedDigit(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    private var hasStarted = false
    private var isPaused = false
    private var elapsedSeconds = 0
    private weak var openMenu: NSMenu?

    /// Takes over `button` until `end()`.
    init(button: NSButton, onAction: @escaping (TakeAction) -> Void) {
        self.button = button
        self.onAction = onAction
        normal = (button.font, button.imagePosition, button.toolTip,
                  button.sendAction(on: [.leftMouseUp, .rightMouseUp]))
        super.init()
        let icon = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: L("Stop Recording"))
        icon?.isTemplate = true
        icon?.size = NSSize(width: 22, height: 22)
        button.image = icon
        button.imagePosition = .imageLeading
        button.font = font
        button.toolTip = L("Click to stop recording. Right-click for more.")
        button.target = self
        button.action = #selector(clicked)
        showTime()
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
        showTime()
    }

    func takeStarted() {
        hasStarted = true
        showTime()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        showTime()
    }

    func update(elapsedSeconds: Int) {
        self.elapsedSeconds = elapsedSeconds
        showTime()
    }

    private func showTime() {
        // No time until something is recorded: a running clock would say the
        // take has begun.
        let text = hasStarted ? " " + RecordingTimeText.string(seconds: elapsedSeconds) : ""
        if isPaused, hasStarted {
            button.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.systemOrange,
            ])
        } else {
            // A plain title takes the menu bar's own text color, which follows
            // the wallpaper behind it.
            button.title = text
        }
    }

    // MARK: - Clicks

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popUpMenu()
        } else {
            onAction(.stop)
        }
    }

    /// Everything that can be done to the take, with the shortcuts that do it.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: TakeAction, shortcut: HotkeyManager.HotkeySlot? = nil) {
            let item = NSMenuItem(title: title, action: #selector(menuItemChosen), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            item.isEnabled = action.isAvailable(hasStarted: hasStarted, isPaused: isPaused)
            if let shortcut { HotkeyManager.applyMenuShortcut(for: shortcut, to: item) }
            menu.addItem(item)
        }
        add(L("Stop Recording"), .stop)
        add(isPaused ? L("Resume") : L("Pause"), .togglePause, shortcut: .pauseResumeRecording)
        menu.addItem(.separator())
        add(L("Restart Recording"), .restart, shortcut: .restartRecording)
        add(L("Discard Recording"), .discard, shortcut: .discardRecording)
        return menu
    }

    @objc private func menuItemChosen(_ item: NSMenuItem) {
        guard let action = item.representedObject as? TakeAction else { return }
        onAction(action)
    }

    /// Pops the menu up on a later turn of the run loop, from a point on the
    /// screen: a menu opened inside the click, or attached to the status item,
    /// can hang the main thread or open behind a fullscreen app (see
    /// `AppDelegate.showStatusBarMenu`).
    private func popUpMenu() {
        guard openMenu == nil, let window = button.window else { return }
        let menu = makeMenu()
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
