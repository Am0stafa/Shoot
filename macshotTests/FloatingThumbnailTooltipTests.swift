import Cocoa
import XCTest

/// The corner buttons of a floating preview are symbols only, so each one
/// says what it does.
@MainActor
final class FloatingThumbnailTooltipTests: XCTestCase {

    private func card() -> ThumbnailView {
        let size = NSSize(width: 240, height: 160)
        let view = ThumbnailView(image: ImageProbe.solidImage(), thumbSize: size)
        view.frame = NSRect(origin: .zero, size: size)
        view.mouseEntered(with: NSEvent())
        return view
    }

    private func click(_ view: ThumbnailView, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    func testEveryCornerButtonDoesWhatItsTitleSays() throws {
        let view = card()
        var done: [String] = []
        view.onClose = { done.append(L("Dismiss")) }
        view.onPin = { done.append(L("Pin to Screen")) }
        view.onEdit = { done.append(L("Open in Editor")) }
        #if !OFFLINE
        view.onUpload = { done.append(L("Upload")) }
        #endif
        view.onBodyClick = { XCTFail("a button was clicked") }

        for button in view.cornerButtons {
            let rect = view.buttonRect(in: button.corner)
            XCTAssertTrue(view.bounds.contains(rect))
            try click(view, at: NSPoint(x: rect.midX, y: rect.midY))
        }
        XCTAssertEqual(done, view.cornerButtons.map(\.title))
        XCTAssertEqual(Set(done).count, done.count)
    }

    // MARK: - Tooltips

    /// Runs `body` with a card that waits just past the right edge of the
    /// screen: the test never runs the event loop that would slide it in.
    private func withRealCard(_ body: (FloatingThumbnailController, ThumbnailView, NSWindow) throws -> Void) throws {
        guard let screen = NSScreen.preferred else { throw XCTSkip("no screen in this environment") }
        try withDefaults(["thumbnailAutoDismiss": 0, "thumbnailScale": 1.0]) {
            let card = FloatingThumbnailController(image: ImageProbe.solidImage())
            card.show(at: NSPoint(x: screen.visibleFrame.maxX, y: screen.visibleFrame.minY), corner: .bottomRight)
            defer { card.dismiss() }
            try XCTSkipUnless(card.isOnScreen, "windows can't be shown in this environment")
            let view = try XCTUnwrap(card.thumbnailView)
            view.mouseEntered(with: NSEvent())
            try body(card, view, XCTUnwrap(view.window))
        }
    }

    private func move(to point: NSPoint, in view: ThumbnailView) throws {
        view.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
    }

    /// Rests on a button long enough for its tooltip.
    private func rest(on corner: FloatingThumbnailCorner, of view: ThumbnailView) throws {
        let rect = view.buttonRect(in: corner)
        try move(to: NSPoint(x: rect.midX, y: rect.midY), in: view)
        try XCTUnwrap(view.pendingTooltip).perform()
    }

    func testRestingOnAButtonSaysWhatItDoes() throws {
        try withRealCard { _, view, window in
            for button in view.cornerButtons {
                let rect = view.buttonRect(in: button.corner)
                try move(to: NSPoint(x: rect.midX, y: rect.midY), in: view)
                XCTAssertNil(view.tooltip?.shownText, "not before the pointer rests")
                try XCTUnwrap(view.pendingTooltip).perform()
                XCTAssertEqual(view.tooltip?.shownText, button.title)
                XCTAssertEqual(view.tooltip?.parent, window, "it goes wherever the card goes")
            }
            try move(to: NSPoint(x: 24, y: view.bounds.midY), in: view)
            XCTAssertNil(view.pendingTooltip)
            XCTAssertNil(view.tooltip?.shownText, "nothing to say about the picture")
        }
    }

    func testATooltipGoesWhenTheButtonIsUsedOrLeft() throws {
        let press = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let events: [(String, (ThumbnailView) -> Void)] = [
            ("a press", { $0.mouseDown(with: press) }),
            ("the context menu", { $0.rightMouseDown(with: press) }),
            ("leaving the card", { $0.mouseExited(with: NSEvent()) }),
            ("a swipe", { $0.handleScrollDismiss(sample: .init(
                rawDX: 10, rawDY: 0, didBegin: true, didEnd: false, hasGesturePhase: true, isTrackpadLike: true),
                isOverButton: false) }),
        ]
        for (name, happen) in events {
            try withRealCard { _, view, _ in
                view.onContextMenu = nil
                try rest(on: .topLeft, of: view)
                happen(view)
                XCTAssertNil(view.tooltip?.shownText, name)
                XCTAssertNil(view.pendingTooltip, name)
            }
        }
    }

    /// A capture hides the cards, and a take keeps them off the screen.
    func testATooltipLeavesWithTheCardAndDoesNotComeBackWithIt() throws {
        try withRealCard { card, view, _ in
            try rest(on: .topRight, of: view)
            let tooltip = try XCTUnwrap(view.tooltip)
            card.hideWindow()
            XCTAssertFalse(tooltip.isVisible)
            card.showWindow()
            XCTAssertTrue(card.isOnScreen)
            XCTAssertFalse(tooltip.isVisible)

            view.mouseExited(with: NSEvent())
            view.mouseEntered(with: NSEvent())
            try rest(on: .topRight, of: view)
            card.holdOffScreen()
            XCTAssertFalse(tooltip.isVisible)
            card.releaseOffScreenHold()

            let rect = view.buttonRect(in: .bottomLeft)
            try move(to: NSPoint(x: rect.midX, y: rect.midY), in: view)
            let late = try XCTUnwrap(view.pendingTooltip)
            card.dismiss()
            late.perform()
            XCTAssertFalse(tooltip.isVisible, "the card is gone")
        }
    }

    /// It would be in the picture: a take can't leave out a window that
    /// wasn't there when it began.
    func testNoTooltipOpensWhileMacshotCapturesOrRecords() throws {
        try withRealCard { _, view, _ in
            let mayAppear = FloatingHintPanel.mayAppear
            defer { FloatingHintPanel.mayAppear = mayAppear }
            FloatingHintPanel.mayAppear = { false }
            try rest(on: .topRight, of: view)
            XCTAssertNil(view.tooltip?.shownText)
            FloatingHintPanel.mayAppear = { true }
            try move(to: NSPoint(x: 24, y: view.bounds.midY), in: view)
            try rest(on: .topRight, of: view)
            XCTAssertNotNil(view.tooltip?.shownText)
        }
    }

    /// The app the user works in keeps the keyboard and gets every click.
    func testATooltipIsOnlyToBeSeen() {
        let panel = FloatingHintPanel()
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.hidesOnDeactivate)
    }

    // MARK: - Where it goes

    private let visible = NSRect(x: 0, y: 0, width: 1440, height: 860)
    private let cardFrame = NSRect(x: 1184, y: 16, width: 240, height: 160)

    private func button(_ corner: FloatingThumbnailCorner, side: CGFloat = 28, pad: CGFloat = 10,
                        of card: NSRect) -> NSRect {
        NSRect(x: corner.isLeft ? card.minX + pad : card.maxX - pad - side,
               y: corner.isTop ? card.maxY - pad - side : card.minY + pad, width: side, height: side)
    }

    func testATooltipGoesNextToItsButton() {
        let size = NSSize(width: 90, height: 22)
        for corner in [FloatingThumbnailCorner.topLeft, .topRight, .bottomLeft, .bottomRight] {
            let button = button(corner, of: cardFrame)
            let hint = FloatingHintPlacement.frame(size: size, button: button, card: cardFrame, visible: visible)
            XCTAssertTrue(cardFrame.contains(hint), "\(corner)")
            XCTAssertEqual(hint.midY, button.midY)
            XCTAssertEqual(corner.isLeft ? hint.minX - button.maxX : button.minX - hint.maxX, 6)
        }
    }

    /// A small card, or a long word in another language.
    func testATooltipThatDoesNotFitOnTheCardGoesOutsideAndStaysOnTheScreen() {
        let size = NSSize(width: 120, height: 22)
        let small = NSRect(x: 1304, y: 400, width: 120, height: 80)
        func hint(_ corner: FloatingThumbnailCorner, _ card: NSRect) -> NSRect {
            FloatingHintPlacement.frame(size: size, button: button(corner, side: 18, pad: 5, of: card),
                                        card: card, visible: visible)
        }
        XCTAssertGreaterThan(hint(.topLeft, small).minY, small.maxY)
        XCTAssertLessThan(hint(.bottomLeft, small).maxY, small.minY)
        // The lowest card of the stack has no room below, one at the top none above.
        let lowest = small.offsetBy(dx: 0, dy: 16 - small.minY)
        XCTAssertGreaterThan(hint(.bottomLeft, lowest).minY, lowest.maxY)
        let highest = small.offsetBy(dx: 0, dy: 844 - small.maxY)
        XCTAssertLessThan(hint(.topRight, highest).maxY, highest.minY)
        for corner in [FloatingThumbnailCorner.topLeft, .topRight, .bottomLeft, .bottomRight] {
            for card in [small, lowest, highest, small.offsetBy(dx: -1304, dy: 0)] {
                XCTAssertTrue(visible.contains(hint(corner, card)), "\(corner) \(card)")
            }
        }
    }

    /// A card can slide in under a pointer that doesn't move. Its buttons
    /// aren't drawn then.
    func testAButtonThatIsNotShownCanNotBeClicked() throws {
        let view = card()
        view.mouseExited(with: NSEvent())
        view.onClose = { XCTFail("the button isn't there") }
        view.onBodyClick = { XCTFail("nor does the card react") }
        let rect = view.buttonRect(in: .topLeft)
        try click(view, at: NSPoint(x: rect.midX, y: rect.midY))
    }
}
