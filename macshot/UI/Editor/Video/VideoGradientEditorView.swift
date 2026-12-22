import AppKit

/// The colors of a custom gradient in a row, with a handle for each. Drag a
/// handle to move its color, click an empty place to add one there.
final class VideoGradientBar: NSView {
    var gradient: VideoCustomGradient {
        didSet {
            selected = min(selected, gradient.stops.count - 1)
            needsDisplay = true
        }
    }
    /// The stop the controls below the bar work on.
    var selected = 0 { didSet { needsDisplay = true } }
    /// A drag begins, changes the gradient, and ends. A drag is one change.
    var onBegin: (() -> Void)?
    var onChange: ((VideoCustomGradient) -> Void)?
    var onEnd: (() -> Void)?
    /// Another stop was picked.
    var onSelect: (() -> Void)?

    private static let handle: CGFloat = 18
    /// Distance between the mouse and the handle being dragged; nil outside a drag.
    private var grab: CGFloat?

    init(gradient: VideoCustomGradient) {
        self.gradient = gradient
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Gradient"))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var bar: NSRect { bounds.insetBy(dx: Self.handle / 2 + 1, dy: 4) }

    private func center(of index: Int) -> NSPoint {
        NSPoint(x: bar.minX + bar.width * CGFloat(gradient.stops[index].location), y: bounds.midY)
    }

    private func location(at x: CGFloat) -> Double { Double((x - bar.minX) / max(1, bar.width)) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var row = gradient
        row.kind = .linear
        row.angle = 90
        context.saveGState()
        NSBezierPath(roundedRect: bar, xRadius: 6, yRadius: 6).addClip()
        row.draw(in: bar, context: context, flipped: isFlipped)
        context.restoreGState()
        // The selected handle last and larger: it stays reachable under others,
        // and it stands out on a gradient of any color.
        for index in gradient.stops.indices.sorted(by: { ($0 == selected ? 1 : 0) < ($1 == selected ? 1 : 0) }) {
            let c = center(of: index), ring: CGFloat = index == selected ? 3 : 2
            let size = (index == selected ? Self.handle : Self.handle - 5) - ring
            let knob = NSBezierPath(ovalIn: NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size))
            NSColor(gradient.stops[index].color).setFill()
            knob.fill()
            NSColor(white: 0, alpha: 0.45).setStroke()
            knob.lineWidth = ring + 2
            knob.stroke()
            NSColor.white.setStroke()
            knob.lineWidth = ring
            knob.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let near = gradient.stops.indices.filter { abs(center(of: $0).x - p.x) <= Self.handle / 2 + 2 }
        let hit = near.contains(selected) ? selected : near.min { abs(center(of: $0).x - p.x) < abs(center(of: $1).x - p.x) }
        guard hit != nil || (gradient.canAddStop && bar.insetBy(dx: -2, dy: -4).contains(p)) else { return }
        onBegin?()
        if let hit { selected = hit } else {
            var changed = gradient
            guard let added = changed.addStop(at: location(at: p.x)) else { onEnd?(); return }
            gradient = changed
            selected = added
            onChange?(changed)
        }
        onSelect?()
        grab = p.x - center(of: selected).x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        var changed = gradient
        changed.moveStop(at: selected, to: location(at: convert(event.locationInWindow, from: nil).x - grab))
        guard changed != gradient else { return }
        gradient = changed
        onChange?(changed)
    }

    override func mouseUp(with event: NSEvent) { finishDrag() }

    /// A panel rebuilt under the mouse still ends the change.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { finishDrag() }
    }

    private func finishDrag() {
        guard grab != nil else { return }
        grab = nil
        onEnd?()
    }
}

/// A button showing a gradient exactly as the video gets it.
final class VideoGradientSwatch: NSButton {
    var gradient: VideoCustomGradient { didSet { needsDisplay = true } }
    /// Whether it is the background in use.
    var isChosen = false { didSet { needsDisplay = true } }

    init(gradient: VideoCustomGradient, target: AnyObject?, action: Selector?) {
        self.gradient = gradient
        super.init(frame: .zero)
        isBordered = false
        title = ""
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 64).isActive = true
        heightAnchor.constraint(equalToConstant: 38).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 3, dy: 3)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        context.saveGState()
        shape.addClip()
        gradient.draw(in: rect, context: context, flipped: isFlipped)
        context.restoreGState()
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: isChosen ? -2 : 0.5, dy: isChosen ? -2 : 0.5), xRadius: 8, yRadius: 8)
        ring.lineWidth = isChosen ? 2 : 1
        (isChosen ? NSColor.white : NSColor(white: 1, alpha: 0.12)).setStroke()
        ring.stroke()
    }
}

extension VideoCustomGradient {
    /// Where a custom gradient starts: the built-in one the user was looking
    /// at, in its own direction.
    init(like style: BeautifyStyle) {
        var stops = style.stops.map { Stop($0.0.videoRGBA, at: Double($0.1)) }
        while stops.count > Self.stopCount.upperBound { stops.remove(at: stops.count / 2) }
        // Built-in angles run counterclockwise from the right.
        self.init(angle: 90 - Double(style.angle), stops: stops)
    }
}

extension VideoBackgroundStyle {
    /// The user's own gradient. Until there is one, what it would start as:
    /// the built-in gradient that is picked.
    var ownGradient: VideoCustomGradient {
        customGradient ?? VideoCustomGradient(like: BeautifyRenderer.styles[VideoGradientCatalog.styleIndex(for: gradientID)])
    }
}
