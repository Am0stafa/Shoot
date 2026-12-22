import Cocoa

/// The take's microphone in the recording bar: a glyph, and a thin meter that
/// follows the sound. While nothing is heard the glyph is crossed out in
/// orange.
final class RecordingMicrophoneView: NSView {
    static var silenceWarning: String { L("No sound from the microphone") }

    private let glyph = NSImageView()
    private var level = 0.0
    private(set) var isSilent = false
    /// A paused take hears the microphone but doesn't record it: the meter
    /// goes on, without the green.
    var isPaused = false { didSet { if isPaused != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        glyph.imageScaling = .scaleNone
        addSubview(glyph)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: 15, height: 16)
    }

    /// What to say about the microphone, to whoever points at it or listens.
    var explanation: String {
        isSilent ? Self.silenceWarning : L("Microphone level")
    }

    func show(_ state: MicrophoneState) {
        if state.isSilent != isSilent {
            isSilent = state.isSilent
            applyColors()
        }
        // Up at once and down slowly, or it would flicker with every word.
        let level = max(state.level, self.level - 0.12)
        guard abs(level - self.level) > 0.005 else { return }
        self.level = level
        needsDisplay = true
    }

    /// Back to where a take begins.
    func reset() {
        level = 0
        isSilent = false
        applyColors()
    }

    func applyColors() {
        glyph.image = NSImage(systemSymbolName: isSilent ? "mic.slash.fill" : "mic.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        glyph.contentTintColor = isSilent ? .systemOrange : ToolbarLayout.iconColor.withAlphaComponent(0.7)
        setAccessibilityLabel(explanation)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 17, y: (bounds.height - 14) / 2, width: 3, height: 14)
        ToolbarLayout.iconColor.withAlphaComponent(0.18).setFill()
        let shape = NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5)
        shape.fill()
        guard level > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip()
        (isPaused ? ToolbarLayout.iconColor.withAlphaComponent(0.45) : .systemGreen).setFill()
        NSRect(x: track.minX, y: track.minY, width: track.width, height: track.height * level).fill()
    }
}
