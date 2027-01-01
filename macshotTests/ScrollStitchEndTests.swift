import CoreGraphics
import XCTest

/// A capture is the page from its first row to its last: nothing missing at the
/// end, nothing from beyond it, and no two parts glued together that don't belong
/// next to each other.
@MainActor
final class ScrollStitchEndTests: XCTestCase {

    private let viewport = 200

    private func page(length: Int, content: ScrollPage.Content = .text, banner: Int = 0) -> ScrollPage {
        ScrollPage(width: 240, viewport: viewport, length: length, content: content, banner: banner)
    }

    private func stitcher(_ page: ScrollPage, _ offsets: [Int]) -> ScrollStitcher {
        let stitcher = ScrollStitcher(firstFrame: page.frame(at: offsets[0]))
        for offset in offsets.dropFirst() { stitcher.add(page.frame(at: offset)) }
        return stitcher
    }

    /// The last step of a page is often a few pixels, too few to be a strip of its own.
    func testTheLastFewRowsOfAPageAreKept() {
        for rest in [1, 3, 7] {
            let page = page(length: viewport + 110 + rest)
            let image = stitcher(page, [0, 60, 110, 110 + rest]).finish()
            XCTAssertEqual(image.height, page.length, "the last \(rest) rows")
            assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length), "with \(rest) rows left")
        }
    }

    /// Also when it is scrolled back up right after them.
    func testTheLastFewRowsStayWhenThePageTurnsBack() {
        for banner in [0, 40] {
            let page = page(length: 1200, banner: banner)
            for rest in [1, 4, 7] {
                for back in [[-2], [-2, -4, -30, -90], [-60, -20, 10]] {
                    let image = stitcher(page, [0, 50, 100, 150, 150 + rest] + back.map { 150 + $0 }).finish()
                    let end = 150 + max(rest, back.last ?? 0) + viewport
                    XCTAssertEqual(image.height, end, "\(rest) rows, then \(back)")
                    assertSamePixels(image, page.whole(), rows: 0..<min(image.height, end - banner), "\(rest) rows, then \(back)")
                }
            }
        }
    }

    /// The rows above a pinned banner that are kept for the end have to come from
    /// the frame the image ends with, not from wherever the page was last.
    func testScrollingBackUpBeforeStoppingLeavesTheEndAlone() {
        let page = page(length: 1200, banner: 40)
        for back in [[3], [30], [30, 60, 90]] {
            let image = stitcher(page, [0, 50, 100, 150] + back.map { 150 - $0 }).finish()
            XCTAssertEqual(image.height, 150 + viewport)
            assertSamePixels(image, page.whole(), rows: 0..<min(image.height, 150 + viewport - 40), "back up by \(back)")
            assertSamePixels(image.cropping(to: CGRect(x: 0, y: image.height - 40, width: page.width, height: 40))!,
                             page.frame(at: 150).cropping(to: CGRect(x: 0, y: viewport - 40, width: page.width, height: 40))!, rows: 0..<40)
        }
    }

    /// A banner that comes up while the page is scrolled back lies over rows the
    /// image has already. They aren't added again for it.
    func testABannerThatComesUpWhileScrolledBackAddsNothingTwice() {
        let before = page(length: 1200), after = page(length: 1200, banner: 40)
        let stitcher = stitcher(before, [0, 60, 120, 180, 150])
        for offset in [110, 80, 110, 140, 165] { stitcher.add(after.frame(at: offset)) }
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 180 + viewport)
        assertSamePixels(image, before.whole(), rows: 0..<min(image.height, 180 + viewport))
    }

    /// A page scrolled past everything that was on screen before leaves a hole.
    /// Whatever comes after it must not be glued to what comes before.
    func testAGapIsNeverClosedByGluingItsEdgesTogether() {
        let page = page(length: 4000)
        let stitcher = stitcher(page, [0, 60] + (0..<10).map { 1260 + $0 * 50 })
        XCTAssertTrue(stitcher.isLost)
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 60 + viewport)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    /// Past the reach of a match nothing is certain. Next to the right place
    /// letters are still found in part, so its very edge would look like it.
    func testAPageThatWentJustTooFarIsNotPlacedAtTheEdge() {
        let page = page(length: 1400)
        for far in [162, 164, 166, 170] {
            let stitcher = ScrollStitcher(firstFrame: page.frame(at: 80))
            XCTAssertEqual(stitcher.add(page.frame(at: 80 + far)), .noMatch, "\(far) pixels further")
            XCTAssertEqual(stitcher.length, viewport)
        }
    }

    /// After coming back to where it lost the page the capture goes on, and the
    /// hole is filled.
    func testScrollingBackAfterAGapJoinsOnWithoutASeam() {
        let page = page(length: 4000)
        let stitcher = stitcher(page, [0, 60] + (0..<9).map { 1260 + $0 * 50 } + [140, 215, 300])
        XCTAssertFalse(stitcher.isLost)
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 300 + viewport)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    /// Pulled past its end a page shows its background there, and springs back.
    /// None of that is part of the page.
    func testWhatShowsBeyondTheEndOfAPageIsTakenBack() {
        let page = page(length: viewport + 100)
        // Down to 60 rows past the end, then back to rest without being scrolled up.
        let stitcher = stitcher(page, [0, 60, 100, 160, 138, 112, 103, 100])
        XCTAssertEqual(stitcher.offset, 100)
        XCTAssertTrue(stitcher.dropOverscroll())
        XCTAssertEqual(stitcher.offset, 100)
        let image = stitcher.finish()
        XCTAssertEqual(image.height, page.length)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    /// A page that loads more after it sprang back goes on from its last row.
    func testACaptureGoesOnAfterTheOverscrollWasTakenBack() {
        let short = page(length: viewport + 100), long = page(length: 900)
        let stitcher = stitcher(short, [0, 60, 100, 150, 100])
        XCTAssertTrue(stitcher.dropOverscroll())
        for offset in [160, 220] { stitcher.add(long.frame(at: offset)) }
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 220 + viewport)
        assertSamePixels(image, long.whole(), rows: 0..<min(image.height, long.length))
    }

    /// Rows are only beyond the end when the page went back by itself a little,
    /// and never those of the first frame.
    func testNothingElseIsTakenForOverscroll() {
        let page = page(length: 1200)
        let farBack = stitcher(page, [0, 60, 120, 180, 150, 120, 90, 60])
        XCTAssertFalse(farBack.dropOverscroll(), "scrolled back by more than a page can be pulled")
        XCTAssertEqual(farBack.finish().height, 180 + viewport)
        let still = stitcher(page, [0, 60, 120, 120])
        XCTAssertFalse(still.dropOverscroll())
        let above = stitcher(page, [100, 130, 100, 60])
        XCTAssertFalse(above.dropOverscroll(), "above the first frame")
        XCTAssertEqual(above.finish().height, 30 + viewport)
    }

    /// In a table or a log only a few digits tell the rows apart. Placed a row
    /// off, whole rows are missing or there twice.
    func testATableIsCapturedWithEveryRowOnce() {
        // Unequal steps, none known before, and a short one at the end.
        let page = page(length: viewport + 262, content: .rows)
        let image = stitcher(page, [0, 44, 95, 161, 227, 262]).finish()
        XCTAssertEqual(image.height, page.length)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    /// Sidebars that stop while the page goes on, as on documentation pages, don't hold it back.
    func testAPageBetweenSidebarsThatStopIsCapturedWhole() {
        let page = ScrollPage(width: 700, viewport: 500, length: 1500, leftSide: 154, rightSide: 189, sideRate: 1, sideEnd: 225)
        let image = stitcher(page, Array(stride(from: 0, through: page.end, by: 200))).finish()
        XCTAssertEqual(image.height, page.length)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length), columns: page.contentColumns)
    }

    /// Neither do sidebars that follow the page more slowly all the way.
    func testAPageBetweenSlowSidebarsIsCapturedWhole() {
        for (name, content, step) in [("posts", ScrollPage.Content.feed, 150), ("a table", .rows, 100)] {
            let page = ScrollPage(width: 700, viewport: 500, length: 1100, content: content, leftSide: 154, rightSide: 189, sideRate: 0.4)
            let image = stitcher(page, Array(stride(from: 0, through: page.end, by: step))).finish()
            XCTAssertEqual(image.height, page.length, name)
            assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length), columns: page.contentColumns, name)
        }
    }

    /// Most of a narrow list fits where its sidebar went as well as where the page went. A
    /// frame of it can be refused, but it isn't joined where the sidebar went: rows would be
    /// missing without a word.
    func testAListIsNotJoinedWhereItsSidebarWent() {
        let page = ScrollPage(width: 360, viewport: 300, length: 1200, content: .rows, leftSide: 79, sideRate: 0.4)
        let image = stitcher(page, Array(stride(from: 0, through: page.end, by: 36))).finish()
        XCTAssertLessThanOrEqual(image.height, page.length)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length), columns: page.contentColumns)
    }
}
