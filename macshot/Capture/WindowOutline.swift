import CoreGraphics

/// Which pixels of a window's capture the window covers completely: its frame
/// without the clear and the half covered ones at its rounded corners.
///
/// It is read from the four corners alone, so nothing the window shows changes
/// it, a see-through window has one as well, and a 5K window takes no longer
/// than a small one. Rects are whole pixels in the coordinates of a bitmap
/// context as large as the capture.
nonisolated struct WindowOutline {
    /// Row by row at the corners, the rest in one piece.
    let inside: [CGRect]
    /// All the other pixels: the shadow, and what the corners leave open.
    let outside: [CGRect]

    /// Wider than the corners of any Mac window: 64 points at 2x.
    private static let largestCorner = 128

    /// `shadowInsets` in pixels. Nil when a corner is neither round nor square,
    /// as in a popover with its arrow, or can't be told from what the window shows.
    init?(of capture: CGImage, shadowInsets: WindowShadowInsets) {
        let frame = Self.frame(in: capture, shadowInsets: shadowInsets)
        let size = min(Self.largestCorner, Int(min(frame.width, frame.height) / 2))
        guard size > 0, CGRect(x: 0, y: 0, width: capture.width, height: capture.height).contains(frame)
        else { return nil }

        func gaps(atTop: Bool, atLeft: Bool) -> [Int]? {
            // An image counts its rows from the top.
            let square = CGRect(
                x: atLeft ? frame.minX : frame.maxX - CGFloat(size),
                y: CGFloat(capture.height) - (atTop ? frame.maxY : frame.minY + CGFloat(size)),
                width: CGFloat(size), height: CGFloat(size))
            return Self.gaps(in: capture.cropping(to: square), atTop: atTop, atLeft: atLeft,
                             hasShadow: !shadowInsets.isZero)
        }
        guard let topLeft = gaps(atTop: true, atLeft: true), let topRight = gaps(atTop: true, atLeft: false),
              let bottomLeft = gaps(atTop: false, atLeft: true), let bottomRight = gaps(atTop: false, atLeft: false)
        else { return nil }

        func rows(y: CGFloat, height: CGFloat, left: Int, right: Int) -> CGRect {
            CGRect(x: frame.minX + CGFloat(left), y: y, width: frame.width - CGFloat(left + right), height: height)
        }
        var inside = [rows(y: frame.minY + CGFloat(size), height: frame.height - CGFloat(2 * size),
                           left: max(topLeft[size - 1], bottomLeft[size - 1]),
                           right: max(topRight[size - 1], bottomRight[size - 1]))]
        for row in 0..<size {
            inside.append(rows(y: frame.maxY - CGFloat(row) - 1, height: 1, left: topLeft[row], right: topRight[row]))
            inside.append(rows(y: frame.minY + CGFloat(row), height: 1, left: bottomLeft[row], right: bottomRight[row]))
        }
        self.init(inside: inside.filter { !$0.isEmpty }, frame: frame, of: capture)
    }

    /// The window's whole frame, for a capture without an outline.
    init(frameOf capture: CGImage, shadowInsets: WindowShadowInsets) {
        let frame = Self.frame(in: capture, shadowInsets: shadowInsets)
        self.init(inside: [frame], frame: frame, of: capture)
    }

    /// `inside` has every row of `frame` once.
    private init(inside: [CGRect], frame: CGRect, of capture: CGImage) {
        let width = CGFloat(capture.width), height = CGFloat(capture.height)
        self.inside = inside
        outside = ([CGRect(x: 0, y: 0, width: width, height: frame.minY),
                    CGRect(x: 0, y: frame.maxY, width: width, height: height - frame.maxY)]
            + inside.flatMap {
                [CGRect(x: 0, y: $0.minY, width: $0.minX, height: $0.height),
                 CGRect(x: $0.maxX, y: $0.minY, width: width - $0.maxX, height: $0.height)]
            }).filter { !$0.isEmpty }
    }

    /// The window's frame in whole pixels.
    static func frame(in capture: CGImage, shadowInsets: WindowShadowInsets) -> CGRect {
        let frame = shadowInsets.inset(CGRect(x: 0, y: 0, width: capture.width, height: capture.height))
        let x = frame.minX.rounded(), y = frame.minY.rounded()
        return CGRect(x: x, y: y, width: frame.maxX.rounded() - x, height: frame.maxY.rounded() - y)
    }

    /// How many pixels each row leaves open at a corner, from the window's edge
    /// inwards.
    private static func gaps(in corner: CGImage?, atTop: Bool, atLeft: Bool, hasShadow: Bool) -> [Int]? {
        guard let corner else { return nil }
        return WindowShadowGeometry.withAlpha(of: corner) { alpha, stride -> [Int]? in
            let size = corner.width
            var gaps: [Int] = []
            for row in 0..<size {
                let line = alpha + (atTop ? row : size - 1 - row) * stride
                func pixel(_ x: Int) -> UInt8 { line[atLeft ? x : size - 1 - x] }
                let gap = (0..<size).first { x in
                    // A shadow never gets to 255. Without one, the alpha rises
                    // over the half covered pixels to the window's own.
                    hasShadow ? pixel(x) == 255 : pixel(x) > 0 && (x == size - 1 || pixel(x + 1) <= pixel(x))
                }
                // No row is shorter than the one before it: a see-through part
                // below an opaque title bar has no pixel to find.
                gaps.append(min(gap ?? size, gaps.last ?? size))
            }
            // A round corner opens fast at first, then ever more slowly.
            let steps = zip(gaps, gaps.dropFirst()).map { $0 - $1 }
            guard gaps[0] < size, gaps[size - 1] <= Int(WindowShadowGeometry.windowSizeTolerance),
                  zip(steps, steps.dropFirst()).allSatisfy({ $1 <= $0 + 1 })
            else { return nil }
            return gaps
        }
    }
}
