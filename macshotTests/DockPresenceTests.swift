import XCTest

/// macshot stays in the Dock while a window could still come back, and
/// always while an image or video editor is open: scripts/build-local.sh
/// reads the Dock state (lsappinfo type "Foreground") to ask before quitting
/// a copy whose editor may hold an unsaved capture.
final class DockPresenceTests: XCTestCase {

    private let visible = DockPresence.Window(isVisible: true, isMiniaturized: false)
    private let minimized = DockPresence.Window(isVisible: false, isMiniaturized: true)
    /// A closed window that is still allocated (Settings keeps its window).
    private let closed = DockPresence.Window(isVisible: false, isMiniaturized: false)

    private func keeps(_ windows: [DockPresence.Window], stashed: Bool = false, editors: Int = 0) -> Bool {
        DockPresence.keepsDockIcon(titledWindows: windows, hasStashedWindows: stashed, openEditors: editors)
    }

    func testMacshotLeavesTheDockWhenNothingCanComeBack() {
        XCTAssertFalse(keeps([]))
        XCTAssertFalse(keeps([closed, closed]), "Closed windows don't count")
    }

    func testAVisibleWindowKeepsTheDockIcon() {
        XCTAssertTrue(keeps([closed, visible]))
    }

    /// The reported case: editor A is minimized, capture B ends, and
    /// returnFocusIfNeeded used to see no visible window and leave the Dock.
    /// Editor C, opened next, then stayed out of it too.
    func testAMinimizedWindowKeepsTheDockIcon() {
        XCTAssertTrue(keeps([minimized]))
        XCTAssertTrue(keeps([closed, minimized]))
    }

    /// An editor whose window is neither visible nor minimized (macshot is
    /// hidden, say, or a video is still being prepared) still holds its work.
    func testAnOpenEditorKeepsTheDockIconWhateverItsWindowShows() {
        XCTAssertTrue(keeps([closed], editors: 1))
        XCTAssertTrue(keeps([], editors: 2))
    }

    /// Windows hidden for a capture come back when it ends.
    func testWindowsHiddenForACaptureKeepTheDockIcon() {
        XCTAssertTrue(keeps([], stashed: true))
    }
}
