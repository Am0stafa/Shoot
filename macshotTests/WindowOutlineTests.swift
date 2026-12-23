import CoreGraphics
import SwiftUI
import Testing

/// Which pixels a window covers completely. Text on a see-through window must
/// not change the answer, or a censor over it would leave its shape behind.
struct WindowOutlineTests {

    private static let shadow = WindowShadowInsets(top: 6, left: 7, bottom: 12, right: 8)
    private static let width = 330, height = 290

    /// A window with letters from 3 pixels past its edges, over a shadow that
    /// gets darker towards it. A see-through window that is captured with its
    /// shadow has opaque edges: here a title bar and a status bar.
    private func capture(outline: CGPath, opacity: CGFloat, shadow insets: WindowShadowInsets) -> CGImage {
        let size = insets.outset(CGRect(x: 0, y: 0, width: Self.width, height: Self.height)).size
        return ImageProbe.makeImage(width: Int(size.width), height: Int(size.height)) { context in
            for reach in 0..<6 where !insets.isZero {
                context.setBlendMode(.copy)
                context.setFillColor(CGColor(gray: 0, alpha: 0.1 + CGFloat(reach) * 0.07))
                context.fill(CGRect(origin: .zero, size: size).insetBy(dx: CGFloat(reach), dy: CGFloat(reach)))
            }
            context.setBlendMode(.normal)
            context.translateBy(x: insets.left, y: insets.bottom)
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.4, alpha: opacity))
            context.addPath(outline)
            context.fillPath()
            context.addPath(outline)
            context.clip()
            if !insets.isZero, opacity < 1 {
                context.setFillColor(CGColor(gray: 0.3, alpha: 1))
                context.fill([CGRect(x: 0, y: 190, width: 330, height: 100), CGRect(x: 0, y: 0, width: 330, height: 100)])
            }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            var random = SeededGenerator(seed: 3)
            for y in stride(from: 3, to: 285, by: 3) {
                for x in stride(from: 3, to: 325, by: 3) where random.next() % 3 == 0 {
                    if outline.contains(CGPoint(x: x < 165 ? x - 3 : x + 5, y: y < 145 ? y - 3 : y + 5)) {
                        context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
            }
        }.backingCGImage!
    }

    /// How much of every pixel `outline` covers, from the bottom left.
    private func coverage(of outline: CGPath) -> [[UInt8]] {
        let image = ImageProbe.makeImage(width: Self.width, height: Self.height) { context in
            context.addPath(outline)
            context.fillPath()
        }.backingCGImage!
        return WindowShadowGeometry.withAlpha(of: image) { alpha, stride in
            (0..<Self.height).map { y in (0..<Self.width).map { alpha[(Self.height - 1 - y) * stride + $0] } }
        }!
    }

    @Test(arguments: [0, 5, 10, 20, 26, 40, 64], [true, false])
    func itIsWhatTheWindowCovers(radius: CGFloat, isContinuous: Bool) throws {
        let window = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let outline = isContinuous
            ? RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: window).cgPath
            : CGPath(roundedRect: window, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let coverage = coverage(of: outline)
        for insets in [WindowShadowInsets.zero, Self.shadow] {
            for opacity in [1, 0.6] {
                let image = capture(outline: outline, opacity: opacity, shadow: insets)
                let found = try #require(WindowOutline(of: image, shadowInsets: insets), "\(opacity), \(insets)")
                var times = [[Int]](repeating: [Int](repeating: 0, count: Self.width), count: Self.height)
                for rect in found.inside.map({ $0.offsetBy(dx: -insets.left, dy: -insets.bottom) }) {
                    for y in Int(rect.minY)..<Int(rect.maxY) {
                        for x in Int(rect.minX)..<Int(rect.maxX) { times[y][x] += 1 }
                    }
                }
                var leastCovered: UInt8 = 255, missing = 0, twice = 0
                for y in 0..<Self.height {
                    for x in 0..<Self.width {
                        twice += times[y][x] > 1 ? 1 : 0
                        if times[y][x] > 0 { leastCovered = min(leastCovered, coverage[y][x]) }
                        // The last pixel before the edge may count as either.
                        let outwards = coverage[y][max(0, min(Self.width - 1, x < 165 ? x - 1 : x + 1))]
                        missing += times[y][x] == 0 && coverage[y][x] == 255 && outwards == 255 ? 1 : 0
                    }
                }
                let what = "opacity \(opacity), shadow \(!insets.isZero)"
                // Almost everything: 8 bits can't tell the last few percent on a see-through window.
                #expect(leastCovered >= 240, "\(what)")
                #expect(missing == 0, "\(what)")
                #expect(twice == 0, "\(what)")
                let area = (found.inside + found.outside).reduce(0) { $0 + $1.width * $1.height }
                #expect(area == CGFloat(image.width * image.height), "inside and outside are everything")
            }
        }
    }

    /// Nothing to go by: a censor then covers the whole frame.
    @Test func otherShapesHaveNone() {
        func outline(_ draw: @escaping (CGContext) -> Void) -> WindowOutline? {
            WindowOutline(of: ImageProbe.makeImage(width: 80, height: 60, draw: draw).backingCGImage!, shadowInsets: .zero)
        }
        #expect(outline { _ in } == nil, "clear")
        #expect(outline { $0.fill(CGRect(x: 20, y: 25, width: 40, height: 10)) } == nil, "text in a window that is clear otherwise")
        #expect(outline { $0.fillEllipse(in: CGRect(x: 0, y: 0, width: 80, height: 60)) } == nil, "a removed background")
        #expect(outline {
            $0.fill([CGRect(x: 0, y: 0, width: 80, height: 50), CGRect(x: 30, y: 50, width: 20, height: 10)])
        } == nil, "a popover with its arrow")
    }
}
