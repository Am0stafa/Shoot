import CoreGraphics
import XCTest

/// "Undo last part" leaves the capture as if that part had never been scrolled to.
@MainActor
final class ScrollUndoTests: XCTestCase {

    /// What real pages have that a strip can change in the rows above it.
    private let pages: [(name: String, page: ScrollPage)] = [
        ("text", ScrollPage(width: 240, viewport: 200, length: 1400)),
        ("header and banner", ScrollPage(width: 240, viewport: 200, length: 1400, header: 30, banner: 36)),
        ("sides that stay", ScrollPage(width: 360, viewport: 200, length: 1400, leftSide: 80, rightSide: 50)),
        ("sides at their own rate", ScrollPage(width: 360, viewport: 200, length: 1400, leftSide: 80, sideRate: 0.4)),
        ("glass bar", ScrollPage(width: 240, viewport: 200, length: 1400, glass: 36)),
    ]

    /// Adds a frame per offset, each a part of its own.
    private func capture(_ page: ScrollPage, _ offsets: [Int], undoBytes: Int = 128 << 20) -> ScrollStitcher {
        let stitcher = ScrollStitcher(firstFrame: page.frame(at: offsets[0]), undoBytes: undoBytes)
        for offset in offsets.dropFirst() {
            stitcher.add(page.frame(at: offset))
            stitcher.endPart()
        }
        return stitcher
    }

    func testUndoTakesBackExactlyWhatTheLastPartAdded() {
        for (name, page) in pages {
            let undone = capture(page, [0, 60, 120, 180]), without = capture(page, [0, 60, 120])
            XCTAssertTrue(undone.undoPart(), name)
            XCTAssertEqual(undone.length, without.length, name)
            let image = undone.finish(), expected = without.finish()
            XCTAssertEqual(image.height, expected.height, name)
            assertSamePixels(image, expected, rows: 0..<min(image.height, expected.height), name)
        }
    }

    /// Every property goes back, also one that is added later. What only says
    /// how the capture goes on may differ.
    func testUndoPutsEveryPropertyBack() {
        let goesOn: Set = ["reference", "referenceSamples", "lastShift", "framesSinceReference", "leftAt", "parts", "partIsOpen"]
        for (name, page) in pages {
            let undone = capture(page, [0, 60, 120, 180]), without = capture(page, [0, 60, 120])
            undone.undoPart()
            let expected = Reflect.describedProperties(of: without)
            for (property, value) in Reflect.describedProperties(of: undone) where !goesOn.contains(property) {
                // Images are compared by their pixels in the test above.
                if value.contains("CGImage") || value.contains("ScrollCanvas") { continue }
                XCTAssertEqual(value, expected[property], "\(property), \(name)")
            }
        }
    }

    /// Scrolled on after an undo, the image shows the page as if nothing had happened.
    func testTheNextFrameJoinsOnWithoutASeam() {
        for (name, page) in pages where page.sideRate == 0 {
            let undone = capture(page, [0, 60, 120, 180]), straight = capture(page, [0, 60, 120, 210])
            undone.undoPart()
            undone.add(page.frame(at: 210))
            XCTAssertEqual(undone.offset, 210, name)
            let image = undone.finish(), expected = straight.finish()
            XCTAssertEqual(image.height, expected.height, name)
            assertSamePixels(image, expected, rows: 0..<min(image.height, expected.height), name)
        }
    }

    /// The page still stands where the part ended. Until it is scrolled on from
    /// there, what was taken back stays out: also with the frame taken when the
    /// capture ends, and on the way back up.
    func testWhatWasTakenBackStaysOutUntilThePageScrollsOn() {
        let page = pages[1].page
        for ways in [[180], [180, 180], [150], [120], [60, 90], [150, 140, 130]] {
            let stitcher = capture(page, [0, 60, 120, 180])
            stitcher.undoPart()
            let length = stitcher.length
            for offset in ways { stitcher.add(page.frame(at: offset)) }
            XCTAssertEqual(stitcher.finish().height, length, "\(ways)")
        }
    }

    /// Back above the end of the image and down again is scrolling on.
    func testScrollingBackAndDownAgainGoesOn() {
        let page = pages[0].page
        let stitcher = capture(page, [0, 60, 120, 180])
        stitcher.undoPart()
        for offset in [150, 90, 140, 190] { stitcher.add(page.frame(at: offset)) }
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 190 + page.viewport)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    /// The page is left further down than a frame can still be placed from. The
    /// user has to know, and it is fine again once enough of the end shows.
    func testTheUserIsToldWhenThePageIsTooFarBeyondWhatIsLeft() {
        let page = pages[0].page
        let stitcher = capture(page, [0])
        // One gesture without a pause, in two leaps.
        for offset in [95, 235] { stitcher.add(page.frame(at: offset)) }
        stitcher.endPart()
        XCTAssertFalse(stitcher.isLost)
        stitcher.undoPart()
        XCTAssertEqual(stitcher.length, page.viewport)
        XCTAssertTrue(stitcher.isLost)
        for offset in [180, 130, 80] { stitcher.add(page.frame(at: offset)) }
        XCTAssertFalse(stitcher.isLost)
        stitcher.add(page.frame(at: 150))
        let image = stitcher.finish()
        XCTAssertEqual(image.height, 150 + page.viewport)
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.length))
    }

    func testEveryPartCanBeTakenBackButNotTheFirstFrame() {
        let page = pages[0].page
        let stitcher = capture(page, [0, 60, 120, 180])
        for expected in [120, 60, 0] {
            XCTAssertTrue(stitcher.canUndo)
            XCTAssertTrue(stitcher.undoPart())
            XCTAssertEqual(stitcher.length, expected + page.viewport)
        }
        XCTAssertFalse(stitcher.canUndo)
        XCTAssertFalse(stitcher.undoPart())
        let image = stitcher.finish()
        assertSamePixels(image, page.whole(), rows: 0..<min(image.height, page.viewport))
    }

    /// One gesture is one part, but half a screen at most.
    func testStripsOfOneGestureAreTakenBackTogether() {
        let page = pages[0].page
        let stitcher = capture(page, [0, 60])
        for offset in [90, 120, 150] { stitcher.add(page.frame(at: offset)) }
        stitcher.endPart()
        stitcher.undoPart()
        XCTAssertEqual(stitcher.length, 60 + page.viewport)
        for offset in stride(from: 90, through: 390, by: 30) { stitcher.add(page.frame(at: offset)) }
        stitcher.undoPart()
        XCTAssertGreaterThan(stitcher.length, 60 + page.viewport, "a long scroll is several parts")
    }

    /// Long captures keep only the latest parts, and always the last.
    func testMemoryForUndoIsBounded() {
        let page = pages[0].page
        let offsets = Array(stride(from: 0, through: 600, by: 60)), frame = page.width * page.viewport * 4
        for (bytes, parts) in [(0, 1), (4 * frame, 3)] {
            let stitcher = capture(page, offsets, undoBytes: bytes)
            var undone = 0
            while stitcher.undoPart() { undone += 1 }
            XCTAssertGreaterThanOrEqual(undone, parts, "\(bytes) bytes")
            XCTAssertLessThanOrEqual(undone, parts + 1, "\(bytes) bytes")
        }
    }

    /// Rows from beyond the end that were taken back leave a part with less in
    /// it. One with nothing left isn't a step.
    func testAPartThatWasAllOverscrollIsNoStep() {
        let page = ScrollPage(width: 240, viewport: 200, length: 300)
        let stitcher = capture(page, [0, 60, 100, 150])
        stitcher.add(page.frame(at: 100))
        XCTAssertTrue(stitcher.dropOverscroll())
        XCTAssertEqual(stitcher.length, page.length)
        XCTAssertTrue(stitcher.undoPart())
        XCTAssertEqual(stitcher.length, 60 + page.viewport)
    }

    /// What doesn't fit isn't counted, and what is there stays whole.
    func testAFullImageTakesNothingMore() {
        let page = pages[1].page
        let stitcher = ScrollStitcher(firstFrame: page.frame(at: 0), maximumLength: 300)
        var offset = 0
        while !stitcher.isFull, offset < page.end { offset += 60; stitcher.add(page.frame(at: offset)); stitcher.endPart() }
        XCTAssertTrue(stitcher.isFull)
        let strips = stitcher.appendedStrips, length = stitcher.length
        XCTAssertGreaterThanOrEqual(length, 300)
        stitcher.add(page.frame(at: offset + 60))
        XCTAssertEqual(stitcher.appendedStrips, strips)
        XCTAssertEqual(stitcher.length, length)
        let image = stitcher.finish()
        XCTAssertEqual(image.height, length)
        assertSamePixels(image, page.whole(), rows: page.header..<min(image.height, length - page.banner))
    }
}
