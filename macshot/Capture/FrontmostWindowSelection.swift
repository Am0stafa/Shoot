import CoreGraphics
import Foundation

/// A window as the window server lists it, in CG global coordinates
/// (top-left origin).
nonisolated struct WindowSelectionCandidate: Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let layer: Int
    let bounds: CGRect
    let title: String?

    /// Sheets, popovers and suggestion lists are windows without a name.
    var isUnnamed: Bool { trimmedTitle.isEmpty }

    fileprivate var trimmedTitle: String {
        title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    init(id: CGWindowID, ownerPID: pid_t, layer: Int, bounds: CGRect, title: String?) {
        self.id = id
        self.ownerPID = ownerPID
        self.layer = layer
        self.bounds = bounds
        self.title = title
    }

    /// An entry of `CGWindowListCopyWindowInfo`. Nil for a window that can't
    /// be seen.
    init?(windowInfo info: [String: Any]) {
        guard let id = (info[kCGWindowNumber as String] as? Int).flatMap(CGWindowID.init(exactly:)),
              let ownerPID = (info[kCGWindowOwnerPID as String] as? Int).flatMap(pid_t.init(exactly:)),
              let layer = info[kCGWindowLayer as String] as? Int,
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary),
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
        else { return nil }
        self.init(id: id, ownerPID: ownerPID, layer: layer, bounds: bounds,
                  title: info[kCGWindowName as String] as? String)
    }
}

/// Which window "the active window" is, for a capture without a selection.
/// Pure; `FrontmostWindowResolver` reads the window list.
nonisolated enum FrontmostWindowSelection {

    /// Below the Dock: the menu bar, status items and open menus above it are
    /// nobody's window.
    private static let windowLayers = 0..<Int(CGWindowLevelForKey(.dockWindow))
    private static let modalPanelLayer = Int(CGWindowLevelForKey(.modalPanelWindow))
    /// Apps keep helper windows of a few points on screen.
    private static let smallestSide: CGFloat = 10

    /// - Parameters:
    ///   - windows: The window list, front to back.
    ///   - displays: The frames of the connected displays.
    ///   - frontmostPID: The active app. With nothing of it on screen there is
    ///     no active window: another app's is not what was asked for.
    ///   - ownPID: macshot. Its own windows count while it is the active app,
    ///     except when a macshot:// link made it so (`openedByLink`): then the
    ///     app below is the one the user is in.
    ///   - finderPID: Finder, whose Quick Look preview is a window in its own
    ///     right although it has no name.
    static func select(
        from windows: [WindowSelectionCandidate],
        displays: [CGRect],
        frontmostPID: pid_t?,
        ownPID: pid_t,
        finderPID: pid_t? = nil,
        openedByLink: Bool = false
    ) -> WindowSelectionCandidate? {
        let visible = windows.filter { window in
            windowLayers.contains(window.layer)
                && window.bounds.width > smallestSide && window.bounds.height > smallestSide
                && displays.contains { $0.intersects(window.bounds) }
        }
        func activeWindow(of pid: pid_t?) -> WindowSelectionCandidate? {
            self.activeWindow(among: visible.filter { $0.ownerPID == pid }, inFinder: pid == finderPID)
        }

        if let frontmostPID, frontmostPID != ownPID { return activeWindow(of: frontmostPID) }
        let below = visible.filter { $0.ownerPID != ownPID }
        let nextPID = (below.first { $0.layer == 0 } ?? below.first)?.ownerPID
        return openedByLink
            ? activeWindow(of: nextPID) ?? activeWindow(of: ownPID)
            : activeWindow(of: ownPID) ?? activeWindow(of: nextPID)
    }

    /// The position in `displays` of the one that shows most of a window.
    static func displayIndex(showingMostOf bounds: CGRect, displays: [CGRect]) -> Int? {
        func area(_ index: Int) -> CGFloat {
            let shared = displays[index].intersection(bounds)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = displays.indices.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        return best
    }

    /// One app's active window, of its `windows` front to back. A dialog that
    /// blocks the app comes first, then the ordinary windows, and a floating
    /// one (a palette, or a player kept on top) only when it is all there is.
    private static func activeWindow(
        among windows: [WindowSelectionCandidate], inFinder: Bool
    ) -> WindowSelectionCandidate? {
        let usable = windows.enumerated()
            .filter { !isTinyGenericAuxiliary($1, windowsBehind: windows.dropFirst($0 + 1)) }
            .map(\.element)
        if let dialog = usable.first(where: { $0.layer == modalPanelLayer }) { return dialog }
        guard var position = usable.firstIndex(where: { $0.layer == 0 }) ?? usable.indices.first else { return nil }
        // Sheets and popovers belong to a window behind them, which is the
        // one to capture (with them on it, `SnappedWindowCompositor`).
        while !inFinder, let owner = usable.indices.dropFirst(position + 1).first(where: {
            isAttached(usable[position], to: usable[$0])
        }) {
            position = owner
        }
        return usable[position]
    }

    /// Whether an unnamed window in front of `window` is part of it. A sheet
    /// is centered on its window. Anything else is judged by the names: an app
    /// that names its windows leaves only popovers and the like without one,
    /// but two unnamed windows may well be two documents.
    private static func isAttached(_ front: WindowSelectionCandidate, to window: WindowSelectionCandidate) -> Bool {
        guard front.isUnnamed, front.bounds.intersects(window.bounds),
              front.bounds.width <= window.bounds.width, front.bounds.height <= window.bounds.height,
              front.bounds.size != window.bounds.size
        else { return false }
        return !window.isUnnamed || abs(front.bounds.midX - window.bounds.midX) <= 1
    }

    /// AppKit can expose a field-editor window as a layer-zero Quartz window
    /// immediately above the application's normal window. Reject only a
    /// generic-titled candidate that is dramatically smaller in both
    /// dimensions than a usable same-process window behind it.
    private static func isTinyGenericAuxiliary(
        _ candidate: WindowSelectionCandidate,
        windowsBehind: ArraySlice<WindowSelectionCandidate>
    ) -> Bool {
        guard candidate.isUnnamed || candidate.trimmedTitle.caseInsensitiveCompare("Window") == .orderedSame else {
            return false
        }

        let minimumDimensionRatio: CGFloat = 4
        let maximumOriginInset: CGFloat = 16
        return windowsBehind.contains { window in
            let leadingInset = candidate.bounds.minX - window.bounds.minX
            let topInset = candidate.bounds.minY - window.bounds.minY
            return window.layer == 0
                && window.bounds.contains(candidate.bounds)
                && leadingInset <= maximumOriginInset
                && topInset <= maximumOriginInset
                && window.bounds.width >= candidate.bounds.width * minimumDimensionRatio
                && window.bounds.height >= candidate.bounds.height * minimumDimensionRatio
        }
    }
}
