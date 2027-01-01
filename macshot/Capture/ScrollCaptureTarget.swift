import CoreGraphics
import Foundation

/// A window as macOS lists it. Lists run from front to back.
nonisolated struct ScrollWindow: Equatable {
    let id: CGWindowID
    let processID: pid_t
    let layer: Int
    let alpha: Double
    /// Screen points from the top left of the main display.
    let frame: CGRect

    init(id: CGWindowID, processID: pid_t, layer: Int = 0, alpha: Double = 1, frame: CGRect) {
        self.id = id
        self.processID = processID
        self.layer = layer
        self.alpha = alpha
        self.frame = frame
    }

    /// An entry of `CGWindowListCopyWindowInfo`.
    init?(_ entry: [String: Any]) {
        guard let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let processID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        self.init(id: id, processID: processID, layer: (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                  alpha: (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1, frame: frame)
    }

    /// The windows on screen, front to back.
    static func onScreen() -> [ScrollWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap(ScrollWindow.init)
    }

    /// An ordinary, visible window. Menus, notifications, the Dock and panels
    /// that float over everything are on other layers.
    fileprivate var isOrdinary: Bool { layer == 0 && alpha > 0.01 && frame.width >= 20 && frame.height >= 20 }
}

/// The window a scroll capture follows, and whether another app is in front of it.
///
/// Frames show whatever is in front, so a window that comes over the page would
/// be stitched into it, and Auto Scroll would scroll that window instead.
nonisolated struct ScrollCaptureTarget: Equatable {

    let windowID: CGWindowID
    let processID: pid_t
    /// How much of the area other windows hid when the capture started. The
    /// user selected it like that, so it is part of the picture.
    private let coveredAtStart: [CGWindowID: CGFloat]

    /// The window in the middle of `area`. Nil when there is none, for example
    /// on the desktop; then nothing counts as being in the way.
    /// - Parameters:
    ///   - area: the captured area, in the windows' coordinates.
    ///   - ownProcess: macshot itself, whose overlay and panels are over the area.
    init?(in windows: [ScrollWindow], area: CGRect, ownProcess: pid_t) {
        let others = windows.filter { $0.isOrdinary && $0.processID != ownProcess }
        guard let index = others.firstIndex(where: { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }) else { return nil }
        let target = others[index]
        windowID = target.id
        processID = target.processID
        var hidden: [CGWindowID: CGFloat] = [:]
        for window in others[..<index] where window.processID != target.processID {
            hidden[window.id] = Self.coverage(of: area, by: window)
        }
        coveredAtStart = hidden
    }

    /// Whether another app's window is over the captured area, or the page is
    /// gone from the screen. The page's own app may put what it likes in front:
    /// its menus and dialogs belong to the page.
    func isCovered(in windows: [ScrollWindow], area: CGRect, ownProcess: pid_t) -> Bool {
        let others = windows.filter { $0.isOrdinary && $0.processID != ownProcess }
        guard let index = place(in: others, area: area) else { return true }
        return others[..<index].contains { window in
            window.processID != processID && Self.coverage(of: area, by: window) > (coveredAtStart[window.id] ?? 0) + 64
        }
    }

    /// Whether the page is still somewhere on the screen.
    func isOnScreen(in windows: [ScrollWindow], area: CGRect, ownProcess: pid_t) -> Bool {
        place(in: windows.filter { $0.isOrdinary && $0.processID != ownProcess }, area: area) != nil
    }

    /// The page's window may be replaced by another of its app (full screen, a new window).
    private func place(in others: [ScrollWindow], area: CGRect) -> Int? {
        others.firstIndex { $0.id == windowID }
            ?? others.firstIndex { $0.processID == processID && $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }
    }

    /// Where the page's window is now.
    func frame(in windows: [ScrollWindow]) -> CGRect? { windows.first { $0.id == windowID }?.frame }

    /// Square points of `area` under `window`; a sliver at its edge is nothing.
    private static func coverage(of area: CGRect, by window: ScrollWindow) -> CGFloat {
        let shared = area.intersection(window.frame)
        guard !shared.isNull, shared.width >= 4, shared.height >= 4 else { return 0 }
        return shared.width * shared.height
    }
}
