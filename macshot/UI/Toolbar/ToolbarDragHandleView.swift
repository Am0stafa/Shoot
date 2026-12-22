import Cocoa

/// The grip of a toolbar strip. It takes every click on itself, so moving a
/// strip never draws and never touches the selection.
final class ToolbarDragHandleView: NSView {
    /// How far the pointer goes before a press moves the strip. A shaky
    /// double-click must not move it first.
    static let dragThreshold: CGFloat = 3

    var vertical = false
    /// The strip starts to move.
    var onBegin: (() -> Void)?
    /// Where the press was and where the pointer is, in screen points: the
    /// grip moves with the strip, so its own coordinates won't do.
    var onDrag: ((NSPoint, NSPoint) -> Void)?
    var onReset: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private var pressPoint: NSPoint?
    private var isDragging = false
    private var trackingArea: NSTrackingArea?

    var isPressed: Bool { pressPoint != nil }
    var cursor: NSCursor { isPressed ? .closedHand : .openHand }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.handle)
        setAccessibilityLabel(Self.explanation)
    }

    required init?(coder: NSCoder) { fatalError() }

    static var explanation: String { L("Drag to move · Double-click to reset") }

    override func draw(_ dirtyRect: NSRect) {
        ToolbarLayout.iconColor.withAlphaComponent(0.65).setFill()
        for a in [-2.0, 2.0] {
            for b in [-4.0, 0.0, 4.0] {
                let offset = vertical ? NSPoint(x: b, y: a) : NSPoint(x: a, y: b)
                NSBezierPath(ovalIn: NSRect(x: bounds.midX + offset.x - 1,
                                           y: bounds.midY + offset.y - 1,
                                           width: 2, height: 2)).fill()
            }
        }
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        cursor.set()
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    // MARK: - Drag

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        isDragging = false
        if event.clickCount == 2 {
            pressPoint = nil
            onReset?()
            return
        }
        pressPoint = screenPoint(for: event)
        cursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressPoint else { return }
        let point = screenPoint(for: event)
        if !isDragging {
            guard hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= Self.dragThreshold else { return }
            isDragging = true
            onBegin?()
        }
        onDrag?(pressPoint, point)
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        cancelDrag()
        // At an edge the strip stays behind the pointer.
        let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
        (isInside ? cursor : .arrow).set()
    }

    // The canvas has its own right click: anchor points, the color wheel.
    override func rightMouseDown(with event: NSEvent) {}

    /// The overlay can go away with the button still down.
    func cancelDrag() {
        pressPoint = nil
        isDragging = false
    }

    private func screenPoint(for event: NSEvent) -> NSPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }
}
