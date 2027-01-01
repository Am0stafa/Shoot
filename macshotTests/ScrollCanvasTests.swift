import CoreGraphics
import XCTest

/// The bitmap a capture grows in. A wrong row here is a wrong row in the
/// finished image, and undo has to put back every pixel a step replaced.
@MainActor
final class ScrollCanvasTests: XCTestCase {

    private let width = 57

    private func noise(_ seed: Int, height: Int, width: Int? = nil) -> CGImage {
        ScrollPage(width: width ?? self.width, viewport: height, length: 100_000).frame(at: seed * 97)
    }

    private func pixels(of canvas: ScrollCanvas) -> Data {
        var data = Data()
        canvas.withImage(rows: 0..<canvas.rows) { image in data = image.dataProvider!.data! as Data }
        return data
    }

    func testRowsAreAddedBelowEachOtherExactly() throws {
        let canvas = ScrollCanvas(width: width, capacity: 500, colorSpace: noise(0, height: 1).colorSpace)
        let strips = [noise(1, height: 200), noise(2, height: 1), noise(3, height: 83)]
        for strip in strips { XCTAssertTrue(canvas.append(strip)) }
        XCTAssertEqual(canvas.rows, 284)
        let image = try XCTUnwrap(canvas.handOver())
        var top = 0
        for strip in strips {
            assertSamePixels(try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: top, width: width, height: strip.height))), strip,
                             rows: 0..<strip.height, "strip at \(top)")
            top += strip.height
        }
    }

    func testAStripThatDoesNotFitChangesNothing() {
        let canvas = ScrollCanvas(width: width, capacity: 100, colorSpace: nil)
        XCTAssertTrue(canvas.append(noise(1, height: 80)))
        let before = pixels(of: canvas)
        XCTAssertFalse(canvas.append(noise(2, height: 21)))
        XCTAssertFalse(canvas.append(noise(2, height: 5, width: width + 1)))
        XCTAssertEqual(pixels(of: canvas), before)
        XCTAssertTrue(canvas.append(noise(2, height: 20)))
    }

    /// Steps draw below, over and into what was there, cut it off and draw it again.
    func testUndoPutsBackEveryPixelOfAnyStep() {
        var random = Seeded(state: 7)
        for round in 0..<12 {
            let canvas = ScrollCanvas(width: width, capacity: 4000, colorSpace: noise(0, height: 1).colorSpace)
            canvas.append(noise(round, height: 120))
            var before: [Data] = []
            for _ in 0..<6 {
                before.append(pixels(of: canvas))
                canvas.beginStep()
                for _ in 0..<random.below(5) {
                    let seed = random.below(900)
                    switch random.below(4) {
                    case 0: canvas.append(noise(seed, height: 1 + random.below(90)))
                    case 1: canvas.truncate(to: max(1, canvas.rows - random.below(60)))
                    case 2:
                        let height = 1 + random.below(min(50, canvas.rows)), w = 1 + random.below(width)
                        canvas.draw(noise(seed, height: height, width: w),
                                    at: CGRect(x: random.below(width - w + 1), y: random.below(canvas.rows - height + 1), width: w, height: height))
                    default:
                        let low = random.below(canvas.rows)
                        canvas.fill(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1), columns: 3..<20,
                                    rows: low..<min(canvas.rows, low + 1 + random.below(40)))
                    }
                }
            }
            for expected in before.reversed() {
                canvas.undoStep()
                XCTAssertEqual(pixels(of: canvas), expected, "round \(round)")
            }
        }
    }

    func testTheFinishedImageOutlivesTheCanvas() throws {
        var image: CGImage?
        do {
            let canvas = ScrollCanvas(width: width, capacity: 1_000_000, colorSpace: nil)
            canvas.append(noise(4, height: 300))
            image = canvas.handOver()
            XCTAssertFalse(canvas.append(noise(5, height: 10)), "its pixels belong to the image now")
        }
        assertSamePixels(try XCTUnwrap(image), noise(4, height: 300), rows: 0..<300)
    }

    private struct Seeded {
        var state: UInt64
        mutating func below(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return limit > 0 ? Int(state >> 33) % limit : 0
        }
    }
}
