import Cocoa
import XCTest

/// What the covers made from a censor's surroundings look like. That they tell
/// nothing about what is under them is in CensorSecrecyTests.
@MainActor
final class CensorFillTests: XCTestCase {

    private let size = CGSize(width: 80, height: 60)
    private var bounds: CGRect { CGRect(origin: .zero, size: size) }

    /// An image at `scale` with `rect` painted over in a color nothing else has.
    private func image(scale: Int, painting rect: CGRect, over background: (CGContext) -> Void) throws -> CGImage {
        let s = CGFloat(scale)
        return try XCTUnwrap(ImageProbe.makeImage(width: Int(size.width) * scale, height: Int(size.height) * scale) { context in
            context.scaleBy(x: s, y: s)
            background(context)
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
            context.setShouldAntialias(false)
            context.fill(rect)
        }.backingCGImage)
    }

    private func grey(_ level: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(level) / 255, green: CGFloat(level) / 255, blue: CGFloat(level) / 255, alpha: 1)
    }

    /// The point of Erase: on a plain background nothing is left to see. A
    /// censor at the image's edge used to take in the black beyond it.
    func testEraseIsInvisibleOnAPlainBackground() throws {
        let rects = [CGRect(x: 20, y: 15, width: 30, height: 20), CGRect(x: 20.25, y: 15.5, width: 30.6, height: 2.25),
                     CGRect(x: 60, y: 45, width: 20, height: 15), CGRect(x: -4, y: 20, width: 90, height: 12)]
        for scale in [1, 2] {
            for rect in rects {
                let source = try image(scale: scale, painting: rect.intersection(bounds)) {
                    $0.setFillColor(self.grey(238))
                    $0.fill(self.bounds)
                }
                let cover = try PixelGrid(try XCTUnwrap(CensorFill.erase(rect, of: source, in: bounds)))
                for y in 0..<cover.height {
                    for x in 0..<cover.width where cover.rgba(x, y) != [238, 238, 238, 255] {
                        return XCTFail("\(rect) at \(scale)x: \(cover.rgba(x, y)) at (\(x), \(y))")
                    }
                }
            }
        }
    }

    func testEraseContinuesAGradient() throws {
        let rect = CGRect(x: 20, y: 15, width: 40, height: 30)
        let source = try image(scale: 1, painting: rect) { context in
            for x in 0..<80 {
                context.setFillColor(self.grey(40 + 2 * x))
                context.fill(CGRect(x: x, y: 0, width: 1, height: 60))
            }
        }
        let cover = try PixelGrid(try XCTUnwrap(CensorFill.erase(rect, of: source, in: bounds)))
        XCTAssertEqual([cover.width, cover.height], [40, 30])
        for x in 0..<40 {
            XCTAssertEqual(Int(cover.rgba(x, 15)[0]), 40 + 2 * (20 + x), accuracy: 3, "column \(x)")
        }
    }

    /// Where the image has nothing but transparency, as around a captured
    /// window, there is no color to take over.
    func testTransparentSurroundingsAreNoColor() throws {
        let rect = CGRect(x: 40, y: 15, width: 20, height: 20)
        let source = try image(scale: 2, painting: rect) {
            $0.setFillColor(self.grey(200))
            $0.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let cover = try PixelGrid(try XCTUnwrap(CensorFill.erase(rect, of: source, in: bounds)))
        XCTAssertEqual(cover.rgba(20, 20), [200, 200, 200, 255])
        XCTAssertEqual(cover.rgba(39, 20), [200, 200, 200, 255], "next to the transparent side")

        let empty = try XCTUnwrap(ImageProbe.transparentImage(width: 80, height: 60).backingCGImage)
        let unknown = try PixelGrid(try XCTUnwrap(CensorFill.erase(rect, of: empty, in: bounds)))
        XCTAssertEqual(unknown.rgba(5, 5)[3], 255, "no surroundings at all still give a cover")
    }

    func testTheCoverHasOnePixelForEveryPixelTheCensorTouches() throws {
        let source = try XCTUnwrap(ImageProbe.solidImage(width: 160, height: 120).backingCGImage)
        for (rect, width, height) in [
            (CGRect(x: 10, y: 10, width: 20, height: 5), 40, 10), (CGRect(x: 10.2, y: 10.2, width: 20, height: 5), 41, 11),
            // 0.1 + 0.2 is a little more than 0.3.
            (CGRect(x: 10, y: 10, width: 20 + (0.1 + 0.2 - 0.3), height: 5), 40, 10),
            (CGRect(x: 10.1, y: 10, width: 0.2, height: 5), 1, 10),
        ] {
            let cover = try XCTUnwrap(CensorFill.erase(rect, of: source, in: bounds))
            XCTAssertEqual([cover.width, cover.height], [width, height], "\(rect)")
        }
    }
}
