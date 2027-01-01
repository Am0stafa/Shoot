import CoreGraphics
import XCTest

/// Another app's window over the page would be stitched into it. What belongs to
/// the page, to macshot, or floats over everything is not in the way.
@MainActor
final class ScrollCaptureTargetTests: XCTestCase {

    private let macshot: pid_t = 10, browser: pid_t = 20, mail: pid_t = 30
    private let area = CGRect(x: 100, y: 100, width: 600, height: 500)
    private lazy var page = ScrollWindow(id: 1, processID: browser, frame: CGRect(x: 50, y: 50, width: 900, height: 800))

    private func isCovered(by window: ScrollWindow, startedWith: [ScrollWindow] = []) -> Bool? {
        ScrollCaptureTarget(in: startedWith + [page], area: area, ownProcess: macshot)?
            .isCovered(in: [window] + [page], area: area, ownProcess: macshot)
    }

    func testAnotherAppOverThePageIsInTheWay() {
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, frame: CGRect(x: 0, y: 0, width: 1200, height: 900))), true)
        // Not in the middle, but new rows come from the bottom.
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, frame: CGRect(x: 80, y: 520, width: 200, height: 300))), true)
    }

    func testWhatIsBesideOrBehindThePageIsNotInTheWay() {
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, frame: CGRect(x: 702, y: 100, width: 400, height: 500))), false)
        let target = ScrollCaptureTarget(in: [page], area: area, ownProcess: macshot)
        let behind = ScrollWindow(id: 2, processID: mail, frame: area)
        XCTAssertEqual(target?.isCovered(in: [page, behind], area: area, ownProcess: macshot), false)
    }

    func testMenusNotificationsAndPanelsAreNotInTheWay() {
        let whole = CGRect(x: 0, y: 0, width: 1200, height: 900)
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: macshot, frame: whole)), false, "macshot's own window")
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: browser, frame: area)), false, "a dialog of the page's app")
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, layer: 101, frame: area)), false, "a menu")
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, layer: 23, frame: area)), false, "a notification")
        XCTAssertEqual(isCovered(by: ScrollWindow(id: 2, processID: mail, alpha: 0, frame: area)), false, "an invisible window")
    }

    /// The selection was made with this window over its corner: it is part of it.
    func testAWindowThatWasThereFromTheStartIsPartOfThePicture() {
        let corner = ScrollWindow(id: 2, processID: mail, frame: CGRect(x: 600, y: 500, width: 300, height: 300))
        XCTAssertEqual(isCovered(by: corner, startedWith: [corner]), false)
        let moved = ScrollWindow(id: 2, processID: mail, frame: CGRect(x: 300, y: 300, width: 300, height: 300))
        XCTAssertEqual(isCovered(by: moved, startedWith: [corner]), true)
    }

    func testAPageThatIsGoneIsNotCaptured() {
        let target = ScrollCaptureTarget(in: [page], area: area, ownProcess: macshot)
        let behind = ScrollWindow(id: 2, processID: mail, frame: area)
        XCTAssertEqual(target?.isCovered(in: [behind], area: area, ownProcess: macshot), true)
        // Its app showing the page in another window is fine.
        let replacement = ScrollWindow(id: 3, processID: browser, frame: page.frame)
        XCTAssertEqual(target?.isCovered(in: [replacement, behind], area: area, ownProcess: macshot), false)
    }

    /// The entries macOS gives, with their numbers and dictionaries.
    func testReadsMacOSWindowEntries() {
        let bounds = CGRect(x: 5, y: 6, width: 700, height: 800).dictionaryRepresentation
        let entry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: 42), kCGWindowOwnerPID as String: NSNumber(value: 77),
            kCGWindowLayer as String: NSNumber(value: 25), kCGWindowAlpha as String: NSNumber(value: 0.5),
            kCGWindowBounds as String: bounds,
        ]
        XCTAssertEqual(ScrollWindow(entry), ScrollWindow(id: 42, processID: 77, layer: 25, alpha: 0.5, frame: CGRect(x: 5, y: 6, width: 700, height: 800)))
        XCTAssertNil(ScrollWindow([:]))
    }
}
