import AppKit
import XCTest

private extension OverlayKeyboardFocus {
    /// Every display has an overlay, as with
    /// `OverlayDisplayScope.pointerDisplayOnly` off.
    static func target(among candidates: [Candidate], pointer: NSPoint) -> Int? {
        target(among: candidates, displays: candidates.map(\.screenFrame), pointer: pointer)
    }
}

/// Command-Tab during a capture hands the keyboard to another app while the
/// overlay still covers the screen; an overlay takes it back so Esc cancels.
/// An app on a display without an overlay isn't covered, and keeps it.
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

    // MARK: - One display covered

    /// The overlay used to take the keyboard back from an app clicked on a
    /// display it left usable: typing there selected the whole covered
    /// display (F), restored Last Area (R) or, after a selection, picked tools.
    func testAnAppOnADisplayWithoutAnOverlayKeepsTheKeyboard() {
        for selection in [false, true] {
            let overlay = [candidate(left, selection: selection)]
            XCTAssertNil(OverlayKeyboardFocus.target(among: overlay, displays: [left, right], pointer: onRight),
                         "selection: \(selection)")
            XCTAssertEqual(OverlayKeyboardFocus.target(among: overlay, displays: [left, right], pointer: onLeft), 0,
                           "Command-Tab over the overlay: Esc must still cancel (selection: \(selection))")
        }
    }

    func testOnlyADisplayWithoutAnOverlayLeavesTheKeyboardWithTheApp() {
        let displays = [left, right]
        XCTAssertNil(OverlayKeyboardFocus.target(among: [candidate(left)], displays: displays, pointer: onRight))
        // The same display with its overlay on the way: covered, as before.
        let waiting = [candidate(left), candidate(right, presented: false)]
        XCTAssertEqual(OverlayKeyboardFocus.target(among: waiting, displays: displays, pointer: onRight), 0)
        // On no display at all, as when one was just unplugged.
        XCTAssertEqual(OverlayKeyboardFocus.target(among: [candidate(left)], displays: displays,
                                                   pointer: NSPoint(x: -500, y: -500)), 0)
    }

    /// Pushed against the top of a display, where the menu bar is, the
    /// pointer's y is the frame's maxY, which `NSRect.contains` leaves out.
    func testThePointerAtTheMenuBarIsOnThatDisplay() {
        XCTAssertNil(OverlayKeyboardFocus.target(among: [candidate(left)], displays: [left, right],
                                                 pointer: NSPoint(x: right.midX, y: right.maxY)))
        // Displays one above the other share that y: it is the lower one's menu bar.
        let above = NSRect(x: 0, y: left.maxY, width: 1920, height: 1080)
        let menuBar = NSPoint(x: left.midX, y: left.maxY)
        XCTAssertNil(OverlayKeyboardFocus.target(among: [candidate(above)], displays: [left, above], pointer: menuBar))
        XCTAssertEqual(OverlayKeyboardFocus.target(among: [candidate(left)], displays: [left, above], pointer: menuBar), 0)
    }

    // MARK: - Focus after the capture

    /// The app in front once a capture that started with "Start" in front has
    /// ended, when each of `switches` activated during it with the pointer there.
    private func appInFront(after switches: (app: String, pointer: NSPoint)..., overlays: [NSRect]) -> String? {
        switches.reduce("Start") { current, activated in
            OverlayKeyboardFocus.appToRefocus(after: activated.app, current: current, overlays: overlays,
                                              displays: [left, right], pointer: activated.pointer)
        }
    }

    /// The end of a capture used to bring back the app that was in front when
    /// it started, over the one the user had since clicked on a display that
    /// was left usable.
    func testAnAppSwitchedToOnADisplayWithoutAnOverlayGetsTheFocusBack() {
        XCTAssertEqual(appInFront(after: ("Notes", onRight), overlays: [left]), "Notes")
        // The last one the user switched to there, the first app included.
        XCTAssertEqual(appInFront(after: ("Notes", onRight), ("Mail", onRight), overlays: [left]), "Mail")
        XCTAssertEqual(appInFront(after: ("Notes", onRight), ("Start", onRight), overlays: [left]), "Start")
        // Pushed against the top of the display, where its menu bar is.
        XCTAssertEqual(appInFront(after: ("Notes", NSPoint(x: right.midX, y: right.maxY)), overlays: [left]), "Notes")
    }

    func testAnAppActivatedUnderAnOverlayNeverGetsTheFocusBack() {
        // Command-Tab with every display covered.
        XCTAssertEqual(appInFront(after: ("Notes", onLeft), ("Mail", onRight), overlays: [left, right]), "Start")
        // Over the only overlay: it doesn't replace the app switched to before it either.
        XCTAssertEqual(appInFront(after: ("Mail", onLeft), overlays: [left]), "Start")
        XCTAssertEqual(appInFront(after: ("Notes", onRight), ("Mail", onLeft), overlays: [left]), "Notes")
        // On no display at all, as when one was just unplugged.
        XCTAssertEqual(appInFront(after: ("Notes", NSPoint(x: -500, y: -500)), overlays: [left]), "Start")
    }

    /// Before the overlays are up (a capture delay counting down) and after
    /// they are gone, no display counts as left usable by the capture.
    func testWithoutAnyOverlayTheAppFromTheStartGetsTheFocusBack() {
        XCTAssertEqual(appInFront(after: ("Notes", onRight), overlays: []), "Start")
    }

    /// One rule for both: the app that keeps the keyboard during the capture
    /// is the one that has the focus after it.
    func testTheAppThatKeepsTheKeyboardIsTheOneThatGetsTheFocusBack() {
        let pointers = [onLeft, onRight, NSPoint(x: right.midX, y: right.maxY), NSPoint(x: -500, y: -500)]
        for overlays in [[left], [right], [left, right]] {
            for pointer in pointers {
                let keepsTheKeyboard = OverlayKeyboardFocus.target(
                    among: overlays.map { candidate($0) }, displays: [left, right], pointer: pointer) == nil
                XCTAssertEqual(appInFront(after: ("Notes", pointer), overlays: overlays),
                               keepsTheKeyboard ? "Notes" : "Start", "overlays: \(overlays), pointer: \(pointer)")
            }
        }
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
