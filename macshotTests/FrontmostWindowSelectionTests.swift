import CoreGraphics
import XCTest

/// Which window Capture Active Window takes, from the window server's list.
final class FrontmostWindowSelectionTests: XCTestCase {

    private static let macshot: pid_t = 99
    private static let app: pid_t = 42
    private static let otherApp: pid_t = 77
    private let displays = [CGRect(x: 0, y: 0, width: 1000, height: 800),
                            CGRect(x: 1000, y: 0, width: 1000, height: 800)]

    private func window(_ id: CGWindowID, of pid: pid_t = FrontmostWindowSelectionTests.app, layer: Int = 0,
                        _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                        _ title: String? = "Document") -> WindowSelectionCandidate {
        WindowSelectionCandidate(id: id, ownerPID: pid, layer: layer,
                                 bounds: CGRect(x: x, y: y, width: width, height: height), title: title)
    }

    private func selected(_ windows: [WindowSelectionCandidate], frontmost: pid_t? = FrontmostWindowSelectionTests.app,
                          finder: pid_t? = nil, openedByLink: Bool = false) -> CGWindowID? {
        FrontmostWindowSelection.select(from: windows, displays: displays, frontmostPID: frontmost,
                                        ownPID: Self.macshot, finderPID: finder, openedByLink: openedByLink)?.id
    }

    // MARK: - The active app

    func testFrontmostWindowPrefersSourceApplicationAndLargestDisplayOverlap() {
        let auxiliary = window(1, 408, 108, 60, 20, "Window")
        let source = window(2, 400, 100, 800, 600, "Source")
        let other = window(3, of: Self.otherApp, 0, 0, 900, 600, "Other")
        XCTAssertEqual(selected([auxiliary, source, other]), 2)
        XCTAssertEqual(FrontmostWindowSelection.displayIndex(showingMostOf: source.bounds, displays: displays), 0)
    }

    func testAnotherAppsWindowInFrontIsNotTheActiveOne() {
        XCTAssertEqual(selected([window(1, of: Self.otherApp, layer: 3, 0, 0, 400, 300, "Player"),
                                 window(2, of: Self.otherApp, 0, 0, 900, 700),
                                 window(3, 100, 100, 600, 400)]), 3)
    }

    func testAnActiveAppWithoutAWindowHasNoActiveWindow() {
        // Finder after a click on the desktop. Capturing the window of some
        // other app would be a surprise.
        XCTAssertNil(selected([window(1, of: Self.otherApp, 0, 0, 900, 700)]))
        XCTAssertNil(selected([]))
    }

    func testWindowsNobodySeesAreSkipped() {
        XCTAssertEqual(selected([window(1, 0, 0, 1, 1, "Focus proxy"),
                                 window(2, 3000, 100, 600, 400, "On a display that is gone"),
                                 window(3, layer: 25, 500, 0, 40, 24, "Status item"),
                                 window(4, 100, 100, 600, 400)]), 4)
    }

    func testAnEntryOfTheWindowListIsReadAndAnInvisibleOneIsNot() throws {
        let info: [String: Any] = [
            kCGWindowNumber as String: 7, kCGWindowOwnerPID as String: 42, kCGWindowLayer as String: 0,
            kCGWindowBounds as String: ["X": 10, "Y": 20, "Width": 300, "Height": 200],
            kCGWindowName as String: "Notes", kCGWindowAlpha as String: 1.0,
        ]
        XCTAssertEqual(WindowSelectionCandidate(windowInfo: info), window(7, 10, 20, 300, 200, "Notes"))
        var clear = info
        clear[kCGWindowAlpha as String] = 0.0
        XCTAssertNil(WindowSelectionCandidate(windowInfo: clear))
        var broken = info
        broken[kCGWindowBounds as String] = nil
        XCTAssertNil(WindowSelectionCandidate(windowInfo: broken))
    }

    // MARK: - Sheets, popovers and dialogs

    func testASheetBelongsToTheWindowItIsOn() {
        let document = window(2, 100, 100, 600, 500, "Untitled")
        XCTAssertEqual(selected([window(1, 270, 160, 260, 220, ""), document]), 2)
        XCTAssertEqual(selected([window(1, 270, 160, 260, 220, nil), window(2, 100, 100, 600, 500, "")]), 2,
                       "also in an app that names none of its windows")
    }

    func testAPopoverOnASheetBelongsToTheDocument() {
        XCTAssertEqual(selected([window(1, 300, 200, 80, 60, ""), window(2, 270, 160, 260, 220, ""),
                                 window(3, 100, 100, 600, 500)]), 3)
    }

    func testAWindowOfItsOwnStaysTheActiveOne() {
        // Named, unnamed among unnamed ones, and next to the window behind it.
        XCTAssertEqual(selected([window(1, 270, 160, 260, 220, "Info"), window(2, 100, 100, 600, 500)]), 1)
        XCTAssertEqual(selected([window(1, 120, 160, 260, 220, ""), window(2, 100, 100, 600, 500, "")]), 1)
        XCTAssertEqual(selected([window(1, 720, 160, 260, 220, ""), window(2, 100, 100, 600, 500)]), 1)
        XCTAssertEqual(selected([window(1, 100, 100, 600, 500, ""), window(2, 100, 100, 600, 500, "")]), 1)
    }

    func testFindersQuickLookPreviewIsAWindowOfItsOwn() {
        let windows = [window(1, 300, 160, 400, 300, ""), window(2, 100, 100, 800, 500, "Downloads")]
        XCTAssertEqual(selected(windows, finder: Self.app), 1)
        XCTAssertEqual(selected(windows, finder: Self.otherApp), 2)
    }

    func testADialogThatBlocksTheAppIsTheActiveWindow() {
        // An app-modal alert sits above the document and is not part of it.
        XCTAssertEqual(selected([window(1, layer: 3, 700, 100, 200, 300, "Inspector"),
                                 window(2, layer: 8, 300, 200, 260, 180, ""),
                                 window(3, 100, 100, 600, 500)]), 2)
    }

    func testAPaletteIsNotTheActiveWindowUnlessItIsTheOnlyOne() {
        let palette = window(1, layer: 3, 700, 100, 200, 300, "Fonts")
        XCTAssertEqual(selected([palette, window(2, 100, 100, 600, 500)]), 2)
        XCTAssertEqual(selected([palette]), 1, "a player kept on top has only a floating window")
    }

    // MARK: - macshot itself

    func testMacshotsOwnWindowCountsWhileMacshotIsActive() {
        let windows = [window(1, of: Self.macshot, 200, 200, 500, 400, "Editor"), window(2, 100, 100, 600, 500)]
        XCTAssertEqual(selected(windows, frontmost: Self.macshot), 1)
        XCTAssertEqual(selected(windows, frontmost: Self.app), 2)
    }

    func testALinkMeansTheAppBelowMacshot() {
        // Opening a link makes macshot the active app and brings its editor
        // in front of the window the user was in.
        let app = window(2, 100, 100, 600, 500), editor = window(1, of: Self.macshot, 200, 200, 500, 400, "Editor")
        XCTAssertEqual(selected([editor, app], frontmost: Self.macshot, openedByLink: true), 2)
        XCTAssertEqual(selected([editor], frontmost: Self.macshot, openedByLink: true), 1)
        XCTAssertEqual(selected([app], frontmost: Self.macshot), 2, "a menu bar app without a window of its own")
    }

    func testTheAppBelowMacshotIsJudgedByItsOwnWindowsOnly() {
        // A third app's modal alert further back must not win.
        XCTAssertEqual(selected([window(1, 100, 100, 600, 500),
                                 window(2, of: Self.otherApp, layer: 8, 0, 0, 300, 200, "")],
                                frontmost: Self.macshot), 1)
    }
}
