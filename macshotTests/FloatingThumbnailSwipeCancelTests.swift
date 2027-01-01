import Cocoa
import XCTest

/// A swipe over a floating preview dismisses it only when it is meant to, and
/// a cancelled one leaves the card where it was.
@MainActor
final class FloatingThumbnailSwipeCancelTests: XCTestCase {

    func testDismissThresholdScalesWithWidthAndAvoidsHairTrigger() {
        XCTAssertEqual(ThumbnailDismissMetrics.completionThreshold(forWidth: 120), 24)
        XCTAssertEqual(ThumbnailDismissMetrics.completionThreshold(forWidth: 240), 36)
        XCTAssertEqual(ThumbnailDismissMetrics.completionThreshold(forWidth: 400), 48)
        XCTAssertFalse(ThumbnailDismissMetrics.shouldDismiss(offset: 12, width: 240))
        XCTAssertFalse(ThumbnailDismissMetrics.shouldDismiss(offset: 35.9, width: 240))
        XCTAssertTrue(ThumbnailDismissMetrics.shouldDismiss(offset: 36, width: 240))
    }

    // MARK: - With a real card

    /// Runs `body` with a card at the right edge that waits just past the
    /// screen: the test never runs the event loop that would slide it in.
    private func withCard(_ body: (FloatingThumbnailController, ThumbnailView, NSWindow) throws -> Void) throws {
        guard let screen = NSScreen.preferred else { throw XCTSkip("no screen in this environment") }
        try withDefaults(["thumbnailAutoDismiss": 60, "thumbnailScale": 1.0]) {
            let card = FloatingThumbnailController(image: ImageProbe.solidImage())
            card.show(at: NSPoint(x: screen.visibleFrame.maxX, y: screen.visibleFrame.minY), corner: .bottomRight)
            defer { card.dismiss() }
            let view = try XCTUnwrap(card.thumbnailView)
            try body(card, view, XCTUnwrap(view.window))
        }
    }

    private func swipe(_ view: ThumbnailView, _ dx: CGFloat, begins: Bool = false, ends: Bool = false) {
        view.handleScrollDismiss(sample: .init(rawDX: dx, rawDY: 0, didBegin: begins, didEnd: ends,
                                               hasGesturePhase: true, isTrackpadLike: true), isOverButton: false)
    }

    func testASlightSidewaysScrollLeavesTheCard() throws {
        try withCard { card, view, _ in
            swipe(view, 4, begins: true)
            swipe(view, 16)
            swipe(view, 0, ends: true)
            view.finishScrollDismiss()
            XCTAssertTrue(card.canUpdateInPlace, "20 points are no swipe")
            XCTAssertTrue(card.isCountingDown, "it still leaves by itself")
        }
    }

    func testASwipeTowardTheEdgeDismissesTheCard() throws {
        try withCard { card, view, _ in
            swipe(view, 40, begins: true)
            view.finishScrollDismiss()
            XCTAssertFalse(card.canUpdateInPlace, "on its way out")
        }
    }

    func testSwipingBackKeepsTheCard() throws {
        try withCard { card, view, _ in
            swipe(view, 90, begins: true)
            swipe(view, -80)
            swipe(view, 0, ends: true)
            view.finishScrollDismiss()
            XCTAssertTrue(card.canUpdateInPlace)
            XCTAssertTrue(card.isCountingDown)
        }
    }

    /// It used to be at the end of its way in the same frame.
    func testTheCardSlidesOutAndBack() throws {
        for (distance, name) in [(CGFloat(20), "back"), (60, "out")] {
            try withCard { _, view, _ in
                swipe(view, distance, begins: true)
                view.finishScrollDismiss()
                XCTAssertEqual(view.dismissContentOffsetX, distance, "starts to slide \(name) from where it is")
            }
        }
    }

    /// Otherwise it left while the pointer rested on it.
    func testACardUnderThePointerDoesNotCountDownAfterACancelledSwipe() throws {
        try withCard { card, view, _ in
            view.mouseEntered(with: NSEvent())
            swipe(view, 20, begins: true)
            view.finishScrollDismiss()
            XCTAssertFalse(card.isCountingDown)
            view.mouseExited(with: NSEvent())
            XCTAssertTrue(card.isCountingDown)
        }
    }

    /// The window is wider than the card while it slides. A second swipe
    /// right after a cancelled one took that window for the card.
    func testASecondSwipeStartsFromTheCardsPlace() throws {
        try withCard { card, view, window in
            // Where it would be after sliding in.
            window.setFrame(card.windowFrame, display: false)
            swipe(view, 20, begins: true)
            let host = window.frame
            XCTAssertGreaterThan(host.width, card.windowFrame.width)
            view.finishScrollDismiss()

            swipe(view, 20, begins: true)
            XCTAssertEqual(window.frame, host)
            XCTAssertEqual(view.dismissContentOffsetX, 20)
            view.finishScrollDismiss()
        }
    }

    /// Another card leaving closes the gap in the stack at any time.
    func testACardThatMovesUpAfterACancelledSwipeHasItsOwnSizeAgain() throws {
        try withCard { card, view, window in
            window.setFrame(card.windowFrame, display: false)
            swipe(view, 20, begins: true)
            view.finishScrollDismiss()
            card.moveTo(origin: NSPoint(x: card.windowFrame.minX, y: card.windowFrame.minY + 50))
            XCTAssertEqual(window.frame.size, card.windowFrame.size)
            XCTAssertEqual(view.dismissContentBaseX, 0)
        }
    }

    /// Without its end, a swipe left the card shifted, and nothing moved or
    /// updated it any more.
    func testAnInterruptedSwipePutsTheCardBack() throws {
        let interruptions: [(String, (ThumbnailView) -> Void)] = [
            ("a press", { $0.mouseDown(with: NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!) }),
            ("a vertical scroll", { view in
                view.handleScrollDismiss(sample: .init(rawDX: 0, rawDY: 12, didBegin: true, didEnd: false,
                                                       hasGesturePhase: true, isTrackpadLike: true),
                                         isOverButton: false)
            }),
        ]
        for (name, interrupt) in interruptions {
            try withCard { card, view, _ in
                swipe(view, 60, begins: true)
                XCTAssertFalse(card.canUpdateInPlace)
                interrupt(view)
                XCTAssertTrue(card.canUpdateInPlace, name)
                XCTAssertTrue(card.isCountingDown, name)
            }
        }
    }
}
