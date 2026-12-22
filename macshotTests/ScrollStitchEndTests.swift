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
}
