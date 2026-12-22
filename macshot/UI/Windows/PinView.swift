import Cocoa

/// The picture of a pin, the controls on top of it, and the pointer over it.
/// Where the pin is and what it may do belongs to `PinWindowController`.
final class PinView: NSView {
    weak var pin: PinWindowController?

    private let image: NSImage
    /// A window capture has its own corners, and maybe its own shadow, so it
    /// is drawn as it is.
    private let isWindowCapture: Bool

    /// Where the picture is in the view. The window around it is in whole
    /// points, the picture isn't: stretched to them it would be blurred.
    private(set) var imageRect = NSRect.zero {
        didSet { if imageRect != oldValue { needsDisplay = true } }
    }
    /// What the user sees as the pin, and the part of that on the display.
    private var contentRect = NSRect.zero
    private var visiblePart = NSRect.zero {
        didSet { if visiblePart != oldValue { needsLayout = true } }
    }

    var opacity: CGFloat = 1 {
        didSet { if opacity != oldValue { needsDisplay = true } }
    }

    /// The controls appear when the pointer is over the pin.
    private(set) var isHovering = false {
        didSet { if isHovering != oldValue { needsLayout = true } }
    }
    let closeButton = PinControl(symbol: "xmark", label: L("Close"))
    let editButton = PinControl(symbol: "pencil", label: L("Open in Editor"))
    let percentButton = PinControl(symbol: nil, label: L("Actual Size"))

    init(image: NSImage, isWindowCapture: Bool) {
        self.image = image
        self.isWindowCapture = isWindowCapture
        super.init(frame: .zero)
        for (button, action) in [(closeButton, #selector(closeClicked)), (editButton, #selector(editClicked)),
                                 (percentButton, #selector(percentClicked))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `geometry` in a window that has its `windowFrame`.
    func show(_ geometry: PinGeometry, visiblePart: NSRect) {
        let window = geometry.windowFrame.origin
        imageRect = geometry.frame.offsetBy(dx: -window.x, dy: -window.y)
        contentRect = geometry.contentFrame.offsetBy(dx: -window.x, dy: -window.y)
        self.visiblePart = visiblePart.offsetBy(dx: -window.x, dy: -window.y)
        percentButton.text = "\(geometry.percent)%"
        needsLayout = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !isWindowCapture else {
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: opacity)
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: imageRect, xRadius: 6, yRadius: 6).addClip()
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: opacity)
        NSGraphicsContext.restoreGraphicsState()

        // Subtle border
        NSColor.white.withAlphaComponent(0.3 * opacity).setStroke()
        NSBezierPath(roundedRect: imageRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
    }

    // MARK: - Controls

    /// In the upper right corner of what can be seen, as many as have room.
    override func layout() {
        super.layout()
        let part = visiblePart
        let side = min(24, part.height - 4)
        let y = part.height < side + 12 ? part.midY - side / 2 : part.maxY - 6 - side
        var right = part.maxX - 6
        for button in [closeButton, editButton, percentButton] {
            let width = button === percentButton ? max(42, button.textWidth + 14) : side
            button.isHidden = !isHovering || side < 14 || right - width < part.minX + 6
            button.frame = NSRect(x: right - width, y: y, width: width, height: max(0, side))
            button.layer?.cornerRadius = max(0, side / 2)
            right -= width + 4
        }
    }

    @objc private func closeClicked() { pin?.close() }
    @objc private func editClicked() { pin?.edit() }
    @objc private func percentClicked() { pin?.showActualSize() }

    // MARK: - Pointer

    // The first click counts, in whatever app the user is.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        cursor(for: event).set()
    }

    override func mouseMoved(with event: NSEvent) {
        // They were taken away for a capture, with the pointer still here.
        isHovering = true
        cursor(for: event).set()
    }

    override func cursorUpdate(with event: NSEvent) { cursor(for: event).set() }

    override func mouseExited(with event: NSEvent) {
        guard pin?.isDragging != true else { return }
        pointerIsGone()
        NSCursor.arrow.set()
    }

    /// Nothing tells the view when its window leaves the screen or lets the
    /// pointer through.
    func pointerIsGone() {
        isHovering = false
        layoutSubtreeIfNeeded()
    }

    override func mouseDown(with event: NSEvent) {
        pin?.beginDrag(PinEdges(at: point(of: event), of: contentRect), at: screenPoint(of: event))
        cursor(for: event).set()
    }

    override func mouseDragged(with event: NSEvent) {
        pin?.drag(to: screenPoint(of: event))
        cursor(for: event).set()
    }

    override func mouseUp(with event: NSEvent) {
        pin?.endDrag()
        isHovering = bounds.contains(point(of: event))
        cursor(for: event).set()
    }

    private func cursor(for event: NSEvent) -> NSCursor {
        if let edges = pin?.draggedEdges { return edges.isEmpty ? .closedHand : .resizing(edges) }
        let point = point(of: event)
        guard bounds.contains(point), ![closeButton, editButton, percentButton].contains(where: {
            !$0.isHidden && $0.frame.contains(point)
        }) else { return .arrow }
        let edges = PinEdges(at: point, of: contentRect)
        return edges.isEmpty ? .openHand : .resizing(edges)
    }

    private func point(of event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    /// Where the pointer was when the event was made. The window may have
    /// moved since, so its own coordinates won't do.
    private func screenPoint(of event: NSEvent) -> NSPoint {
        event.cgEvent?.unflippedLocation ?? window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    // Scroll to zoom (mouse wheel and trackpad two-finger scroll)
    override func scrollWheel(with event: NSEvent) {
        // Momentum events keep arriving after the fingers lift. Letting them
        // zoom makes the target level impossible to stop on. Only live input
        // zooms (mouse wheels never set a momentum phase).
        guard event.momentumPhase == [] else { return }
        // Trackpads send fine-grained precise deltas. Classic mouse wheels send
        // discrete notch deltas in deltaY, and some mouse drivers leave
        // scrollingDeltaY at zero for them: fall back so every mouse works.
        let delta = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY
            : (event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY)
        guard abs(delta) > 0.0001 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.005 : 0.03
        // As far back as it came, and never below zero.
        pin?.zoom(by: exp(delta * sensitivity), around: screenPoint(of: event))
    }

    // Pinch to zoom
    override func magnify(with event: NSEvent) {
        pin?.zoom(by: 1 + event.magnification, around: screenPoint(of: event))
    }

    override func menu(for event: NSEvent) -> NSMenu? { pin?.makeMenu() }
}

/// A dark button that can be read on any picture.
final class PinControl: NSButton {
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            attributedTitle = NSAttributedString(string: text, attributes: [
                .font: UIFonts.monospacedDigit(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
            ])
        }
    }

    var textWidth: CGFloat { ceil(attributedTitle.size().width) }

    init(symbol: String?, label: String) {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        contentTintColor = .white
        isHidden = true
        if let symbol {
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        } else {
            imagePosition = .noImage
        }
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private extension NSCursor {
    static func resizing(_ edges: PinEdges) -> NSCursor {
        if #available(macOS 15.0, *), let position = FrameResizePosition(rawValue: edges.rawValue) {
            return .frameResize(position: position, directions: .all)
        }
        if edges.isSubset(of: [.left, .right]) { return .resizeLeftRight }
        return edges.isSubset(of: [.top, .bottom]) ? .resizeUpDown : .crosshair
    }
}
