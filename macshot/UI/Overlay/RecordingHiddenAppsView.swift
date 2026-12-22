import Cocoa

/// The never-recorded apps in the recording bar: a crossed-out eye with the
/// number of those that run. It is orange while something that should stay
/// out can't be left out.
final class RecordingHiddenAppsView: NSView {
    private let glyph = NSImageView()
    private let count = NSTextField(labelWithString: "")
    private(set) var state = TakeExclusionState()

    override init(frame: NSRect) {
        super.init(frame: frame)
        glyph.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        glyph.imageScaling = .scaleNone
        count.font = UIFonts.monospacedDigit(ofSize: 11, weight: .medium)
        addSubview(glyph)
        addSubview(count)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: 18, height: 16)
        count.sizeToFit()
        count.setFrameOrigin(NSPoint(x: 17, y: ((bounds.height - count.frame.height) / 2).rounded()))
    }

    /// What to say about it, to whoever points at it or listens.
    var explanation: String {
        if let warning = state.warning { return warning.text }
        if state.hiddenApps.isEmpty { return L("None of the apps you never record is open.") }
        return String(format: L("Not recorded: %@"), TakeExclusionState.quoted(state.hiddenApps))
    }

    func show(_ state: TakeExclusionState) {
        self.state = state
        count.stringValue = state.hiddenApps.isEmpty ? "" : String(state.hiddenApps.count)
        needsLayout = true
        applyColors()
    }

    func applyColors() {
        let color: NSColor = state.warning != nil ? .systemOrange
            : ToolbarLayout.iconColor.withAlphaComponent(state.hiddenApps.isEmpty ? 0.35 : 0.7)
        glyph.contentTintColor = color
        count.textColor = color
        setAccessibilityLabel(explanation)
    }
}
