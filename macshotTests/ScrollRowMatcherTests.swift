import CoreGraphics
import XCTest

/// Rows found again to the last sample settle what a mean difference can't:
/// tables whose rows differ in a few digits, and pages that went too far between
/// two frames to be placed at all.
@MainActor
final class ScrollRowMatcherTests: XCTestCase {

    private func match(_ page: ScrollPage, from: Int, by step: Int, hint: Int = 0) throws -> ScrollFrameMatcher.Match? {
        let before = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: from)))
        let after = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: from + step)))
        return ScrollFrameMatcher.match(previous: before, current: after, hint: hint, pinnedBottom: page.banner)
    }

    private func page(_ content: ScrollPage.Content = .text, header: Int = 0, banner: Int = 0, side: Int = 0,
                      sideRate: Double = 0) -> ScrollPage {
        ScrollPage(width: 240, viewport: 200, length: 2600, content: content, header: header, banner: banner,
                   leftSide: side, rightSide: side, sideRate: sideRate)
    }

    /// Page Down, a link to another section, a hard flick: nothing of the frame
    /// before is left on screen. Placed anywhere, the rows between are missing
    /// from the image without a word.
    func testAPageThatWentFurtherThanAFrameShowsIsNotPlaced() throws {
        let pages = [("text", page()), ("a table", page(.rows)), ("little text", page(.sparse)), ("pictures", page(.pictures)),
                     ("sidebars", page(side: 48)), ("sides that follow slowly", page(side: 48, sideRate: 0.4)),
                     ("posts with the same buttons", page(.feed))]
        for (name, page) in pages {
            for far in [203, 233, 323, 483] {
                for start in [23, 401, 1202] {
                    for hint in [0, 20] {
                        let match = try match(page, from: start, by: far, hint: hint)
                        XCTAssertTrue(match == nil || match?.shift == 0,
                                      "\(name): \(far) pixels from \(start) placed at \(match?.shift ?? 0), expected \(hint)")
                    }
                }
            }
        }
    }

    /// Thick letters are found again a few rows off as well, and on a small area
    /// the header and the banner outweigh them.
    func testASmallAreaIsPlacedToTheRow() throws {
        let page = ScrollPage(width: 160, viewport: 140, length: 800, header: 20, banner: 24)
        for start in [0, 24, 58, 301] {
            for step in [3, 5, 7, 11, 19, 38] {
                XCTAssertEqual(try match(page, from: start, by: step)?.shift, step, "\(step) pixels from \(start)")
            }
        }
    }

    /// Every row has the same picture and a label of its own, and between two of them is nothing. In
    /// a selection this low the pictures say that the page went back, the labels that it went on, and
    /// the rows both ways have in common are blank. macshot crashed there.
    func testRowsWithNothingInThemDoNotDecide() throws {
        var random = SeededGenerator(seed: 11)
        func noise(_ width: Int, _ height: Int) -> [[Float]] {
            (0..<height).map { _ in (0..<width).map { _ in Float.random(in: 0...200, using: &random) } }
        }
        let picture = noise(32, 32), labels = (0..<4).map { _ in noise(32, 22) }
        func frame(at offset: Int) -> CGImage {
            ScrollPage.draw(width: 80, height: 80) { context in
                for row in 0..<4 {
                    for (block, x, y) in [(picture, 4, 14), (labels[row], 44, 19)] {
                        for (line, values) in block.enumerated() {
                            for (column, value) in values.enumerated() {
                                context.setFillColor(CGColor(gray: CGFloat(value) / 255, alpha: 1))
                                context.fill(CGRect(x: x + column, y: row * 60 + y + line - offset, width: 1, height: 1))
                            }
                        }
                    }
                }
            }
        }
        for (before, after) in [(50, 86), (0, 36), (24, 60), (50, 74), (86, 50)] {
            let a = try XCTUnwrap(ScrollFrameMatcher.samples(of: frame(at: before))), b = try XCTUnwrap(ScrollFrameMatcher.samples(of: frame(at: after)))
            for hint in [0, after - before] {
                _ = ScrollFrameMatcher.match(previous: a, current: b, hint: hint, pinnedBottom: 0)
                let sides = ScrollRowMatcher(previous: a, current: b, bands: [0...(b.columnCount - 1)]).sides(previous: a, current: b)
                if let page = sides.page(of: b.columnCount) { XCTAssertFalse(page.isEmpty) }
            }
        }
    }

    /// A cookie banner can hide nearly half of the page.
    func testATallBannerDoesNotHoldThePage() throws {
        let page = page(header: 22, banner: 80)
        for start in [23, 401, 811, 1202] {
            for step in [5, 12, 29, 49, 58] {
                XCTAssertEqual(try match(page, from: start, by: step)?.shift, step, "\(step) pixels from \(start)")
            }
        }
    }

    /// Whatever the page shows, a step that leaves something on screen is placed.
    func testWhatIsStillOnScreenIsPlaced() throws {
        for (name, page) in [("a table", page(.rows)), ("little text", page(.sparse)), ("sides that follow slowly", page(side: 48, sideRate: 0.4))] {
            for start in [23, 401, 1202] {
                for step in [10, 24, 40, 60, 80, 100] {
                    XCTAssertEqual(try match(page, from: start, by: step)?.shift, step, "\(name): \(step) pixels from \(start)")
                }
            }
        }
    }

    /// A video fills most of the window and looks different in every frame. The
    /// lines beside it say where the page is, to the pixel. Where too little of
    /// them is left the page isn't placed at all, not even one pixel off.
    func testBesideALargeVideoAPageIsPlacedExactlyOrNotAtAll() throws {
        let page = ScrollPage(width: 240, viewport: 200, length: 1200, video: CGRect(x: 0, y: 440, width: 240, height: 144))
        var placed = 0, all = 0
        for step in [12, 24, 40, 60, 70] {
            for start in stride(from: 300, to: 480, by: 9) {
                let before = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start, moment: 1)))
                let after = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start + step, moment: 2)))
                all += 1
                guard let match = ScrollFrameMatcher.match(previous: before, current: after) else { continue }
                placed += 1
                XCTAssertEqual(match.shift, step, "\(step) pixels from \(start)")
            }
        }
        XCTAssertGreaterThan(placed, all * 3 / 4)
    }

    /// Rows are compared in groups of columns. One that reached from a sidebar into the page
    /// never followed it as a whole, so no line was ever found whole.
    func testAPageBetweenSidebarsIsPlaced() throws {
        let table = ScrollPage(width: 1200, viewport: 400, length: 4000, content: .rows, leftSide: 264, rightSide: 324)
        var video = ScrollPage(width: 1200, viewport: 400, length: 4000, content: .feed, leftSide: 264, rightSide: 324)
        video.video = CGRect(x: 276, y: 1000, width: 544, height: 208)
        for (name, page) in [("a table", table), ("a feed with a video", video)] {
            for start in [650, 730, 810, 890] {
                for step in [20, 48, 80, 120] {
                    let before = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start, moment: 1)))
                    let after = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start + step, moment: 2)))
                    XCTAssertEqual(ScrollFrameMatcher.match(previous: before, current: after)?.shift, step, "\(name): \(step) pixels from \(start)")
                }
            }
        }
    }

    /// A documentation page has a sidebar on both sides. They scroll along until the header
    /// is gone and stop there. In that one step they go less far than the page, and there is
    /// more in them than in the page between them.
    func testThePageIsToldFromTheSidebarsBesideIt() throws {
        for (name, content) in [("text", ScrollPage.Content.text), ("little text", .sparse), ("a table", .rows), ("pictures", .pictures)] {
            let page = ScrollPage(width: 700, viewport: 500, length: 3000, content: content,
                                  leftSide: 154, rightSide: 189, sideRate: 1, sideEnd: 130)
            for step in [60, 200] {
                XCTAssertEqual(try match(page, from: 100, by: step)?.shift, step, "\(name): \(step) pixels")
            }
        }
    }

    /// The row under the pointer is often drawn in another color, and it is
    /// another row in every frame. In a table of nearly equal rows that must not
    /// look like another part of it.
    func testTheRowUnderThePointerDoesNotHideATable() throws {
        let page = page(.rows)
        func frame(at offset: Int, pointer y: Int) throws -> ScrollFrameMatcher.Samples {
            let picture = page.frame(at: offset)
            let row = (offset + y) / 22 * 22 - offset
            return try XCTUnwrap(ScrollFrameMatcher.samples(of: ScrollPage.draw(width: page.width, height: page.viewport) { context in
                context.saveGState()
                context.translateBy(x: 0, y: CGFloat(page.viewport))
                context.scaleBy(x: 1, y: -1)
                context.draw(picture, in: CGRect(x: 0, y: 0, width: page.width, height: page.viewport))
                context.restoreGState()
                context.setFillColor(CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 0.2))
                context.fill(CGRect(x: 0, y: row, width: page.width, height: 22))
            }))
        }
        for start in [23, 401, 1202] {
            for step in [10, 24, 40, 60, 80] {
                let match = ScrollFrameMatcher.match(previous: try frame(at: start, pointer: 90), current: try frame(at: start + step, pointer: 90))
                XCTAssertEqual(match?.shift, step, "\(step) pixels from \(start)")
            }
        }
    }
}
