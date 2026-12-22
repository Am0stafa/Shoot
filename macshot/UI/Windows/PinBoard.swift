import Cocoa

/// All pins: which there are, which of them are on the screen right now, and
/// what the user can do to all of them at once.
///
/// A pin with "Hide from Screenshots and Recordings" leaves the screen while
/// macshot takes a screenshot: that is the only way out of one that works on
/// every version of macOS. A take leaves its window out instead, so the
/// presenter keeps seeing it.
final class PinBoard: NSObject {
    private(set) var pins: [PinWindowController] = []

    /// Every pin comes onto the screen and leaves it through these two.
    private let show: (NSWindow) -> Void
    private let hide: (NSWindow) -> Void

    private var isCapturing = false
    /// The windows that the running take leaves out. Nil: there is no take.
    private var leftOut: Set<CGWindowID>?
    private let menuItems = NSHashTable<NSMenuItem>.weakObjects()

    init(show: @escaping (NSWindow) -> Void = { $0.orderFrontRegardless() },
         hide: @escaping (NSWindow) -> Void = { $0.orderOut(nil) }) {
        self.show = show
        self.hide = hide
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displaysDidChange),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // MARK: - Pins

    func add(_ pin: PinWindowController) {
        pin.delegate = self
        pins.append(pin)
        settle(pin)
        refreshMenus()
    }

    /// Puts a pin where it belongs right now, on the screen or off it.
    private func settle(_ pin: PinWindowController) {
        if belongsOnScreen(pin) {
            if !pin.isOnScreen { pin.show(show) }
        } else {
            pin.hide(hide)
        }
    }

    private func belongsOnScreen(_ pin: PinWindowController) -> Bool {
        guard !pin.isHidden else { return false }
        guard pin.options.isHiddenFromCaptures else { return true }
        return !isCapturing && leftOut?.contains(pin.windowID) != false
    }

    @objc private func displaysDidChange() { pins.forEach { $0.displaysDidChange() } }

    // MARK: - Screenshots and takes

    func captureStarts() {
        isCapturing = true
        for pin in pins {
            pin.showOnlyPicture()
            settle(pin)
        }
    }

    func captureEnded() {
        isCapturing = false
        pins.forEach(settle)
    }

    /// A take starts. Returns the windows that it has to leave out. It can't
    /// leave out any later, so a pin that would need it then stays off the
    /// screen until `takeEnded()`.
    func takeStarts() -> [CGWindowID] {
        takeEnded()
        pins.forEach { $0.showOnlyPicture() }
        let windows = pins.filter { $0.options.isHiddenFromCaptures && $0.isOnScreen }.map(\.windowID)
        leftOut = Set(windows)
        return windows
    }

    func takeEnded() {
        leftOut = nil
        pins.forEach(settle)
    }

    // MARK: - All at once

    private enum Command: Int, CaseIterable {
        case unlockAll, hideAll, showAll, closeAll

        var title: String {
            switch self {
            case .unlockAll: return L("Unlock All Pins")
            case .hideAll: return L("Hide All")
            case .showAll: return L("Show All")
            case .closeAll: return L("Close All")
            }
        }

        func doesAnything(to pin: PinWindowController) -> Bool {
            switch self {
            case .unlockAll: return pin.options.isLocked
            case .hideAll: return !pin.isHidden
            case .showAll: return pin.isHidden
            case .closeAll: return true
            }
        }
    }

    /// The Pins menu, for the status menu and for the menu of a take. It stays
    /// up to date: a locked pin can only be freed from here.
    func makeMenuItem() -> NSMenuItem {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for command in Command.allCases {
            if command == .closeAll { menu.addItem(.separator()) }
            let item = NSMenuItem(title: command.title, action: #selector(runCommand), keyEquivalent: "")
            item.target = self
            item.representedObject = command
            menu.addItem(item)
        }
        let item = NSMenuItem(title: L("Pins"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        item.submenu = menu
        menuItems.add(item)
        refreshMenus()
        return item
    }

    private func refreshMenus() {
        for menuItem in menuItems.allObjects {
            menuItem.isEnabled = !pins.isEmpty
            for item in menuItem.submenu?.items ?? [] {
                guard let command = item.representedObject as? Command else { continue }
                item.isEnabled = pins.contains(where: command.doesAnything)
            }
        }
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let command = item.representedObject as? Command else { return }
        for pin in pins where command.doesAnything(to: pin) {
            switch command {
            case .unlockAll:
                var options = pin.options
                options.isLocked = false
                pin.setOptions(options)
            case .hideAll, .showAll:
                pin.isHidden = command == .hideAll
                settle(pin)
            case .closeAll:
                pin.close()
            }
        }
        refreshMenus()
    }
}

extension PinBoard: PinWindowControllerDelegate {
    func pinWindowDidClose(_ pin: PinWindowController) {
        pins.removeAll { $0 === pin }
        refreshMenus()
    }

    func pinWindowDidMove(_ pin: PinWindowController) {}

    func pinWindowDidChangeOptions(_ pin: PinWindowController) {
        settle(pin)
        refreshMenus()
    }
}
