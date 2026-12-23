import Cocoa

/// The window Capture Active Window takes.
struct FrontmostWindowTarget {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let title: String?
    /// The display that shows most of it.
    let screen: NSScreen
    /// Sheets, popovers or menus of it are open. They are windows of their own,
    /// which a capture of this one leaves out.
    let hasAttachedWindows: Bool
}

enum FrontmostWindowResolver {
    /// Reads the window list at once, so nothing that happens during the
    /// capture changes which window it takes. Nil without an active window.
    static func resolve(openedByLink: Bool) -> FrontmostWindowTarget? {
        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return nil }

        let windows = windowInfo.compactMap(WindowSelectionCandidate.init(windowInfo:))
        let displays: [(screen: NSScreen, bounds: CGRect)] = NSScreen.screens.compactMap { screen in
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? CGDirectDisplayID else { return nil }
            return (screen, CGDisplayBounds(displayID))
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        guard let window = FrontmostWindowSelection.select(
            from: windows,
            displays: displays.map(\.bounds),
            frontmostPID: frontmost?.processIdentifier,
            ownPID: getpid(),
            finderPID: NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
            openedByLink: openedByLink
        ), let display = FrontmostWindowSelection.displayIndex(
            showingMostOf: window.bounds, displays: displays.map(\.bounds)
        ) else { return nil }

        return FrontmostWindowTarget(
            windowID: window.id,
            ownerPID: window.ownerPID,
            title: window.title,
            screen: displays[display].screen,
            hasAttachedWindows: FrozenWindow(window.id, in: windows)?.attached.isEmpty == false
        )
    }
}
