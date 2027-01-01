import CoreGraphics
import Foundation

/// What the window server shows, which is what a capture gets. AppKit calls a
/// window hidden as soon as it is ordered out, also while it still fades.
enum WindowServerProbe {
    static func shows(_ id: CGWindowID) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == id }
    }

    /// Whether other apps may read what is in the window. Nil: there is none.
    static func isShared(_ id: CGWindowID) -> Bool? {
        let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return (windows.first?[kCGWindowSharingState as String] as? Int).map { $0 != 0 }
    }
}
