import AppKit
import XCTest

/// Command-Tab during a capture hands the keyboard to another app while the
/// overlay still covers the screen; an overlay takes it back so Esc cancels.
final class OverlayKeyboardFocusTests: XCTestCase {

    private let left = NSRect(x: 0, y: 0, width: 1512, height: 982)
    private let right = NSRect(x: 1512, y: 0, width: 2560, height: 1440)
    private var onRight: NSPoint { NSPoint(x: right.midX, y: right.midY) }
    private var onLeft: NSPoint { NSPoint(x: left.midX, y: left.midY) }

    private func candidate(_ frame: NSRect, presented: Bool = true, selection: Bool = false)
        -> OverlayKeyboardFocus.Candidate {
        OverlayKeyboardFocus.Candidate(isPresented: presented, hasSelection: selection, screenFrame: frame)
    }

    func testTheOverlayHoldingTheSelectionWinsOverThePointer() {
        let overlays = [candidate(left, selection: true), candidate(right)]
        XCTAssertEqual(OverlayKeyboardFocus.target(among: overlays, pointer: onRight), 0)
    }

    func testWithoutASelectionTheOverlayUnderThePointerWins() {
        let overlays = [candidate(left), candidate(right)]
        XCTAssertEqual(OverlayKeyboardFocus.target(among: overlays, pointer: onRight), 1)
        XCTAssertEqual(OverlayKeyboardFocus.target(among: overlays, pointer: onLeft), 0)
    }

    func testAnOverlayStillWaitingForItsCaptureNeverTakesTheKeyboard() {
        // Making it key would bring it up empty over the live desktop.
        let waiting = [candidate(left), candidate(right, presented: false, selection: true)]
        XCTAssertEqual(OverlayKeyboardFocus.target(among: waiting, pointer: onRight), 0,
                       "Esc must still reach the overlay that is showing")
        XCTAssertNil(OverlayKeyboardFocus.target(among: [candidate(left, presented: false)], pointer: onLeft))
    }

    func testAPointerOffEveryDisplayStillReachesAnOverlay() {
        let overlays = [candidate(left), candidate(right)]
        XCTAssertEqual(OverlayKeyboardFocus.target(among: overlays, pointer: NSPoint(x: -500, y: -500)), 0)
        XCTAssertNil(OverlayKeyboardFocus.target(among: [], pointer: onLeft))
    }
}
