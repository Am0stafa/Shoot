import Cocoa

/// Opens the ratio and size presets while nothing is selected yet, and names the active one:
/// a drag that keeps to a ratio looks broken when nothing says why.
final class PreSelectionPresetButton: NSButton {
    private var hovered = false
    private var label: String?
    private var trackingArea: NSTrackingArea?

    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    init() {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        imageHugsTitle = true
        focusRingType = .none
        setButtonType(.momentaryChange)
        let symbol = NSImage(systemSymbolName: "aspectratio", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: nil)
        symbol?.isTemplate = true
        image = symbol
        showLabel()
        NotificationCenter.default.addObserver(
            self, selector: #selector(hudColorsChanged),
            name: .toolbarColorsDidChange, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The button's size with `label` beside its icon.
    static func size(for label: String?) -> NSSize {
        let text = label.map { ceil(($0 as NSString).size(withAttributes: [.font: labelFont]).width) + 14 } ?? 0
        return NSSize(width: 34 + text, height: 28)
    }

    /// `label` names the active preset, nil means freeform.
    func update(label: String?) {
        guard label != self.label else { return }
        self.label = label
        showLabel()
    }

    private func showLabel() {
        let title = L("Aspect ratio & resolution presets")
        toolTip = label.map { "\(title): \($0)" } ?? title
        setAccessibilityLabel(toolTip)
        imagePosition = label == nil ? .imageOnly : .imageLeading
        applyColors()
    }

    private func applyColors() {
        attributedTitle = NSAttributedString(string: label.map { " \($0)" } ?? "", attributes: [
            .font: Self.labelFont, .foregroundColor: ToolbarLayout.hintTextColor,
        ])
        contentTintColor = label != nil ? ToolbarLayout.accentColor : ToolbarLayout.iconColor.withAlphaComponent(0.88)
        needsDisplay = true
    }

    @objc private func hudColorsChanged() { applyColors() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bg: NSColor
        if isHighlighted {
            bg = ToolbarLayout.accentColor.withAlphaComponent(0.28)
        } else if hovered {
            bg = ToolbarLayout.iconColor.withAlphaComponent(0.14)
        } else if ToolbarLayout.usesLightPalette {
            bg = NSColor.black.withAlphaComponent(0.05)
        } else {
            bg = NSColor.white.withAlphaComponent(0.07)
        }
        bg.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()

        let stroke = label != nil
            ? ToolbarLayout.accentColor.withAlphaComponent(0.85)
            : ToolbarLayout.iconColor.withAlphaComponent(0.18)
        stroke.setStroke()
        let border = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        border.lineWidth = label != nil ? 1.3 : 1.0
        border.stroke()

        super.draw(dirtyRect)
    }
}

extension ToolbarLayout {
    /// Text on the capture hints. Their pills stay black unless the light palette is on,
    /// whatever colors the toolbars were given.
    static var hintTextColor: NSColor { usesLightPalette ? iconColor : .white }

    /// A symbol in the same color.
    static func hintSymbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [hintTextColor])))
    }
}
