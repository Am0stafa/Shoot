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

    /// The first screen cuts it off, so the rest comes from later frames, and what was
    /// there of it with them. A tall one leaves little to go by and was lost altogether.
    func testAVideoTheFirstScreenCutsOffIsShownWhole() {
        for (top, height, step) in [(299, 288, 25), (299, 288, 200), (400, 288, 60), (360, 400, 25)] {
            let page = ScrollPage(width: 600, viewport: 500, length: 1500, video: CGRect(x: 96, y: top, width: 400, height: height))
            let what = "\(height) rows at \(top), steps of \(step)"
            guard let capture = capture(page, step: step, what) else { continue }
            assertSamePixels(capture.image, page.whole(), rows: 0..<top, what)
            assertSamePixels(capture.image, page.whole(), rows: (top + height)..<page.length, what)
            let shown = capture.moments.filter { isSame(capture.image, page.whole(moment: $0), in: page.video!) }
            XCTAssertEqual(shown.count, 1, "\(what): shown as it was at \(shown)")
        }
    }

    /// A side that scrolls at a rate of its own isn't the page, and its rows are left plain. A
    /// video that reaches the side doesn't follow the page either.
    func testAVideoAtTheSideOfThePageIsNotASidebar() {
        for (x, width) in [(4, 400), (180, 416)] {
            let page = ScrollPage(width: 600, viewport: 500, length: 1700, video: CGRect(x: x, y: 640, width: width, height: 304))
            let what = "video from \(x) to \(x + width)"
            guard let capture = capture(page, step: 150, what) else { continue }
            assertSamePixels(capture.image, page.whole(), rows: 0..<640, what)
            assertSamePixels(capture.image, page.whole(), rows: 944..<page.length, what)
            let shown = capture.moments.filter { isSame(capture.image, page.whole(moment: $0), in: page.video!) }
            XCTAssertEqual(shown.count, 1, "\(what): shown as it was at \(shown)")
        }
    }

    /// Most pages load a picture only when it is about to be seen, and show an empty box until then.
    func testAPictureThatLoadsLateReplacesItsEmptyBox() {
        for step in [40, 100] {
            let picture = CGRect(x: 40, y: 480, width: 280, height: 160)
            let page = ScrollPage(width: 360, viewport: 300, length: 1200, video: picture)
            let stitcher = ScrollStitcher(firstFrame: page.frame(at: 0))
            var offset = 0, isLoaded = false
            while offset < page.end {
                offset = min(page.end, offset + step)
                stitcher.add(page.frame(at: offset, moment: isLoaded ? 1 : 0))
                isLoaded = isLoaded || offset + page.viewport > Int(picture.minY)
            }
            let image = stitcher.finish(), what = "steps of \(step)"
            XCTAssertEqual(image.height, page.length, what)
            assertSamePixels(image, page.whole(moment: 1), rows: 0..<page.length, what)
        }
    }

    /// Nothing in it tells that it stays: it shows only where it covered something before, and
    /// over a blank part of the page hardly there.
    func testAPlainBarAppearsOnceAtTheEnd() {
        for content in [ScrollPage.Content.text, .sparse] {
            for step in [24, 40, 100] {  // less than its height, and more
                let page = ScrollPage(width: 360, viewport: 300, length: 1200, content: content, plain: 80)
                let what = "\(content), steps of \(step)"
                guard let capture = capture(page, step: step, what) else { continue }
                assertSamePixels(capture.image, page.whole(), rows: 0..<(page.length - 80), what)
            }
        }
    }

    /// Rows that are taken again can have the pointer over them.
    func testThePointerIsNotLeftInRowsThatAreTakenAgain() {
        let page = ScrollPage(width: 360, viewport: 300, length: 1200, glass: 48), pointer = CGRect(x: 150, y: 222, width: 14, height: 20)
        func frame(_ offset: Int) -> CGImage {
            let screen = page.frame(at: offset), size = CGRect(x: 0, y: 0, width: page.width, height: page.viewport)
            return ScrollPage.draw(width: page.width, height: page.viewport) { context in
                context.saveGState()
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(screen, in: size)
                context.restoreGState()
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(pointer)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(pointer.insetBy(dx: 4, dy: 5))
            }
        }
        let stitcher = ScrollStitcher(firstFrame: frame(0)), offsets = Array(stride(from: 40, through: page.end, by: 40)) + [page.end]
        for offset in offsets { stitcher.add(frame(offset), pointer: pointer.insetBy(dx: -4, dy: -4)) }
        let image = stitcher.finish()
        XCTAssertEqual(image.height, page.length)
        // No later frame shows what is under it at the end.
        assertSamePixels(image, page.whole(), rows: 0..<(page.length - 160))
    }

    /// A strip that begins in the first frame leaves the sidebar there as it was. Under a
    /// bar that is known only later the sidebar is as plain as it is further down.
    func testTheFirstFrameKeepsItsSidebar() {
        for step in [40, 90] {
            let page = ScrollPage(width: 420, viewport: 300, length: 1200, leftSide: 90, video: CGRect(x: 230, y: 220, width: 128, height: 112))
            let what = "steps of \(step)"
            guard let capture = capture(page, step: step, what) else { continue }
            assertSamePixels(capture.image, page.frame(at: 0), rows: 0..<page.viewport, columns: 0..<90, what)
            assertSamePixels(capture.image, page.whole(), rows: 0..<220, columns: page.contentColumns, what)
            assertSamePixels(capture.image, page.whole(), rows: 332..<page.length, columns: page.contentColumns, what)
        }
    }

    func testTheBarIsNotLeftOnTheSidebar() {
        for step in [40, 90] {
            let page = ScrollPage(width: 420, viewport: 300, length: 1200, glass: 48, leftSide: 90), what = "steps of \(step)"
            guard let capture = capture(page, step: step, what) else { continue }
            assertSamePixels(capture.image, page.frame(at: 0), rows: 0..<230, columns: 0..<90, what)
            assertSamePixels(capture.image, ScrollPage.draw(width: 420, height: page.length) { _ in }, rows: 252..<(page.length - 70), columns: 0..<90, what)
            assertSamePixels(capture.image, page.whole(), rows: 0..<(page.length - 48), columns: page.contentColumns, what)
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
