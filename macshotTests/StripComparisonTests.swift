import AppKit
import XCTest

/// Whether anything of a text still looks out from under what lies on it.
final class StripComparisonTests: XCTestCase {
    private static let size = CGSize(width: 640, height: 400), at = CGPoint(x: 120, y: 200), text = "jane.roe@example.com"
    private static let sizes: [CGFloat] = [12, 15, 18, 26]

    private func plane(_ planes: PlaneFixture, _ draw: (CGContext) -> Void) throws -> LumaPlane {
        try planes.plane { context in
            Sheet.fill(CGRect(origin: .zero, size: Self.size), gray: 1, in: context)
            draw(context)
        }
    }

    func testAnythingThatLooksOutIsSeen() throws {
        let planes = try PlaneFixture(Self.size)
        planes.noise = 3
        for size in Self.sizes {
            // Of small letters and capitals, not of the space above and below them.
            let font = NSFont.systemFont(ofSize: size), place = Sheet.rect(Self.text, at: Self.at, size: size)
            let baseline = Self.at.y + font.ascender, letters = CGRect(x: place.minX, y: baseline - font.xHeight, width: place.width, height: font.xHeight)
            func text(_ context: CGContext) { Sheet.write(Self.text, at: Self.at, size: size, in: context) }
            let strips = StripComparison(place.insetBy(dx: -4, dy: -4), in: try plane(planes, text)), x = Int(place.minX) - 4, y = Int(place.minY) - 4
            XCTAssertTrue(strips.isAnyThere(at: x, y, in: try plane(planes, text)))

            let page = CGRect(origin: .zero, size: Self.size)
            let covers: [(String, CGRect)] = [
                ("the upper half", CGRect(x: 0, y: letters.midY, width: page.width, height: page.height)),
                ("the lower half", CGRect(x: 0, y: 0, width: page.width, height: letters.midY)),
                ("the first two letters", CGRect(x: place.minX + 1.4 * size, y: 0, width: page.width, height: page.height)),
                ("the last two letters", CGRect(x: 0, y: 0, width: place.maxX - 1.7 * size, height: page.height)),
            ]
            for (name, cover) in covers {
                let open = try plane(planes) { context in
                    text(context)
                    Sheet.fill(cover, gray: 0.6, in: context)
                }
                XCTAssertTrue(strips.isAnyThere(at: x, y, in: open), "\(size): \(name)")
            }
            let hidden = try plane(planes) { context in
                text(context)
                Sheet.fill(place, gray: 0.6, in: context)
            }
            XCTAssertFalse(strips.isAnyThere(at: x, y, in: hidden), "\(size)")
        }
    }

    /// A page of other text is there instead, line by line and a little apart.
    func testOtherTextIsNotTakenForIt() throws {
        let planes = try PlaneFixture(Self.size)
        planes.noise = 3
        for size in Self.sizes {
            let place = Sheet.rect(Self.text, at: Self.at, size: size)
            let strips = StripComparison(place.insetBy(dx: -4, dy: -4), in: try plane(planes) { Sheet.write(Self.text, at: Self.at, size: size, in: $0) })
            var hits = 0, tries = 0
            for page in 0..<4 {
                let other = try plane(planes) { context in
                    for line in 0..<14 {
                        Sheet.write("Line \((line + page * 14) * 7_919 % 977) of a page that has many", at: CGPoint(x: Self.at.x, y: 8 + CGFloat(line) * 28), size: size, in: context)
                    }
                }
                for y in stride(from: 0, to: 340, by: 7) {
                    tries += 1
                    if strips.isAnyThere(at: Int(place.minX) - 4, y, in: other) { hits += 1 }
                }
            }
            XCTAssertLessThan(Double(hits) / Double(tries), 0.01, "\(size): \(hits) of \(tries)")
        }
    }
}
