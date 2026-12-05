import AppKit

/// When macshot, a menu bar app, shows in the Dock: the `.regular`
/// activation policy, which `lsappinfo` reports as type "Foreground".
///
/// An image editor, the video editor and Settings switch to `.regular` every
/// time one opens. `AppDelegate.returnFocusIfNeeded()` switches back to
/// `.accessory` only when nothing could still come back on screen: no titled
/// window visible or minimized, no window hidden for a capture, and no image
/// or video editor open in any state (minimized, hidden with macshot, or a
/// video still being prepared). Counting only visible windows dropped a
/// minimized editor's Dock icon as soon as another capture ended.
///
/// `scripts/build-local.sh` relies on this rule. Quitting closes an image
/// editor without asking to save, so the script asks again before quitting
/// a copy that shows in the Dock. Builds that follow the rule declare
/// `infoPlistKey` in Info.plist; for a copy without it, being out of the
/// Dock doesn't prove that no editor is open.
nonisolated enum DockPresence {

    /// Info.plist key (Boolean, true) declaring that a build keeps this rule.
    static let infoPlistKey = "MacshotDockShowsOpenEditors"

    /// What the rule needs to know about one titled window.
    struct Window {
        var isVisible: Bool
        var isMiniaturized: Bool
    }

    /// Whether macshot keeps its Dock icon. `openEditors` counts image and
    /// video editors. A closed window that is still allocated is neither
    /// visible nor minimized, so it doesn't count.
    static func keepsDockIcon(titledWindows: [Window], hasStashedWindows: Bool, openEditors: Int) -> Bool {
        hasStashedWindows || openEditors > 0
            || titledWindows.contains { $0.isVisible || $0.isMiniaturized }
    }

    /// The titled windows among `windows`, as `keepsDockIcon` takes them.
    @MainActor
    static func titledWindows(_ windows: [NSWindow]) -> [Window] {
        windows.filter { $0.styleMask.contains(.titled) }
            .map { Window(isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized) }
    }
}
