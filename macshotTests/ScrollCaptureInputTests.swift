import CoreGraphics
import XCTest

/// What Auto Scroll sends, and where the pointer is meanwhile.
final class ScrollCaptureInputTests: XCTestCase {

    /// In a browser, a page selected without its toolbar; the bar is below it.
    private let window = CGRect(x: 0, y: 40, width: 1150, height: 770)
    private let area = CGRect(x: 60, y: 140, width: 1070, height: 660)
    private let hud = CGRect(x: 445, y: 806, width: 300, height: 36)

    private func place(_ pointer: CGPoint, window: CGRect?, hud: CGRect?) -> CGPoint? {
        ScrollCaptureInput.restingPlace(for: pointer, area: area, window: window, hud: hud)
    }

    /// On the page the pointer hovers whatever scrolls under it: Wikipedia's
    /// preview cards covered the rows being captured.
    func testAutoScrollMovesThePointerOffThePageOntoTheHUD() throws {
        let onThePage = try XCTUnwrap(place(CGPoint(x: 1129, y: 799), window: window, hud: hud))
        XCTAssertTrue(hud.contains(onThePage))
        XCTAssertLessThan(onThePage.x, hud.midX, "beside the buttons")
        XCTAssertNotNil(place(CGPoint(x: 20, y: 400), window: window, hud: hud), "the window, though not the captured part")
        XCTAssertNotNil(place(CGPoint(x: 600, y: 400), window: nil, hud: hud), "the captured part of an unknown window")
    }

    func testAutoScrollLeavesThePointerWhereItIsOutOfTheWay() {
        XCTAssertNil(place(CGPoint(x: 700, y: 824), window: window, hud: hud), "on the bar")
        XCTAssertNil(place(CGPoint(x: 1200, y: 200), window: window, hud: hud), "beside the window")
        XCTAssertNil(place(CGPoint(x: 600, y: 400), window: window, hud: nil), "no bar to go to")
    }

    /// Away from the rows that come in at the bottom.
    func testAutoScrollAimsItsEventsAtTheUpperPartOfTheSelection() {
        XCTAssertEqual(ScrollCaptureInput.scrollPoint(in: area), CGPoint(x: 595, y: 371))
    }

    // MARK: - Permission

    /// macOS 27.3 can allow control of chosen apps only: then the general check
    /// for posting events fails though macshot is trusted.
    func testWhatMacOSAllows() {
        XCTAssertEqual(ScrollCaptureAccess(canPostEvents: true, isTrusted: true), .allowed)
        XCTAssertEqual(ScrollCaptureAccess(canPostEvents: true, isTrusted: false), .allowed)
        XCTAssertEqual(ScrollCaptureAccess(canPostEvents: false, isTrusted: true), .partial)
        XCTAssertEqual(ScrollCaptureAccess(canPostEvents: false, isTrusted: false), .missing)
    }
}
