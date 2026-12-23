import Cocoa

/// The line of text next to the recording bar: what the button under the
/// pointer does, and what just happened.
///
/// Tooltips can't do this. macOS shows none for an app in the background,
/// which macshot is during a take, and one that did show would be in the
/// recording. This panel stays on screen for the whole take, empty most of
/// the time: one that opened during a take would have to wait until the take
/// leaves it out.
final class RecordingHUDHintPanel: NSPanel {
    /// Room for two lines. A line about an app with a long name, or in a language
    /// with long words, doesn't fit in one, and its end says what to do.
    static let size = NSSize(width: 520, height: 38)
    private static let margin = NSSize(width: 8, height: 4)
    private let pill = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var hideTimer: Timer?
    /// The middle of the bar, in this panel's coordinates.
    private var barMidX = size.width / 2
    private var isBelowBar = false
    private(set) var text: String?
    /// What the line says while nothing else does.
    var restingText: String? {
        didSet { if restingText != oldValue, text == nil || text == oldValue { hide() } }
    }

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar + 2
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        takeRole = .never

        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 6
        pill.isHidden = true
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.isSelectable = false
        label.maximumNumberOfLines = 2
        label.cell?.truncatesLastVisibleLine = true
        pill.addSubview(label)
        content.addSubview(pill)
        contentView = content
        applyColors()
    }

    override var canBecomeKey: Bool { false }

    func applyColors() {
        pill.layer?.backgroundColor = ToolbarLayout.bgColor.withAlphaComponent(0.94).cgColor
        label.textColor = ToolbarLayout.iconColor
    }

    /// Goes next to the recording bar at `bar`, on the screen part `visible`.
    func place(nextTo bar: NSRect, in visible: NSRect?) {
        let origin = Self.origin(for: bar, in: visible)
        barMidX = bar.midX - origin.x
        isBelowBar = origin.y < bar.minY
        setFrameOrigin(origin)
        layoutPill()
    }

    /// Shows `text` until `hide()`, or for `seconds`.
    func show(_ text: String, for seconds: TimeInterval? = nil) {
        hideTimer?.invalidate()
        hideTimer = nil
        self.text = text
        label.stringValue = text
        layoutPill()
        pill.isHidden = false
        guard let seconds else { return }
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private func layoutPill() {
        let room = NSSize(width: Self.size.width - 2 * Self.margin.width, height: Self.size.height)
        let fitting = label.sizeThatFits(room)
        let width = min(room.width, ceil(fitting.width)) + 2 * Self.margin.width
        let height = min(Self.size.height, ceil(fitting.height) + 2 * Self.margin.height)
        // Over the middle of the bar, or as close as the panel's ends allow.
        let x = max(0, min(barMidX - width / 2, Self.size.width - width))
        // Next to the bar, whichever side of it this is.
        pill.frame = NSRect(x: x.rounded(), y: isBelowBar ? Self.size.height - height : 0, width: width, height: height)
        label.frame = pill.bounds.insetBy(dx: Self.margin.width, dy: Self.margin.height)
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        if let restingText { return show(restingText) }
        text = nil
        pill.isHidden = true
    }

    /// Centred above the bar, or below it when the bar is at the top of the
    /// screen, and never past the screen's sides.
    static func origin(for bar: NSRect, in visible: NSRect?) -> NSPoint {
        let gap: CGFloat = 4
        var origin = NSPoint(x: (bar.midX - size.width / 2).rounded(), y: bar.maxY + gap)
        guard let visible else { return origin }
        if origin.y + size.height > visible.maxY { origin.y = bar.minY - gap - size.height }
        origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
        return origin
    }
}
