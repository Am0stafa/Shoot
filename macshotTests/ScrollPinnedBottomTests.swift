import CoreGraphics
import XCTest

/// A bar at the bottom of the window is held back until the end. A playing video
/// changes just like a glass bar does, but it is part of the page.
@MainActor
final class ScrollPinnedBottomTests: XCTestCase {

    /// Scrolls the page to its end. The video looks different in every frame.
    private func capture(_ page: ScrollPage, step: Int, _ what: String, line: UInt = #line) -> (image: CGImage, moments: Range<Int>)? {
        let stitcher = ScrollStitcher(firstFrame: page.frame(at: 0))
        var offset = 0, moment = 0, missed: [Int] = []
        while offset < page.end {
            offset = min(page.end, offset + step)
            moment += 1
            if stitcher.add(page.frame(at: offset, moment: moment)) == .noMatch { missed.append(offset) }
        }
        let image = stitcher.finish()
        XCTAssertEqual(missed, [], what, line: line)
        XCTAssertEqual(image.height, page.length, what, line: line)
        return image.height == page.length ? (image, 0..<(moment + 1)) : nil
    }

    private func isSame(_ a: CGImage, _ b: CGImage, in rect: CGRect) -> Bool {
        guard let a = ScrollFrameAnalyzer.frame(for: a), let b = ScrollFrameAnalyzer.frame(for: b) else { return false }
        return (Int(rect.minY)..<Int(rect.maxY)).allSatisfy { y in
            (Int(rect.minX)..<Int(rect.maxX)).allSatisfy { a.luma(x: $0, y: y) == b.luma(x: $0, y: y) }
        }
    }

    /// It fills most of the window. Held back like a bar, the few lines beside it
    /// were no longer looked at, and the page was lost.
    func testALargeVideoOnItsWayInIsNotABar() {
        for top in [240, 130] {  // coming in, and in the first screen already
            for step in [24, 40] {
                let page = ScrollPage(width: 240, viewport: 200, length: 800, video: CGRect(x: 16, y: top, width: 208, height: 144))
                let what = "video at \(top), steps of \(step)"
                guard let capture = capture(page, step: step, what) else { continue }
                assertSamePixels(capture.image, page.whole(), rows: 0..<top, what)
                assertSamePixels(capture.image, page.whole(), rows: (top + 144)..<page.length, what)
            }
        }
    }

    /// Once there is room for all of it, it is shown as it was at one moment, not put
    /// together from strips.
    func testAVideoThatComesInIsShownWhole() {
        for step in [36, 60] {
            let page = ScrollPage(width: 600, viewport: 500, length: 1500, video: CGRect(x: 80, y: 520, width: 400, height: 224))
            let what = "steps of \(step)"
            guard let capture = capture(page, step: step, what) else { continue }
            assertSamePixels(capture.image, page.whole(), rows: 0..<520, what)
            assertSamePixels(capture.image, page.whole(), rows: 744..<page.length, what)
            let shown = capture.moments.filter { isSame(capture.image, page.whole(moment: $0), in: page.video!) }
            XCTAssertEqual(shown.count, 1, "\(what): shown as it was at \(shown)")
        }
    }

    /// The bar stays where it is while everything behind it moves, the video as well.
    func testAGlassBarOverAVideoIsHeldBack() {
        for step in [24, 40] {
            let page = ScrollPage(width: 240, viewport: 200, length: 800, glass: 36, video: CGRect(x: 60, y: 260, width: 120, height: 80))
            let what = "steps of \(step)"
            guard let capture = capture(page, step: step, what) else { continue }
            assertSamePixels(capture.image, page.whole(), rows: 0..<260, what)
            assertSamePixels(capture.image, page.whole(), rows: 340..<(page.length - 36), what)
        }
    }
}
