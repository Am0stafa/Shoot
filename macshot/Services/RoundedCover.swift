import Cocoa

extension CGContext {
    /// Clips to `cover`, the whole pixels that `rect` touches, with the corners of `rect` rounded.
    /// The rounded shape covers every pixel it touches completely, like the square one: a pixel
    /// that is covered only in part keeps part of the original. The smooth edge is past them.
    nonisolated func clip(to cover: CGRect, roundingCornersOf rect: CGRect, by radius: CGFloat) {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        guard radius > 0 else { return }
        let pixel = convertToUserSpace(CGSize(width: 1, height: 1))
        // From one corner of a pixel to the opposite one, and as much as an arc is off that
        // Core Graphics draws as a curve.
        let edge = radius + hypot(pixel.width, pixel.height) + radius * 0.001

        let left = rect.minX + radius, right = rect.maxX - radius
        let bottom = rect.minY + radius, top = rect.maxY - radius
        // Counterclockwise from the bottom left. The arc begins on the one side of the cover
        // and ends on the next, whose distances from its center these are.
        let corners: [(center: CGPoint, side: CGFloat, next: CGFloat)] = [
            (CGPoint(x: left, y: bottom), left - cover.minX, bottom - cover.minY),
            (CGPoint(x: right, y: bottom), bottom - cover.minY, cover.maxX - right),
            (CGPoint(x: right, y: top), cover.maxX - right, cover.maxY - top),
            (CGPoint(x: left, y: top), cover.maxY - top, left - cover.minX),
        ]
        let path = CGMutablePath()
        for (index, corner) in corners.enumerated() {
            let angle = CGFloat.pi * (1 + CGFloat(index) / 2)
            if hypot(corner.side, corner.next) <= edge {
                // Too small a radius to cut off anything.
                let end = CGPoint(x: corner.center.x + corner.side * cos(angle) - corner.next * sin(angle),
                                  y: corner.center.y + corner.side * sin(angle) + corner.next * cos(angle))
                if path.isEmpty { path.move(to: end) } else { path.addLine(to: end) }
            } else {
                path.addArc(center: corner.center, radius: edge, startAngle: angle + acos(corner.side / edge),
                            endAngle: angle + asin(corner.next / edge), clockwise: false)
            }
        }
        path.closeSubpath()
        setShouldAntialias(true)
        addPath(path)
        clip()
    }
}

extension Annotation {
    /// Draws a cover: `fill` gets the whole pixels that this touches and fills them, up to the
    /// rounded corners.
    func drawCover(in context: CGContext, _ fill: (CGRect) -> Void) {
        let rect = boundingRect
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let pixels = context.wholePixels(touchedBy: rect)
        context.clip(to: pixels, roundingCornersOf: rect, by: rectCornerRadius)
        context.setShouldAntialias(false)
        fill(pixels)
    }

    /// As far as the slider goes, in points.
    static let maximumCornerRadius: CGFloat = 30

    /// The corner radius that the options of a tool remember for its next annotation.
    static func savedCornerRadius(_ key: String) -> CGFloat {
        min(maximumCornerRadius, max(0, UserDefaults.standard.double(forKey: key)))
    }
}
