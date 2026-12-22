import Cocoa
import XCTest

/// Which pins are on the screen: during a capture, during a take, after Hide
/// All, and when a display goes away.
@MainActor
final class PinBoardTests: XCTestCase {

    private func withBoard(_ count: Int = 2, show: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() },
                           _ body: (PinBoard, [PinWindowController]) throws -> Void) throws {
        let displays = PinWindowController.displays
        PinWindowController.displays = { [PinWindowTests.display] }
        defer { PinWindowController.displays = displays }
        let board = PinBoard(show: show)
        for _ in 0..<count { board.add(PinWindowController(image: ImageProbe.quadrantImage(width: 300, height: 200))) }
        let pins = board.pins
        defer { pins.forEach { $0.close() } }
        try XCTSkipUnless(pins.allSatisfy(\.isOnScreen), "windows can't be shown in this environment")
        try body(board, pins)
    }

    private func hideFromCaptures(_ pin: PinWindowController, _ hidden: Bool = true) {
        var options = pin.options
        options.isHiddenFromCaptures = hidden
        pin.setOptions(options)
    }

    // MARK: - Screenshots

    func testOnlyAPinThatAsksForItLeavesTheScreenForACapture() throws {
        try withBoard { board, pins in
            hideFromCaptures(pins[0])
            XCTAssertTrue(pins[0].isOnScreen, "nothing is captured yet")
            board.captureStarts()
            XCTAssertEqual(pins.map(\.isOnScreen), [false, true])
            board.captureEnded()
            XCTAssertEqual(pins.map(\.isOnScreen), [true, true])
        }
    }

    /// The capture starts in the same moment.
    func testItLeavesTheScreenAtOnce() throws {
        try withBoard(1) { board, pins in
            hideFromCaptures(pins[0])
            CATransaction.flush()
            try XCTSkipUnless(WindowServerProbe.shows(pins[0].windowID), "windows can't be shown in this environment")
            board.captureStarts()
            CATransaction.flush()
            XCTAssertFalse(WindowServerProbe.shows(pins[0].windowID))
        }
    }

    /// A pin that is captured on purpose is captured as it is, without what
    /// lies on top of it.
    func testTheSizeAndTheControlsLeaveForACapture() throws {
        try withBoard(1) { board, pins in
            pins[0].zoom(by: 1.1, around: pins[0].geometry.origin)
            XCTAssertNotNil(pins[0].hint.shownText)
            pins[0].view.mouseEntered(with: NSEvent())
            board.captureStarts()
            XCTAssertTrue(pins[0].isOnScreen)
            XCTAssertNil(pins[0].hint.shownText)
            XCTAssertTrue(pins[0].view.closeButton.isHidden)
        }
    }

    // MARK: - Takes

    private func leftOut(_ pins: [PinWindowController], hidesPreviewsAndPins: Bool = false) -> [CGWindowID] {
        TakeWindowRole.leftOutWindows(among: pins.compactMap(\.window), hidesPreviewsAndPins: hidesPreviewsAndPins)
            .map { CGWindowID($0.windowNumber) }
    }

    /// Also one that shows pins.
    func testATakeLeavesOutThePinsThatAskForIt() throws {
        try withBoard { board, pins in
            XCTAssertEqual(leftOut(pins), [])
            hideFromCaptures(pins[1])
            XCTAssertEqual(leftOut(pins), [pins[1].windowID])
            XCTAssertEqual(leftOut(pins, hidesPreviewsAndPins: true), pins.map(\.windowID))
            board.takeStarts()
            XCTAssertEqual(pins.map(\.isOnScreen), [true, true], "the presenter keeps seeing them")
            hideFromCaptures(pins[1], false)
            XCTAssertEqual(leftOut(pins), [], "the user wants it recorded after all")
        }
    }

    /// During a take a window has to be left out before it can be seen, and
    /// this is where that happens.
    func testEveryWindowOfAPinIsShownTheSameWay() throws {
        var shown: [NSWindow] = []
        try withBoard(1, show: { shown.append($0); $0.orderFrontRegardless() }) { board, pins in
            let pin = pins[0]
            XCTAssertEqual(shown.count, 1)
            hideFromCaptures(pin)
            XCTAssertEqual(shown.count, 2)
            XCTAssertTrue(shown.last === pin.window)
            XCTAssertFalse(shown.first === pin.window, "macOS hides a window only once")
            board.captureStarts()
            board.captureEnded()
            XCTAssertEqual(shown.count, 3)
            let menu = try XCTUnwrap(board.makeMenuItem().submenu)
            try choose("Hide All", in: menu)
            XCTAssertEqual(leftOut(pins), [], "macOS can't leave out a window that isn't there")
            try choose("Show All", in: menu)
            XCTAssertEqual(shown.count, 4)
            XCTAssertEqual(leftOut(pins), [pin.windowID])
        }
    }

    // MARK: - All at once

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.items.first { $0.title == title })
        XCTAssertTrue(item.isEnabled, title)
        _ = try XCTUnwrap(item.target as? NSObject).perform(try XCTUnwrap(item.action), with: item)
    }

    /// The titles of what the menu offers right now.
    private func offers(_ item: NSMenuItem) -> [String] {
        (item.submenu?.items ?? []).filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
    }

    func testTheMenuOffersOnlyWhatDoesSomething() throws {
        try withBoard { board, pins in
            // Made once, as in the status menu, and never again.
            let item = board.makeMenuItem(), menu = try XCTUnwrap(item.submenu)
            XCTAssertEqual(offers(item), ["Hide All", "Close All"])

            pins[1].setOptions(PinOptions(isLocked: true))
            XCTAssertEqual(offers(item), ["Unlock All Pins", "Hide All", "Close All"])
            try choose("Unlock All Pins", in: menu)
            XCTAssertFalse(pins[1].options.isLocked)
            XCTAssertEqual(pins[1].window?.ignoresMouseEvents, false)
            XCTAssertEqual(offers(item), ["Hide All", "Close All"])

            try choose("Hide All", in: menu)
            XCTAssertEqual(pins.map(\.isOnScreen), [false, false])
            XCTAssertEqual(offers(item), ["Show All", "Close All"])
            board.captureStarts()
            board.captureEnded()
            XCTAssertEqual(pins.map(\.isOnScreen), [false, false], "a capture doesn't bring them back")

            board.add(PinWindowController(image: ImageProbe.solidImage()))
            XCTAssertEqual(board.pins.last?.isOnScreen, true)
            XCTAssertEqual(offers(item), ["Hide All", "Show All", "Close All"])
            try choose("Show All", in: menu)
            XCTAssertEqual(pins.map(\.isOnScreen), [true, true])

            XCTAssertTrue(item.isEnabled)
            try choose("Close All", in: menu)
            XCTAssertTrue(board.pins.isEmpty)
            XCTAssertFalse(item.isEnabled)
            XCTAssertEqual(offers(item), [])
        }
    }

    func testAPinIsForgottenWhenItCloses() throws {
        try withBoard { board, pins in
            pins[0].close()
            XCTAssertEqual(board.pins.count, 1)
            XCTAssertTrue(board.pins.first === pins[1])
        }
    }

    // MARK: - Displays

    func testAPinComesOverWhenItsDisplayGoesAndReturnsWithIt() throws {
        try withBoard(1) { _, pins in
            let pin = pins[0], other = PinWindowTests.display.offsetBy(dx: 5000, dy: 300)
            PinWindowController.displays = { [PinWindowTests.display, other] }
            pin.move(to: NSPoint(x: other.minX + 100, y: other.maxY - 250))
            let place = pin.geometry
            XCTAssertTrue(other.contains(place.frame))

            PinWindowController.displays = { [PinWindowTests.display] }
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            XCTAssertTrue(PinWindowTests.display.contains(try XCTUnwrap(pin.window).frame))

            PinWindowController.displays = { [PinWindowTests.display, other] }
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            XCTAssertEqual(pin.window?.frame, place.windowFrame)
        }
    }
}
