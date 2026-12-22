import Cocoa

/// PixPin-style color picker magnifier: a floating panel near the cursor that
/// shows the pixels around it zoomed with a grid, the center (picked) pixel
/// boxed, its color value in the active format, the cursor coordinates, and
/// the keyboard hints. It only draws: `CaptureMagnifier` owns activation,
/// sampling and the copy action.
nonisolated enum MagnifierRenderer {

    // Grid geometry: odd cell counts so a center pixel exists.
    static let cellsWide = 15
    static let cellsHigh = 11
    static let cellSize: CGFloat = 14

    static var gridSize: NSSize {
        NSSize(width: CGFloat(cellsWide) * cellSize, height: CGFloat(cellsHigh) * cellSize)
    }

    /// Panel = grid flush on top + info rows below.
    static let infoHeight: CGFloat = 46
    static var panelSize: NSSize {
        NSSize(width: gridSize.width, height: gridSize.height + infoHeight)
    }

    /// Distance the panel keeps from the cursor so it never covers the pick point.
    static let cursorGap: CGFloat = 20
    static let edgeMargin: CGFloat = 6

    // MARK: - Placement

    /// Panel rect near the cursor, flipped to stay inside the view. Bottom-right
    /// is preferred; near the right/bottom edge the panel jumps to the other
    /// side, then clamps into bounds. Integer-aligned so zoomed pixels stay crisp.
    static func panelRect(cursor: NSPoint, viewBounds: NSRect) -> NSRect {
        let size = panelSize
        var x = cursor.x + cursorGap
        var y = cursor.y - cursorGap - size.height

        if x + size.width > viewBounds.maxX - edgeMargin {
            x = cursor.x - cursorGap - size.width
        }
        if y < viewBounds.minY + edgeMargin {
            y = cursor.y + cursorGap
        }
        // Clamp for small views where even the flipped side overflows.
        x = min(max(x, viewBounds.minX + edgeMargin), viewBounds.maxX - edgeMargin - size.width)
        y = min(max(y, viewBounds.minY + edgeMargin), viewBounds.maxY - edgeMargin - size.height)

        return NSRect(x: floor(x), y: floor(y), width: size.width, height: size.height)
    }

    // MARK: - Crop mapping

    /// Crop rect in CGImage pixel space (top-left origin) centered on the pick
    /// pixel. Not clamped — out-of-bounds cells stay empty so the center pixel
    /// is always at the same grid position.
    static func cropRect(centerPixelX cx: Int, y cy: Int) -> CGRect {
        CGRect(
            x: cx - cellsWide / 2,
            y: cy - cellsHigh / 2,
            width: cellsWide,
            height: cellsHigh)
    }

    /// Position of the center (picked) cell inside the grid rect, in the
    /// panel's bottom-left-origin coordinate space. Constant by construction.
    static func centerCellRect(gridRect: NSRect) -> NSRect {
        let col = cellsWide / 2
        let row = cellsHigh / 2
        // Image rows grow downward; in bottom-left coords the first crop row
        // sits at the TOP of the grid, so the center cell is `row` cells down.
        return NSRect(
            x: gridRect.minX + CGFloat(col) * cellSize,
            y: gridRect.maxY - CGFloat(row + 1) * cellSize,
            width: cellSize,
            height: cellSize)
    }

    // MARK: - Drawing

    @MainActor
    static func draw(_ content: MagnifierPanelView.Content, in panel: NSRect, context: NSGraphicsContext) {
        let gridRect = NSRect(
            x: panel.minX, y: panel.maxY - gridSize.height,
            width: gridSize.width, height: gridSize.height)
        let ink = ToolbarLayout.iconColor

        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }

        // Everything inside follows the panel's rounded corners.
        let panelPath = NSBezierPath(roundedRect: panel, xRadius: 8, yRadius: 8)
        panelPath.addClip()
        ToolbarLayout.bgColor.setFill()
        panel.fill()

        context.cgContext.interpolationQuality = .none
        context.cgContext.draw(content.pixels, in: gridRect)

        // Mid gray, so the grid shows on white pages and dark ones.
        NSColor(white: 0.5, alpha: 0.3).setStroke()
        let gridLines = NSBezierPath()
        for i in 1..<cellsWide {
            let x = gridRect.minX + CGFloat(i) * cellSize
            gridLines.move(to: NSPoint(x: x, y: gridRect.minY))
            gridLines.line(to: NSPoint(x: x, y: gridRect.maxY))
        }
        for i in 1..<cellsHigh {
            let y = gridRect.minY + CGFloat(i) * cellSize
            gridLines.move(to: NSPoint(x: gridRect.minX, y: y))
            gridLines.line(to: NSPoint(x: gridRect.maxX, y: y))
        }
        gridLines.lineWidth = 0.5
        gridLines.stroke()

        // The selection's edge runs between pixels. Snapping can put it a few
        // away from the pointer.
        if let selection = content.selection, !selection.isEmpty {
            context.saveGraphicsState()
            gridRect.clip()
            ToolbarLayout.accentColor.setStroke()
            let edge = NSBezierPath(rect: panelRect(of: selection, gridRect: gridRect))
            edge.lineWidth = 2
            edge.stroke()
            context.restoreGraphicsState()
        }

        // The picked pixel: a dark ring and a white one, readable on any color.
        let center = centerCellRect(gridRect: gridRect)
        NSColor.black.withAlphaComponent(0.85).setStroke()
        let outer = NSBezierPath(rect: center.insetBy(dx: -0.5, dy: -0.5))
        outer.lineWidth = 3
        outer.stroke()
        NSColor.white.setStroke()
        let inner = NSBezierPath(rect: center.insetBy(dx: 0.5, dy: 0.5))
        inner.lineWidth = 1.5
        inner.stroke()

        ink.withAlphaComponent(0.25).setStroke()
        let outline = NSBezierPath(roundedRect: panel.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
        outline.lineWidth = 0.5
        outline.stroke()

        let valueFont = UIFonts.monospaced(ofSize: 11, weight: .semibold)
        let valueAttrs: [NSAttributedString.Key: Any] = [.font: valueFont, .foregroundColor: ink]
        let coordinateAttrs: [NSAttributedString.Key: Any] = [
            .font: valueFont, .foregroundColor: ink.withAlphaComponent(0.6),
        ]
        let sidePadding: CGFloat = 8
        let valueY = panel.minY + infoHeight - 18
        (content.colorText as NSString).draw(
            at: NSPoint(x: panel.minX + sidePadding, y: valueY), withAttributes: valueAttrs)
        let coordinateWidth = (content.coordinates as NSString).size(withAttributes: coordinateAttrs).width
        (content.coordinates as NSString).draw(
            at: NSPoint(x: panel.maxX - sidePadding - coordinateWidth, y: valueY), withAttributes: coordinateAttrs)

        let hintAttrs = hintAttributes(color: ink.withAlphaComponent(0.6))
        let hints = content.hints.joined(separator: hintSeparator) as NSString
        let hintWidth = hints.size(withAttributes: hintAttrs).width
        hints.draw(at: NSPoint(x: panel.midX - hintWidth / 2, y: panel.minY + 7), withAttributes: hintAttrs)
    }

    static let hintSeparator = "   "
    static func hintAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: color]
    }

    /// `rect`, in the crop's pixels with y down, where the grid draws it.
    static func panelRect(of rect: CGRect, gridRect: NSRect) -> NSRect {
        NSRect(x: gridRect.minX + rect.minX * cellSize, y: gridRect.maxY - rect.maxY * cellSize,
               width: rect.width * cellSize, height: rect.height * cellSize)
    }
}
