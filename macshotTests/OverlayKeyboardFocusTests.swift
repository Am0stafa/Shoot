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

    // MARK: - What gets the keys

    /// Taking the keyboard back used to make the overlay view first responder
    /// unconditionally: a text annotation being typed stayed open, but every
    /// key went to the overlay (a beep) until the user clicked back into it.
    func testATextAnnotationBeingTypedKeepsTheKeys() throws {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let overlay = OverlayView(frame: frame)
        window.contentView = overlay
        // The text tool's editor: a text view in a scroll view in the overlay.
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 200, height: 40))
        let text = ScopedUndoTextView(frame: scroll.bounds)
        scroll.documentView = text
        overlay.addSubview(scroll)

        XCTAssertTrue(window.makeFirstResponder(text))
        OverlayKeyboardFocus.restoreFirstResponder(in: window, overlayView: overlay)
        XCTAssertTrue(window.firstResponder === text, "typing must keep going into the text box")

        // Nothing inside the overlay has the keys: the overlay takes them so Esc works.
        XCTAssertTrue(window.makeFirstResponder(nil))
        OverlayKeyboardFocus.restoreFirstResponder(in: window, overlayView: overlay)
        XCTAssertTrue(window.firstResponder === overlay)
    }

    func testOnlyRespondersInsideTheOverlayKeepTheKeys() {
        let overlay = NSView()
        let toolbarField = NSTextField()
        let strip = NSView()
        strip.addSubview(toolbarField)
        overlay.addSubview(strip)
        XCTAssertFalse(OverlayKeyboardFocus.needsFirstResponder(overlay, overlayView: overlay))
        XCTAssertFalse(OverlayKeyboardFocus.needsFirstResponder(toolbarField, overlayView: overlay))
        XCTAssertTrue(OverlayKeyboardFocus.needsFirstResponder(nil, overlayView: overlay))
        XCTAssertTrue(OverlayKeyboardFocus.needsFirstResponder(NSView(), overlayView: overlay))
        XCTAssertTrue(OverlayKeyboardFocus.needsFirstResponder(NSResponder(), overlayView: overlay),
                      "the window itself, after a field ended editing")
    }
}

/// Capture Last Area brought its overlay up on the saved display before that
/// display was captured (displays are captured one at a time, the one under
/// the pointer first), so the capture held macshot's own overlay.
final class LastSelectionRestoreTests: XCTestCase {
    private let left = NSRect(x: 0, y: 0, width: 1512, height: 982)
    private let right = NSRect(x: 1512, y: 0, width: 2560, height: 1440)

    func testTheSelectionWaitsForItsDisplaysCapture() {
        // The pointer's display (left) is shown first; the saved one isn't yet.
        XCTAssertEqual(LastSelectionRestore(savedScreenFrame: right, screenFrames: [left, right],
                                            presented: [true, false]), .wait)
        // Its capture landed: the selection goes there.
        XCTAssertEqual(LastSelectionRestore(savedScreenFrame: right, screenFrames: [left, right],
                                            presented: [true, true]), .restore(1))
    }

    func testTheSelectionOnTheFirstDisplayShownGoesUpAtOnce() {
        XCTAssertEqual(LastSelectionRestore(savedScreenFrame: left, screenFrames: [left, right],
                                            presented: [true, false]), .restore(0))
    }

    func testASelectionWhoseDisplayIsGoneIsDropped() {
        let unplugged = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(LastSelectionRestore(savedScreenFrame: unplugged, screenFrames: [left, right],
                                            presented: [true, true]), .drop)
        XCTAssertEqual(LastSelectionRestore(savedScreenFrame: left, screenFrames: [], presented: []), .drop)
    }
}
