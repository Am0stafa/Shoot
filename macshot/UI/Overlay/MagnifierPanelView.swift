import Cocoa

/// The magnifier's panel. A view of its own above the overlay: the toolbars
/// are subviews of the overlay and would cover anything the overlay draws, and
/// moving this one redraws nothing underneath.
final class MagnifierPanelView: NSView {

    struct Content {
        /// `MagnifierRenderer.cropRect` of the capture; clear outside it.
        let pixels: CGImage
        /// The selection in the same pixels, y down. nil while there is none.
        let selection: CGRect?
        let colorText: String
        let coordinates: String
        let hints: [String]
    }

    var content: Content? {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: NSRect(origin: .zero, size: MagnifierRenderer.panelSize))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Clicks, drags and scrolls reach the canvas and the toolbars underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let content, let context = NSGraphicsContext.current else { return }
        MagnifierRenderer.draw(content, in: bounds, context: context)
    }
}
