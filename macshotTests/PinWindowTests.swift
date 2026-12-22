import Cocoa
import XCTest

/// A pin under the pointer: dragging, resizing, zooming, its controls and its
/// menu. The pins are in real windows, on a display that isn't there, so none
/// of them shows up while the tests run.
@MainActor
final class PinWindowTests: XCTestCase {
    static let display = NSRect(x: 40_000, y: 40_000, width: 1440, height: 800)

    /// A pin in the middle of that display, at full size.
    static func withPin(_ image: NSImage = ImageProbe.quadrantImage(width: 400, height: 200),
                        _ body: (PinWindowController) throws -> Void) throws {
        let displays = PinWindowController.displays
        PinWindowController.displays = { [display] }
        defer { PinWindowController.displays = displays }
        let pin = PinWindowController(image: image)
        defer { pin.close() }
        pin.move(to: NSPoint(x: display.midX - 200, y: display.midY - 100))
        pin.show()
        try body(pin)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, on pin: PinWindowController) throws -> NSEvent {
        let window = try XCTUnwrap(pin.window)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: window.convertPoint(fromScreen: point), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func drag(_ pin: PinWindowController, from start: NSPoint, by offset: NSPoint) throws {
        pin.view.mouseDown(with: try mouse(.leftMouseDown, start, on: pin))
        for step in 1...4 {
            let point = NSPoint(x: start.x + offset.x * CGFloat(step) / 4, y: start.y + offset.y * CGFloat(step) / 4)
            pin.view.mouseDragged(with: try mouse(.leftMouseDragged, point, on: pin))
        }
        pin.view.mouseUp(with: try mouse(.leftMouseUp, NSPoint(x: start.x + offset.x, y: start.y + offset.y), on: pin))
    }

    private func middle(of pin: PinWindowController) -> NSPoint {
        NSPoint(x: pin.geometry.contentFrame.midX, y: pin.geometry.contentFrame.midY)
    }

    // MARK: - Keyboard and first click

    func testAPinNeverTakesTheKeyboardAndTheFirstClickCounts() throws {
        try Self.withPin { pin in
            let window = try XCTUnwrap(pin.window)
            XCTAssertFalse(window.canBecomeKey)
            XCTAssertFalse(window.canBecomeMain)
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(window.hidesOnDeactivate)
            for view in [pin.view, pin.view.closeButton, pin.view.editButton, pin.view.percentButton] as [NSView] {
                XCTAssertTrue(view.acceptsFirstMouse(for: nil), "\(view)")
            }
        }
    }

    // MARK: - Dragging

    func testAPinFollowsThePointer() throws {
        try Self.withPin { pin in
            let start = pin.geometry
            try drag(pin, from: middle(of: pin), by: NSPoint(x: 120, y: -33))
            XCTAssertEqual(pin.window?.frame, start.windowFrame.offsetBy(dx: 120, dy: -33))
            XCTAssertEqual(pin.home, pin.geometry)
        }
    }

    /// Pins are below the menu bar, so a capture of it can't open where it
    /// was taken.
    func testACaptureOfTheMenuBarOpensWhereItCanBeReached() throws {
        guard let screen = NSScreen.screens.first, screen.visibleFrame.maxY < screen.frame.maxY else { throw XCTSkip("no menu bar") }
        let bar = NSRect(x: screen.frame.minX, y: screen.visibleFrame.maxY, width: 600, height: screen.frame.maxY - screen.visibleFrame.maxY)
        try withDefaults([PinPlacement.userDefaultsKey: PinPlacement.captureLocation.rawValue]) {
            let pin = PinWindowController(image: ImageProbe.solidImage(width: 600, height: Int(bar.height)), source: PinSource(rect: bar))
            defer { pin.close() }
            XCTAssertEqual(try XCTUnwrap(pin.window).frame, bar.offsetBy(dx: 0, dy: -bar.height))
        }
    }

    func testAPinCanNotBeDraggedAway() throws {
        try Self.withPin { pin in
            for offset in [NSPoint(x: 9000, y: 0), NSPoint(x: -20_000, y: 0), NSPoint(x: 0, y: 9000), NSPoint(x: 0, y: -20_000)] {
                try drag(pin, from: middle(of: pin), by: offset)
                let part = Self.display.intersection(try XCTUnwrap(pin.window).frame)
                XCTAssertGreaterThanOrEqual(part.width, PinGeometry.reach)
                XCTAssertGreaterThanOrEqual(part.height, PinGeometry.reach)
            }
        }
    }

    func testTheHandClosesWhileThePinIsHeld() throws {
        try Self.withPin { pin in
            pin.view.mouseMoved(with: try mouse(.mouseMoved, middle(of: pin), on: pin))
            XCTAssertEqual(NSCursor.current, .openHand)
            pin.view.mouseDown(with: try mouse(.leftMouseDown, middle(of: pin), on: pin))
            XCTAssertEqual(NSCursor.current, .closedHand)
            let point = NSPoint(x: middle(of: pin).x + 60, y: middle(of: pin).y)
            pin.view.mouseDragged(with: try mouse(.leftMouseDragged, point, on: pin))
            XCTAssertEqual(NSCursor.current, .closedHand)
            pin.view.mouseUp(with: try mouse(.leftMouseUp, point, on: pin))
            XCTAssertEqual(NSCursor.current, .openHand)
            pin.view.mouseExited(with: NSEvent())
            XCTAssertEqual(NSCursor.current, .arrow)
        }
    }

    func testTheEdgesShowThatTheyCanBePulled() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("no public cursor for it") }
        try Self.withPin { pin in
            let box = pin.geometry.contentFrame
            for (x, y, position) in [(box.minX + 2, box.midY, NSCursor.FrameResizePosition.left), (box.maxX - 2, box.minY + 2, .bottomRight),
                                     (box.midX, box.maxY - 2, .top)] {
                pin.view.mouseMoved(with: try mouse(.mouseMoved, NSPoint(x: x, y: y), on: pin))
                XCTAssertEqual(NSCursor.current, .frameResize(position: position, directions: .all))
            }
        }
    }

    // MARK: - Resizing

    func testPullingAnEdgeResizesThePinAndSaysHowLargeItIs() throws {
        try withDefaults(["resolutionUnitIsPoints": true]) {
            try Self.withPin { pin in
                let box = pin.geometry.contentFrame
                try drag(pin, from: NSPoint(x: box.maxX - 2, y: box.minY + 2), by: NSPoint(x: 100, y: -50))
                XCTAssertEqual(pin.geometry.contentFrame, NSRect(x: box.minX, y: box.minY - 50, width: 500, height: 250))
                XCTAssertEqual(pin.window?.frame, pin.geometry.windowFrame)
                XCTAssertEqual(pin.hint.shownText, "500 × 250 · 125%")
                XCTAssertTrue(Self.display.contains(pin.hint.frame))
                XCTAssertNotNil(pin.hint.hiding, "it leaves by itself")
            }
        }
    }

    func testTheSizeIsInPixelsWhereTheSelectionIs() throws {
        try withDefaults(["resolutionUnitIsPoints": nil]) {
            try Self.withPin { pin in
                let pixels = try XCTUnwrap(pin.window).backingScaleFactor
                pin.showActualSize()
                XCTAssertEqual(pin.hint.shownText, "\(Int(400 * pixels)) × \(Int(200 * pixels)) · 100%")
            }
        }
    }

    func testNothingIsSaidDuringACaptureOrATake() throws {
        let mayAppear = FloatingHintPanel.mayAppear
        FloatingHintPanel.mayAppear = { false }
        defer { FloatingHintPanel.mayAppear = mayAppear }
        try Self.withPin { pin in
            pin.zoom(by: 1.5, around: middle(of: pin))
            XCTAssertNil(pin.hint.shownText)
        }
    }

    // MARK: - Scrolling

    private func scroll(_ delta: Double, at point: NSPoint, precise: Bool = true, momentum: Bool = false) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1,
                                          wheel1: Int32(delta), wheel2: 0, wheel3: 0))
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        event.location = CGPoint(x: point.x, y: top - point.y)
        if momentum { event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) }
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    func testScrollingZoomsAroundThePointer() throws {
        try Self.withPin { pin in
            let start = pin.geometry, pointer = NSPoint(x: start.frame.minX + 100, y: start.frame.minY + 50)
            pin.view.scrollWheel(with: try scroll(40, at: pointer))
            XCTAssertEqual(pin.geometry.scale, exp(0.2), accuracy: 0.001)
            XCTAssertEqual((pointer.x - pin.geometry.origin.x) / pin.geometry.scale, 100, accuracy: 0.01)
            XCTAssertEqual((pointer.y - pin.geometry.origin.y) / pin.geometry.scale, 50, accuracy: 0.01)
            pin.view.scrollWheel(with: try scroll(-40, at: pointer))
            XCTAssertEqual(pin.geometry.scale, 1, accuracy: 0.0001)
        }
    }

    /// They keep coming after the fingers left the trackpad.
    func testMomentumDoesNotZoom() throws {
        try Self.withPin { pin in
            let event = try scroll(40, at: middle(of: pin), momentum: true)
            XCTAssertNotEqual(event.momentumPhase, [])
            pin.view.scrollWheel(with: event)
            XCTAssertEqual(pin.geometry.scale, 1)
        }
    }

    func testAMouseWheelZoomsInSteps() throws {
        try Self.withPin { pin in
            let event = try scroll(1, at: middle(of: pin), precise: false)
            XCTAssertFalse(event.hasPreciseScrollingDeltas)
            pin.view.scrollWheel(with: event)
            XCTAssertGreaterThan(pin.geometry.scale, 1.01)
        }
    }

    // MARK: - Controls

    func testTheControlsComeWithThePointer() throws {
        try Self.withPin { pin in
            let view = pin.view, buttons = [view.closeButton, view.editButton, view.percentButton]
            func shown() -> [PinControl] {
                view.layoutSubtreeIfNeeded()
                return buttons.filter { !$0.isHidden }
            }
            XCTAssertEqual(shown(), [])
            view.mouseEntered(with: try mouse(.mouseMoved, middle(of: pin), on: pin))
            XCTAssertEqual(shown(), buttons)
            for button in buttons {
                XCTAssertTrue(view.bounds.contains(button.frame))
                pin.view.mouseMoved(with: try mouse(.mouseMoved, try XCTUnwrap(pin.window).convertPoint(
                    toScreen: NSPoint(x: button.frame.midX, y: button.frame.midY)), on: pin))
                XCTAssertEqual(NSCursor.current, .arrow)
            }
            XCTAssertEqual(view.percentButton.text, "100%")
            pin.showOnlyPicture()
            XCTAssertEqual(shown(), [], "for a capture")
            view.mouseMoved(with: try mouse(.mouseMoved, middle(of: pin), on: pin))
            XCTAssertEqual(shown(), buttons)
            view.mouseExited(with: NSEvent())
            XCTAssertEqual(shown(), [])
        }
    }

    /// The close button comes first where there is no room for all of them.
    func testASmallPinHasTheControlsThatFit() throws {
        try Self.withPin { pin in
            let view = pin.view
            view.mouseEntered(with: try mouse(.mouseMoved, middle(of: pin), on: pin))
            for (scale, count) in [(0.35, 3), (0.2, 2), (0.12, 1)] {
                pin.zoom(by: scale / pin.geometry.scale, around: middle(of: pin))
                view.layoutSubtreeIfNeeded()
                let shown = [view.closeButton, view.editButton, view.percentButton].filter { !$0.isHidden }
                XCTAssertEqual(shown.count, count, "at \(scale)")
                XCTAssertTrue(shown.allSatisfy { view.bounds.contains($0.frame) })
            }
        }
    }

    /// Half off the display, its controls would be out there with the corner.
    func testTheControlsStayOnTheDisplay() throws {
        try Self.withPin { pin in
            try drag(pin, from: middle(of: pin), by: NSPoint(x: 700, y: 350))
            pin.view.layoutSubtreeIfNeeded()
            let window = try XCTUnwrap(pin.window)
            for button in [pin.view.closeButton, pin.view.editButton] {
                XCTAssertFalse(button.isHidden)
                XCTAssertTrue(Self.display.contains(window.convertToScreen(button.frame)), "\(window.convertToScreen(button.frame))")
            }
        }
    }

    // MARK: - Options

    private func picture(of pin: PinWindowController) throws -> NSBitmapImageRep {
        let view = pin.view
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testOpacityFadesThePinAndNotItsPicture() throws {
        let image = ImageProbe.solidImage(width: 400, height: 200)
        try Self.withPin(image) { pin in
            for opacity in PinOptions.opacities {
                var options = pin.options
                options.opacity = opacity
                pin.setOptions(options)
                let rep = try picture(of: pin)
                XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)).alphaComponent, opacity, accuracy: 0.01)
            }
            XCTAssertTrue(pin.image === image, "Copy, Save and Edit use this")
            XCTAssertEqual(pin.window?.alphaValue, 1, "its controls can always be seen")
        }
    }

    func testALockedPinLetsClicksThrough() throws {
        try Self.withPin { pin in
            XCTAssertEqual(pin.window?.ignoresMouseEvents, false)
            pin.setOptions(PinOptions(isLocked: true))
            XCTAssertEqual(pin.window?.ignoresMouseEvents, true)
            pin.setOptions(PinOptions())
            XCTAssertEqual(pin.window?.ignoresMouseEvents, false)
        }
    }

    /// The window server decides, whatever AppKit says: on macOS 27 a window
    /// that was hidden and shown again can't be hidden a second time.
    func testAPinCanBeHiddenFromOtherAppsMoreThanOnce() throws {
        try Self.withPin { pin in
            let place = pin.geometry
            for hidden in [true, false, true, false, true] {
                pin.setOptions(PinOptions(opacity: 0.8, isLocked: true, isHiddenFromCaptures: hidden))
                pin.show()
                CATransaction.flush()
                let isShared = try XCTUnwrap(WindowServerProbe.isShared(pin.windowID))
                XCTAssertEqual(isShared, !hidden)
                XCTAssertEqual(pin.window?.ignoresMouseEvents, true)
                XCTAssertEqual(pin.window?.frame, place.windowFrame)
                XCTAssertTrue(pin.view.window === pin.window)
            }
        }
    }

    // MARK: - Menu

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.items.first { $0.title == title })
        XCTAssertTrue(item.isEnabled)
        _ = try XCTUnwrap(item.target as? NSObject).perform(try XCTUnwrap(item.action), with: item)
    }

    func testTheMenu() throws {
        try Self.withPin { pin in
            var menu = pin.makeMenu()
            XCTAssertEqual(menu.items.map(\.title), [
                "Copy", "Save", "Save As...", "Open in Editor", "", "Actual Size", "Opacity", "Lock (click-through)",
                "Hide from Screenshots and Recordings", "", "Close",
            ])
            let levels = try XCTUnwrap(menu.items[6].submenu)
            XCTAssertEqual(levels.items.map(\.title), ["100%", "80%", "60%", "40%"])
            XCTAssertEqual(levels.items.map(\.state), [.on, .off, .off, .off])
            XCTAssertFalse(menu.items[5].isEnabled, "it has its actual size")

            try choose("60%", in: levels)
            XCTAssertEqual(pin.view.opacity, 0.6)
            try choose("Hide from Screenshots and Recordings", in: menu)
            pin.zoom(by: 1.3, around: middle(of: pin))
            menu = pin.makeMenu()
            XCTAssertEqual(menu.items[6].submenu?.items.map(\.state), [.off, .off, .on, .off])
            XCTAssertEqual(menu.items[8].state, .on)
            try choose("Actual Size", in: menu)
            XCTAssertEqual(pin.geometry.scale, 1)
            try choose("Hide from Screenshots and Recordings", in: menu)
            XCTAssertFalse(pin.options.isHiddenFromCaptures)
            try choose("Close", in: menu)
            XCTAssertNil(pin.window)
        }
    }

    func testLockingAPinSaysHowToFreeIt() throws {
        for (hidden, words) in [(false, "the macshot menu"), (true, "open macshot again")] {
            try withDefaults(["hideMenuBarIcon": hidden]) {
                try Self.withPin { pin in
                    pin.view.mouseEntered(with: try mouse(.mouseMoved, middle(of: pin), on: pin))
                    try choose("Lock (click-through)", in: pin.makeMenu())
                    XCTAssertTrue(pin.options.isLocked)
                    XCTAssertFalse(pin.view.isHovering, "nothing tells the pin when the pointer leaves it now")
                    let text = try XCTUnwrap(pin.hint.shownText)
                    XCTAssertTrue(text.contains("Unlock All Pins") && text.contains(words), text)
                    XCTAssertTrue(pin.hint.ignoresMouseEvents)
                }
            }
        }
    }
}

extension PinWindowController {
    /// Takes hold of it in the middle and moves its lower left corner there.
    func move(to origin: NSPoint) {
        beginDrag([], at: geometry.origin)
        drag(to: origin)
        endDrag()
    }
}
