import Cocoa

/// A line of text on top of something that floats on the screen: what a
/// button of a preview card does, or how to free a pin that was just locked.
///
/// macOS's own tooltips can't do this. macshot can't take one off the screen,
/// so one that is up when a capture starts is in the picture. This is a child
/// of the window it explains: it moves with it and leaves the screen with it,
/// and what keeps that window out of a recording keeps this out too.
final class FloatingHintPanel: NSPanel {
    /// False while macshot captures or records; AppDelegate sets it at launch.
    /// A window that opens during a take would be in it.
    static var mayAppear: () -> Bool = { true }

    private let pill = HintPillView()
    private var hiding: DispatchWorkItem?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        // A window that fades out is still in a capture that starts right away.
        animationBehavior = .none
        contentView = pill
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// What it says right now, nil while it is hidden.
    var shownText: String? { isVisible ? pill.text : nil }

    static func size(for text: String) -> NSSize {
        let width = (text as NSString).size(withAttributes: [.font: HintPillView.font]).width
        return NSSize(width: ceil(width) + 16, height: 22)
    }

    /// Shows `text` over `owner` until `hide()`, or for `seconds`.
    func show(_ text: String, in frame: NSRect, over owner: NSWindow, for seconds: TimeInterval? = nil) {
        hide()
        guard Self.mayAppear(), owner.isVisible else { return }
        pill.text = text
        setFrame(frame, display: true)
        invalidateShadow()
        sharingType = owner.sharingType
        collectionBehavior = owner.collectionBehavior
        owner.addChildWindow(self, ordered: .above)
        // Another card of the stack can be in front of this one's.
        level = NSWindow.Level(owner.level.rawValue + 1)
        guard let seconds else { return }
        let task = DispatchWorkItem { [weak self] in self?.hide() }
        hiding = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    func hide() {
        hiding?.cancel()
        hiding = nil
        // Left attached, it would come back with the window it belongs to.
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

private final class HintPillView: NSView {
    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    var text = "" {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        // Opaque and with an edge, so it can be read over any picture.
        ToolbarLayout.bgColor.withAlphaComponent(1).setFill()
        shape.fill()
        ToolbarLayout.iconColor.withAlphaComponent(0.25).setStroke()
        shape.stroke()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: ToolbarLayout.iconColor, .paragraphStyle: style,
        ]
        let height = (text as NSString).size(withAttributes: attributes).height
        (text as NSString).draw(
            in: NSRect(x: 4, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 8, height: height),
            withAttributes: attributes)
    }
}

/// Where a hint goes. Pure, in screen coordinates.
nonisolated enum FloatingHintPlacement {
    private static let gap: CGFloat = 6

    /// The hint of a button in one of a card's corners. It goes next to the
    /// button, over the card, if the space up to the button in the other
    /// corner is wide enough. Otherwise it goes above the card for the upper
    /// buttons and below it for the lower ones, or to the other side where
    /// the screen ends.
    static func frame(size: NSSize, button: NSRect, card: NSRect, visible: NSRect) -> NSRect {
        let space = abs(card.midX - button.midX) * 2 - button.width
        if size.width + 2 * gap <= space {
            let x = button.midX < card.midX ? button.maxX + gap : button.minX - gap - size.width
            return NSRect(origin: NSPoint(x: x, y: (button.midY - size.height / 2).rounded()), size: size)
        }
        let x = (button.midX - size.width / 2).rounded()
        let above = NSRect(origin: NSPoint(x: x, y: card.maxY + gap), size: size)
        let below = NSRect(origin: NSPoint(x: x, y: card.minY - gap - size.height), size: size)
        let sides = button.midY > card.midY ? [above, below] : [below, above]
        let free = sides.first { $0.minY >= visible.minY && $0.maxY <= visible.maxY }
        return inside(visible, free ?? sides[0])
    }

    /// A hint about a whole window: in the middle of the part of it that is
    /// on the screen.
    static func centered(size: NSSize, over window: NSRect, visible: NSRect) -> NSRect {
        let part = window.intersection(visible)
        let middle = part.isEmpty ? window : part
        return inside(visible, NSRect(x: (middle.midX - size.width / 2).rounded(),
                                      y: (middle.midY - size.height / 2).rounded(),
                                      width: size.width, height: size.height))
    }

    private static func inside(_ visible: NSRect, _ frame: NSRect) -> NSRect {
        NSRect(x: max(visible.minX, min(frame.minX, visible.maxX - frame.width)),
               y: max(visible.minY, min(frame.minY, visible.maxY - frame.height)),
               width: frame.width, height: frame.height)
    }
}
