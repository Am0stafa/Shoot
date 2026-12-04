import Cocoa

/// A capture countdown on screen: the number in its disc (`CountdownView`)
/// with a hint below it. A borderless non-activating panel: showing it never
/// activates macshot and it never takes the keyboard, so the app being
/// captured stays active (hover states, open menus, active window chrome).
/// Escape reaches the countdown through `EscapeKeyListener`.
final class CountdownPanel: NSPanel, CountdownDisplay {

    private let content: CountdownContentView

    var onClick: (() -> Void)? {
        didSet { applyClickHandling() }
    }

    /// `center` is in screen coordinates. The panel stays on `screen`.
    init(centeredAt center: NSPoint, on screen: NSScreen?) {
        content = CountdownContentView(caption: L("Press Esc to cancel"))
        let size = content.frame.size
        var origin = NSPoint(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded())
        if let bounds = screen?.frame {
            origin.x = min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
            origin.y = min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
        }
        super.init(contentRect: NSRect(origin: origin, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the recorded area's border and scrim (.statusBar + 1).
        level = .statusBar + 2
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = content
        applyClickHandling()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var caption: String { content.caption.text }
    var remaining: Int { content.countdown.remaining }

    private func applyClickHandling() {
        content.onClick = onClick
        // Without a click action the pointer goes through, so a hover being
        // set up for a timed screenshot still lands on the app underneath.
        ignoresMouseEvents = onClick == nil
    }

    func show(remaining: Int) {
        update(remaining: remaining)
        orderFrontRegardless()
    }

    func update(remaining: Int) {
        content.countdown.remaining = remaining
        content.countdown.needsDisplay = true
    }
}

/// The disc on top, the hint centered below it.
final class CountdownContentView: NSView {

    /// `CountdownView` draws its disc inset 10 pt in a square this size.
    private static let discSide: CGFloat = 140

    let countdown: CountdownView
    let caption: CountdownCaptionView
    var onClick: (() -> Void)?

    init(caption text: String) {
        caption = CountdownCaptionView(text: text)
        let captionSize = caption.frame.size
        let width = max(Self.discSide, captionSize.width)
        let height = Self.discSide + captionSize.height
        countdown = CountdownView(frame: NSRect(x: ((width - Self.discSide) / 2).rounded(), y: captionSize.height,
                                                width: Self.discSide, height: Self.discSide))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        caption.setFrameOrigin(NSPoint(x: ((width - captionSize.width) / 2).rounded(), y: 0))
        addSubview(countdown)
        addSubview(caption)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // Clicks land here, not in the subviews.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { onClick != nil }

    override func mouseDown(with event: NSEvent) {
        guard let onClick else {
            super.mouseDown(with: event)
            return
        }
        // Once the event is handled: calling the countdown off closes and
        // releases this panel, which must not happen inside its own event.
        DispatchQueue.main.async { onClick() }
    }
}

/// "Press Esc to cancel" in a pill matching the disc.
final class CountdownCaptionView: NSView {

    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let height: CGFloat = 24
    private static let padding: CGFloat = 12

    let text: String

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: Self.font, .foregroundColor: NSColor.white.withAlphaComponent(0.9)]
    }

    init(text: String) {
        self.text = text
        let textWidth = (text as NSString).size(withAttributes: [.font: Self.font]).width
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(textWidth) + 2 * Self.padding, height: Self.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        string.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                    withAttributes: attributes)
    }
}
