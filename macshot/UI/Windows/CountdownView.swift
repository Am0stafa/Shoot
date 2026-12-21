import Cocoa

/// The countdown's colors. Dark is the look it always had; with the light
/// toolbar palette it turns light, like the overlay's hint pills.
enum CountdownColors {
    static var background: NSColor {
        ToolbarLayout.usesLightPalette
            ? ToolbarLayout.bgColor.withAlphaComponent(0.92)
            : NSColor.black.withAlphaComponent(0.7)
    }
    static var text: NSColor { ToolbarLayout.usesLightPalette ? ToolbarLayout.iconColor : .white }
}

class CountdownView: NSView {
    var remaining: Int = 0

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let circleRect = bounds.insetBy(dx: 10, dy: 10)

        // Background circle
        CountdownColors.background.setFill()
        NSBezierPath(ovalIn: circleRect).fill()

        // Ring
        let ringPath = NSBezierPath(ovalIn: circleRect.insetBy(dx: 3, dy: 3))
        ringPath.lineWidth = 3
        CountdownColors.text.withAlphaComponent(0.6).setStroke()
        ringPath.stroke()

        // Number
        let text = "\(remaining)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFonts.monospacedDigit(ofSize: 52, weight: .bold),
            .foregroundColor: CountdownColors.text,
        ]
        let size = text.size(withAttributes: attrs)
        let point = NSPoint(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2
        )
        text.draw(at: point, withAttributes: attrs)
    }
}
