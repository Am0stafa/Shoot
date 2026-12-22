import Cocoa

/// Brief floating confirmation of a copied color, next to the pointer: the
/// overlay may be gone by then, so it lives in its own panel. Follows the
/// upload toast's pill style and closes by itself in about a second.
@MainActor
final class ColorCopyToastController {

    private static var current: ColorCopyToastController?

    private var panel: NSPanel?
    private var closing: DispatchWorkItem?

    static func show(color: NSColor, text: String) {
        dismiss()
        let toast = ColorCopyToastController()
        current = toast
        toast.present(color: color, text: text)
    }

    /// Takes it off the screen at once. Call it before anything captures or
    /// records the screen: copying a color and capturing again right away is
    /// normal, and no toast may be in a capture.
    static func dismiss() {
        current?.close()
    }

    static var isShowing: Bool { current?.panel?.isVisible ?? false }

    private func present(color: NSColor, text: String) {
        let message = String(format: L("Copied %@"), text)
        let font = UIFonts.monospaced(ofSize: 12, weight: .medium)
        let textSize = (message as NSString).size(withAttributes: [.font: font])

        let swatchSize: CGFloat = 15
        let hPad: CGFloat = 10
        let gap: CGFloat = 7
        let width = hPad + swatchSize + gap + ceil(textSize.width) + hPad + 2
        let height: CGFloat = 30

        // Near the cursor, nudged down-right so it never covers the pick point;
        // flipped and clamped like the magnifier panel itself.
        let mouse = NSEvent.mouseLocation
        var x = mouse.x + 14
        var y = mouse.y - height - 12
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            if x + width > visible.maxX - 6 { x = mouse.x - width - 14 }
            if y < visible.minY + 6 { y = mouse.y + 12 }
            x = min(max(x, visible.minX + 6), visible.maxX - 6 - width)
            y = min(max(y, visible.minY + 6), visible.maxY - 6 - height)
        }

        let panel = Self.makePanel(frame: NSRect(x: x, y: y, width: width, height: height))
        panel.contentView = ColorCopyToastView(
            frame: NSRect(origin: .zero, size: NSSize(width: width, height: height)),
            color: color, message: message, font: font)
        panel.orderFrontRegardless()
        self.panel = panel

        schedule(after: 1.2) { [weak self] in self?.fadeOut() }
    }

    static func makePanel(frame: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the capture overlays (they sit at level 257): the selected-state
        // copy confirms while they are still on screen.
        panel.level = NSWindow.Level(258)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        // Never .stationary: ordering such a window out doesn't hide it.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func schedule(after seconds: TimeInterval, _ step: @escaping () -> Void) {
        let work = DispatchWorkItem(block: step)
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func fadeOut() {
        guard let panel else { return }
        let duration = 0.3
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }
        // On a timer, not when the animation ends: it stalls while the display
        // sleeps.
        schedule(after: duration + 0.05) { [weak self] in self?.close() }
    }

    private func close() {
        closing?.cancel()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        if Self.current === self { Self.current = nil }
    }
}

/// Pill with the picked color as a swatch next to the copied value.
private final class ColorCopyToastView: NSView {

    private let swatchColor: NSColor
    private let message: String
    private let font: NSFont

    init(frame: NSRect, color: NSColor, message: String, font: NSFont) {
        swatchColor = color
        self.message = message
        self.font = font
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        (dark ? NSColor(white: 0.16, alpha: 0.95) : NSColor(white: 0.98, alpha: 0.97)).setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.3).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        border.lineWidth = 0.5
        border.stroke()

        // Swatch with a hairline ring so white and black stay readable on any backdrop
        let swatchSize: CGFloat = 15
        let swatchRect = NSRect(x: 10, y: (bounds.height - swatchSize) / 2, width: swatchSize, height: swatchSize)
        let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 3.5, yRadius: 3.5)
        swatchColor.setFill()
        swatchPath.fill()
        NSColor.separatorColor.withAlphaComponent(0.5).setStroke()
        swatchPath.lineWidth = 0.5
        swatchPath.stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: dark ? NSColor.white : NSColor.black,
        ]
        let textX = swatchRect.maxX + 7
        let textSize = (message as NSString).size(withAttributes: attrs)
        (message as NSString).draw(
            at: NSPoint(x: textX, y: (bounds.height - textSize.height) / 2),
            withAttributes: attrs)
    }
}
