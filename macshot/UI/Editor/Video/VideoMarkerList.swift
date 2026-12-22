import AppKit

/// A marker in the list of all: its name, and where the finished video shows
/// it. A click goes there.
final class VideoMarkerRow: NSButton {
    private let handler: ClosureTarget
    private let name = VideoEditorStyle.label("", size: 12)
    private let time = VideoEditorStyle.label("", size: 11, color: VideoEditorStyle.textSecondary)
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    /// Its marker is the selected one.
    var isActive = false { didSet { needsDisplay = true } }

    static let height: CGFloat = 26

    init(run: @escaping () -> Void) {
        handler = ClosureTarget(run)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        // Space and the arrow keys stay the editor's.
        refusesFirstResponder = true
        target = handler
        action = #selector(ClosureTarget.run(_:))
        translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: VideoEditorStyle.symbol("flag.fill", size: 9) ?? NSImage())
        icon.contentTintColor = VideoEditorStyle.marker
        icon.translatesAutoresizingMaskIntoConstraints = false
        time.font = VideoEditorStyle.mono(11)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        time.setContentHuggingPriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, name, time] { addSubview(view) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.widthAnchor.constraint(equalToConstant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            time.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            time.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// - Parameter shownAt: Nil when the finished video doesn't show it.
    func show(name title: String, isNamed: Bool, at shownAt: Double?) {
        name.stringValue = title
        name.textColor = isNamed && shownAt != nil ? VideoEditorStyle.textPrimary : VideoEditorStyle.textSecondary
        time.stringValue = shownAt.map(VideoTransportBar.format) ?? "–"
        toolTip = shownAt == nil ? L("Not in the finished video") : nil
        setAccessibilityLabel("\(title), \(shownAt.map(VideoTransportBar.format) ?? L("Not in the finished video"))")
    }

    // The labels lie on the button but aren't what is clicked.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard isActive || hovering else { return }
        (isActive ? VideoEditorStyle.marker.withAlphaComponent(0.28) : NSColor(white: 1, alpha: 0.07)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}
