import Cocoa

/// A window as it lay on the screen when the screen was frozen, from the window
/// list of that moment. Later is too late: popovers and menus close when the
/// overlay takes the keyboard, and windows can move under it.
///
/// Frames are in CG global coordinates (top-left origin).
nonisolated struct FrozenWindow {

    /// A window in front of it.
    struct Neighbor: Equatable {
        let frame: CGRect
        /// A sheet, popover or menu of the window: part of its picture.
        let isAttached: Bool
        /// Not the Dock and the menu bar, nor a helper window too small to see.
        let castsShadow: Bool

        /// With its shadow. The key window's, the largest there is, reaches
        /// 56 pt to the sides, 38 up and 74 down.
        fileprivate var reach: CGRect {
            guard castsShadow else { return frame }
            return CGRect(x: frame.minX - 58, y: frame.minY - 40, width: frame.width + 116, height: frame.height + 116)
        }

        /// The part of `window` this one can change: where it lies on it, or
        /// else where its shadow could fall.
        fileprivate func area(on window: CGRect) -> CGRect {
            let overlap = frame.intersection(window)
            return min(overlap.width, overlap.height) < FrozenWindow.smallestSide ? reach.intersection(window) : overlap
        }
    }

    let frame: CGRect
    /// Front to back.
    let inFront: [Neighbor]

    var attached: [CGRect] { inFront.filter(\.isAttached).map(\.frame) }

    /// Where the sheets, popovers and menus lie on the window, each with the room
    /// its shadow takes.
    private var surroundings: [CGRect] {
        attached.map { $0.insetBy(dx: -80, dy: -80).intersection(frame) }.filter { !$0.isEmpty }
    }

    /// Apps keep helper windows of a few points on screen.
    private static let smallestSide: CGFloat = 10
    private static let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
    private static let flatLayers = dockLayer...Int(CGWindowLevelForKey(.statusWindow))

    init(frame: CGRect, inFront: [Neighbor]) {
        self.frame = frame
        self.inFront = inFront
    }

    /// `windows` is the window list, front to back. Nil when the window isn't in it.
    ///
    /// A window's sheets, popovers and menus are windows of their own, and
    /// ScreenCaptureKit leaves them out of its capture. They are its app's
    /// windows in front of it that are centered on it (sheets), untitled
    /// (alerts, popovers) or above the normal level (menus). A second document
    /// window is none of these.
    ///
    /// One of them over the whole frame is left out: it is a clear helper window, or
    /// an alert larger than its small window. It covers nothing, for what it showed
    /// belongs to the picture as well.
    init?(_ id: CGWindowID, in windows: [WindowSelectionCandidate]) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return nil }
        let window = windows[index], frame = window.bounds
        self.init(frame: frame, inFront: windows[..<index].compactMap { other in
            let isAttached = other.ownerPID == window.ownerPID && other.bounds.intersects(frame)
                && (abs(other.bounds.midX - frame.midX) <= 1 || other.isUnnamed || other.layer > 0)
            guard !(isAttached && other.bounds.contains(frame)) else { return nil }
            return Neighbor(
                frame: other.bounds, isAttached: isAttached,
                castsShadow: min(other.bounds.width, other.bounds.height) >= Self.smallestSide
                    && !Self.flatLayers.contains(other.layer))
        })
    }

    /// What of it lies on one display.
    func part(on display: CGRect) -> FrozenWindow {
        FrozenWindow(frame: frame.intersection(display), inFront: inFront)
    }

    /// Whether the window has the same frame later on.
    func isStill(at later: CGRect) -> Bool {
        later.insetBy(dx: -0.5, dy: -0.5).contains(frame) && frame.insetBy(dx: -0.5, dy: -0.5).contains(later)
    }

    /// Whether the frozen screen shows this window in a rect and nothing on it,
    /// or nothing but the shadow of a sheet, popover or menu (`inShadow`).
    typealias Comparison = (_ rect: CGRect, _ inShadow: Bool) -> Bool

    /// The other windows that show on this one, with themselves or with their
    /// shadow. Many a window in front is clear and shows nothing, so it is the
    /// pixels that tell.
    func covers(_ showsOnlyTheWindow: Comparison) -> [Neighbor] {
        inFront.filter { other in
            let area = other.area(on: frame)
            guard !other.isAttached, !area.isEmpty else { return false }
            // A sheet hides what lies under it, and its shadow lies around it.
            let places = [area].subtracting(surroundings)
            guard places.allSatisfy({ showsOnlyTheWindow($0, false) }) else { return true }
            return !(isAwayFromAttached(other, showsOnlyTheWindow) ?? !places.isEmpty)
        }
    }

    /// Where the window's sheets, popovers and menus show, with their shadow and
    /// without `covers`, the other windows on this one.
    func attachedAreas(without covers: [Neighbor], _ showsOnlyTheWindow: Comparison) -> [CGRect] {
        let others = covers.filter { isAwayFromAttached($0, showsOnlyTheWindow) != true }
        return attached.subtracting(others.map(\.frame)) + surroundings.subtracting(others.map(\.reach))
    }

    /// Some apps keep a window as large as the display, clear except for the little
    /// they show in it. What shows of such a window is away from the sheets,
    /// popovers and menus when nothing crosses the line around them. Nil for a
    /// window that doesn't hold them all.
    private func isAwayFromAttached(_ other: Neighbor, _ showsOnlyTheWindow: Comparison) -> Bool? {
        let surroundings = surroundings
        guard surroundings.allSatisfy(other.frame.contains) else { return nil }
        return surroundings.subtracting(surroundings.map { $0.insetBy(dx: 4, dy: 4) } + attached)
            .allSatisfy { showsOnlyTheWindow($0, true) }
    }

    // MARK: - The window list

    /// The windows on the screen now, front to back.
    @MainActor static func windowsOnScreen() -> [WindowSelectionCandidate] {
        let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let screens = NSScreen.screens, primaryHeight = screens.first?.frame.height ?? 0
        func global(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        return withoutClearDock(
            list.compactMap(WindowSelectionCandidate.init(windowInfo:)),
            displays: screens.map { (global($0.frame), global($0.visibleFrame)) })
    }

    /// The windows that can be in a picture of the screen that was asked for when the
    /// list was `earlier` and has just arrived. That takes a third of a second, and
    /// what came or went meanwhile may be in it.
    @MainActor static func windowsOnScreen(since earlier: [WindowSelectionCandidate]) -> [WindowSelectionCandidate] {
        adding(windowsOnScreen(), to: earlier)
    }

    /// Leaves out macshot's own new windows: they are the overlays of other displays.
    static func adding(
        _ now: [WindowSelectionCandidate], to earlier: [WindowSelectionCandidate]
    ) -> [WindowSelectionCandidate] {
        now.filter { window in window.ownerPID != getpid() && !earlier.contains { $0.id == window.id } } + earlier
    }

    /// The Dock's window is as large as its display, and clear except for the
    /// Dock. As it is it would lie on every window, and any change on one, like
    /// a blinking caret, would look like the Dock covering it.
    static func withoutClearDock(
        _ windows: [WindowSelectionCandidate], displays: [(frame: CGRect, visible: CGRect)]
    ) -> [WindowSelectionCandidate] {
        windows.flatMap { window -> [WindowSelectionCandidate] in
            guard window.layer == dockLayer, let display = displays.first(where: { $0.frame == window.bounds })
            else { return [window] }
            let dock = [(display.visible.minX - display.frame.minX, CGRectEdge.minXEdge),
                        (display.frame.maxX - display.visible.maxX, .maxXEdge),
                        (display.frame.maxY - display.visible.maxY, .maxYEdge)].filter { $0.0 >= smallestSide }
            // One that hides takes no room, but may be out at any of these edges.
            let edges = dock.isEmpty ? [(128, .minXEdge), (128, .maxXEdge), (128, .maxYEdge)] : dock
            return edges.map { size, edge in
                WindowSelectionCandidate(
                    id: window.id, ownerPID: window.ownerPID, layer: window.layer,
                    bounds: display.frame.divided(atDistance: size, from: edge).slice, title: window.title)
            }
        }
    }
}

extension CGRect {
    /// What is left of this rect without `other`: up to four pieces.
    nonisolated func subtracting(_ other: CGRect) -> [CGRect] {
        let hole = intersection(other)
        guard !hole.isEmpty else { return isEmpty ? [] : [self] }
        return [CGRect(x: minX, y: minY, width: width, height: hole.minY - minY),
                CGRect(x: minX, y: hole.maxY, width: width, height: maxY - hole.maxY),
                CGRect(x: minX, y: hole.minY, width: hole.minX - minX, height: hole.height),
                CGRect(x: hole.maxX, y: hole.minY, width: maxX - hole.maxX, height: hole.height)]
            .filter { !$0.isEmpty }
    }
}

private extension [CGRect] {
    nonisolated func subtracting(_ others: [CGRect]) -> [CGRect] {
        others.reduce(self) { pieces, other in pieces.flatMap { $0.subtracting(other) } }
    }
}
