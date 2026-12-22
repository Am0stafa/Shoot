import CoreGraphics
import Foundation

/// What the window server shows, which is what a capture gets. AppKit calls a
/// window hidden as soon as it is ordered out, also while it still fades.
enum WindowServerProbe {
    static func shows(_ id: CGWindowID) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == id }
    }
}
