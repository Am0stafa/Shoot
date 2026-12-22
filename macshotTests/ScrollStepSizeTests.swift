import CoreGraphics
import XCTest

/// The steps Auto Scroll takes have to be ones the matcher places exactly,
/// whatever is on the page and pinned over it.
@MainActor
final class ScrollStepSizeTests: XCTestCase {

    private static let pages: [(name: String, page: ScrollPage)] = {
        let width = 300, viewport = 220, length = viewport * 8, header = 20
        func page(_ content: ScrollPage.Content = .text, header: Int = header, banner: Int = 0, side: Int = 0, video: CGRect? = nil) -> ScrollPage {
            ScrollPage(width: width, viewport: viewport, length: length, content: content, header: header, banner: banner,
                       leftSide: side, rightSide: side, video: video)
        }
        return [
            ("text", page(header: 0)),
            ("a header and a banner", page(banner: 40)),
            ("a cookie banner over nearly half the window", page(banner: 90)),
            ("fixed sidebars", page(side: 60)),
            ("a playing video", page(video: CGRect(x: 32, y: 440, width: 176, height: 96))),
            ("a table", page(.rows)),
            ("little text", page(.sparse)),
            ("pictures", page(.pictures)),
        ]
    }()

    /// Every speed's step, on every page, at several places.
    func testEveryStepIsPlacedExactly() throws {
        for (name, page) in Self.pages {
            let area = page.viewport - page.header - page.banner
            for speed in 1...4 {
                let step = Int(Double(area) * AutoScrollPlan.share(speed: speed))
                for start in [37, 391, 868] {
                    let before = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start, moment: 1)))
                    let after = try XCTUnwrap(ScrollFrameMatcher.samples(of: page.frame(at: start + step, moment: 2)))
                    let match = ScrollFrameMatcher.match(previous: before, current: after, pinnedBottom: page.banner)
                    XCTAssertEqual(match?.shift, step, "\(name) at speed \(speed) from \(start)")
                }
            }
        }
    }
}
