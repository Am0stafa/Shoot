import Cocoa

/// Moves the two strips of an overlay or an editor window by their grips and
/// knows where the user has put them. A strip nobody moved stays wherever the
/// automatic layout puts it. Nothing is saved: the next capture and the next
/// editor window start with both strips in their automatic places.
final class ToolbarMover {
    deinit {}  // as in Annotation: goes with the overlay

    /// The corner with the grip of each strip that was moved. That corner
    /// stays when the strip gets more or fewer buttons.
    private var places: [ToolbarStripView.Orientation: NSPoint] = [:]
    private var strips: [ToolbarStripView] = []
    private var topLeftAtPress = NSPoint.zero

    /// A strip leaves its place: popovers of its buttons have to go.
    var onBegin: (() -> Void)?
    /// A strip was moved or put back, or the editor window changed size.
    var onLayoutChange: (() -> Void)?
    /// The grip under the pointer, nil when it left one.
    var onHover: ((ToolbarDragHandleView?) -> Void)?

    /// The view of the editor window that has the strips in it. An overlay
    /// never changes size, so it needs none.
    weak var container: NSView? {
        didSet {
            guard container !== oldValue else { return }
            NotificationCenter.default.removeObserver(self)
            guard let container else { return }
            containerSize = container.frame.size
            // Not the views' own autoresizing: it would shift a strip that
            // was just placed for the new size, or its options row, again.
            NotificationCenter.default.addObserver(
                self, selector: #selector(containerDidResize),
                name: NSView.frameDidChangeNotification, object: container)
        }
    }
    private var containerSize = NSSize.zero

    func attach(to strip: ToolbarStripView) {
        strips.append(strip)
        let grip = strip.dragHandle
        grip.onBegin = { [weak self, weak strip] in
            guard let self, let strip else { return }
            self.topLeftAtPress = NSPoint(x: strip.frame.minX, y: strip.frame.maxY)
            strip.clearInteractionState()
            self.onHover?(nil)
            self.onBegin?()
        }
        grip.onDrag = { [weak self, weak strip] start, current in
            guard let self, let strip else { return }
            self.places[strip.orientation] = NSPoint(x: self.topLeftAtPress.x + current.x - start.x,
                                                     y: self.topLeftAtPress.y + current.y - start.y)
            self.onLayoutChange?()
        }
        grip.onReset = { [weak self, weak strip] in
            guard let self, let strip else { return }
            self.places[strip.orientation] = nil
            self.onHover?(nil)
            self.onLayoutChange?()
        }
        grip.onHover = { [weak self, weak strip, weak grip] isInside in
            // macOS sometimes forgets to tell a button that the pointer left it.
            if isInside { strip?.clearInteractionState(clearPressed: false) }
            self?.onHover?(isInside ? grip : nil)
        }
    }

    /// The place of a strip the user moved, or nil when it has its automatic one.
    func group(for strip: ToolbarStripView, optionsSize: NSSize = .zero, optionsAbove: Bool = false,
               bounds: NSRect, obstructions: [NSRect] = []) -> ToolbarPlacement.Group? {
        guard let topLeft = places[strip.orientation] else { return nil }
        return ToolbarPlacement.group(barAt: topLeft, barSize: strip.frame.size, optionsSize: optionsSize,
                                      optionsAbove: optionsAbove, bounds: bounds, obstructions: obstructions)
    }

    /// The hand over a grip, everywhere while one is held, nil elsewhere.
    func cursor(at windowPoint: NSPoint) -> NSCursor? {
        let grips = strips.filter { !$0.isHidden }.map(\.dragHandle)
        return (grips.first(where: \.isPressed)
                ?? grips.first { $0.bounds.contains($0.convert(windowPoint, from: nil)) })?.cursor
    }

    /// Both strips go back to their automatic places with the next layout.
    func reset() {
        places.removeAll()
        strips.forEach { $0.dragHandle.cancelDrag() }
    }

    @objc private func containerDidResize() {
        guard let size = container?.frame.size, size != containerSize else { return }
        for strip in strips {
            places[strip.orientation] = places[strip.orientation].map {
                ToolbarPlacement.topLeft($0, barSize: strip.frame.size, afterResizing: containerSize, to: size)
            }
        }
        containerSize = size
        onLayoutChange?()
    }
}
