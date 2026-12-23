import Cocoa

/// Shows a combined picture, never enlarged. A capture that is dragged onto another one changes
/// places with it.
final class CombinePreview: NSView {

    private var picture: NSImage?
    /// Of the captures, in points of the picture.
    private var places: [NSRect] = []
    var onSwap: ((Int, Int) -> Void)?

    private var dragged: Int?
    private var target: Int?

    func show(_ picture: NSImage?, places: [NSRect]) {
        self.picture = picture
        self.places = places
        toolTip = places.count > 1 ? L("Drag a capture onto another one to swap them") : nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// Where the picture is drawn.
    private var frameOfPicture: NSRect {
        guard let size = picture?.size, size.width > 0, size.height > 0 else { return .zero }
        let room = bounds.insetBy(dx: 20, dy: 20)
        let factor = max(0, min(1, room.width / size.width, room.height / size.height))
        let width = size.width * factor, height = size.height * factor
        return backingAlignedRect(NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height),
                                  options: .alignAllEdgesNearest)
    }

    /// Where a capture is drawn.
    func frame(ofCapture index: Int) -> NSRect {
        guard let size = picture?.size, size.width > 0, size.height > 0 else { return .zero }
        let frame = frameOfPicture, place = places[index]
        let x = frame.width / size.width, y = frame.height / size.height
        return NSRect(x: frame.minX + place.minX * x, y: frame.minY + place.minY * y,
                      width: place.width * x, height: place.height * y)
    }

    private func capture(at point: NSPoint) -> Int? {
        places.indices.first { frame(ofCapture: $0).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let picture, let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = frameOfPicture
        // They show where the picture is see-through.
        TransparentCover.drawSquares(in: frame, of: context)
        picture.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                     hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        ToolbarLayout.accentColor.setStroke()
        for index in Set([dragged, target].compactMap { $0 }) where places.indices.contains(index) {
            let outline = NSBezierPath(rect: self.frame(ofCapture: index).insetBy(dx: -1, dy: -1))
            outline.lineWidth = 2
            outline.stroke()
        }
    }

    override func resetCursorRects() {
        guard places.count > 1 else { return }
        for index in places.indices { addCursorRect(frame(ofCapture: index), cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard places.count > 1 else { return }
        dragged = capture(at: convert(event.locationInWindow, from: nil))
        if dragged != nil { NSCursor.closedHand.set() }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragged != nil else { return }
        target = capture(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let swapped = (dragged, target)
        dragged = nil
        target = nil
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        if case let (one?, other?) = swapped, one != other { onSwap?(one, other) }
    }
}
