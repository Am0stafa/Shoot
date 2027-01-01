import Cocoa
import XCTest

/// The magnifier belongs to a capture, not to the pooled overlays it shows on,
/// and shares the keyboard and the pointer with everything else on them.
@MainActor
final class CaptureMagnifierTests: XCTestCase {

    /// Two displays side by side, the left one Retina, big enough for the
    /// toolbars to leave the middle free. Every pixel's color says where it is.
    private let left = NSRect(x: 0, y: 0, width: 800, height: 500)
    private let right = NSRect(x: 800, y: 0, width: 800, height: 500)
    private static let retinaPicture = picture(width: 1600, height: 1000)
    private static let otherPicture = picture(width: 800, height: 500)
    private let middle = NSPoint(x: 400, y: 250)
    private let area = NSRect(x: 200, y: 150, width: 400, height: 200)

    private var magnifier: CaptureMagnifier!
    private var realMagnifier: CaptureMagnifier!
    private var pasteboard: NSPasteboard!
    private var pointer = NSPoint.zero
    private var isButtonDown = false
    private var heldAtStart: NSEvent.ModifierFlags = []
    private var confirmed: [String] = []
    private var time: TimeInterval = 100

    override func setUp() async throws {
        _ = NSApplication.shared
        realMagnifier = CaptureMagnifier.shared
        pasteboard = NSPasteboard(name: .init("macshot.tests.\(UUID().uuidString)"))
        magnifier = CaptureMagnifier()
        magnifier.pointerLocation = { [unowned self] in pointer }
        // The window server puts the pointer on whole points only.
        magnifier.movePointer = { [unowned self] in pointer = NSPoint(x: $0.x.rounded(.down), y: $0.y.rounded(.up)) }
        magnifier.isMouseButtonDown = { [unowned self] in isButtonDown }
        magnifier.heldModifiers = { [unowned self] in heldAtStart }
        magnifier.pasteboard = pasteboard
        magnifier.confirmCopy = { [unowned self] _, text in confirmed.append(text) }
        CaptureMagnifier.shared = magnifier
    }

    override func tearDown() async throws {
        CaptureMagnifier.shared = realMagnifier
        pasteboard.releaseGlobally()
    }

    // MARK: - Fixtures

    private struct Display {
        let window: OverlayWindow
        let view: OverlayView
        let delegate: RecordingOverlayDelegate
    }

    /// Red and green are the low bytes of a pixel's column and row, blue the
    /// rest of both.
    private static func picture(width: Int, height: Int) -> CGImage? {
        ImageProbe.makeImage(width: width, height: height) { context in
            guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = bytes + y * context.bytesPerRow + x * 4
                    pixel[0] = UInt8(x & 0xFF)
                    pixel[1] = UInt8(y & 0xFF)
                    pixel[2] = UInt8((x >> 8) << 4 | y >> 8)
                    pixel[3] = 255
                }
            }
        }.backingCGImage
    }

    /// An overlay with its capture, in a window that is never shown.
    private func makeDisplay(_ frame: NSRect, showing picture: CGImage?) throws -> Display {
        let window = OverlayWindow(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: frame.size)
        let root = NSView(frame: view.frame)
        root.addSubview(view)
        window.contentView = root
        view.screenshotImage = NSImage(cgImage: try XCTUnwrap(picture), size: frame.size)
        let delegate = RecordingOverlayDelegate()
        view.overlayDelegate = delegate
        return Display(window: window, view: view, delegate: delegate)
    }

    private func withCapture(_ mode: MagnifierMode = .optionToggle,
                             _ body: (_ retina: Display, _ other: Display) throws -> Void) throws {
        try withDefaults([
            MagnifierMode.defaultsKey: mode.rawValue, MagnifierColorFormat.defaultsKey: nil,
            "captureSnapMode": OverlayView.SnapMode.off.rawValue, "lastUsedTool": nil,
        ]) {
            let displays = [try makeDisplay(left, showing: Self.retinaPicture),
                            try makeDisplay(right, showing: Self.otherPicture)]
            defer {
                for display in displays {
                    display.view.reset()
                    display.window.close()
                }
            }
            for display in displays { magnifier.begin(on: display.view) }
            try body(displays[0], displays[1])
        }
    }

    // MARK: - Input

    private func modifiers(_ flags: NSEvent.ModifierFlags) {
        time += 0.05
        let event = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)
        XCTAssertNotNil(event.flatMap(magnifier.handle), "modifier keys always reach the overlay")
    }

    private func tap(_ key: NSEvent.ModifierFlags) {
        modifiers(key)
        modifiers([])
    }

    private enum Arrow: UInt16 { case left = 123, right, down, up }

    /// Whether the magnifier took the key.
    @discardableResult
    private func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [],
                       in window: NSWindow? = nil) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        return magnifier.handle(event) == nil
    }

    @discardableResult
    private func press(_ arrow: Arrow, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        try press("\u{F700}", arrow.rawValue, modifiers.union([.numericPad, .function]))
    }

    private func pressEscape() throws -> Bool { try press("\u{1b}", TestKeyEvent.Code.escape) }
    private func pressC() throws -> Bool { try press("c", TestKeyEvent.Code.c) }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in display: Display) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: time,
            windowNumber: display.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// The pixel C copies, read back from its color.
    private func copiedPixel() throws -> [Int] {
        pasteboard.clearContents()
        XCTAssertTrue(try pressC())
        let text = try XCTUnwrap(pasteboard.string(forType: .string))
        XCTAssertEqual(confirmed.last, text)
        let value = try XCTUnwrap(Int(text.dropFirst(), radix: 16), text)
        return [value >> 16 | (value >> 4 & 0xF) << 8, value >> 8 & 0xFF | (value & 0xF) << 8]
    }

    // MARK: - Opening

    func testOneTapOpensItOnceHoweverManyDisplaysThereAre() throws {
        try withCapture { retina, other in
            pointer = middle
            tap(.option)
            XCTAssertTrue(magnifier.isShowing(on: retina.view))
            XCTAssertFalse(magnifier.isShowing(on: other.view))

            pointer = NSPoint(x: 1200, y: 250)
            other.view.mouseMoved(with: try mouse(.mouseMoved, at: middle, in: other))
            XCTAssertTrue(magnifier.isShowing(on: other.view), "it follows the pointer")
            XCTAssertFalse(magnifier.isShowing(on: retina.view))

            tap(.option)
            XCTAssertFalse(magnifier.isShowing(on: other.view))
        }
    }

    func testOptionHeldForSomethingElseDoesNotOpenIt() throws {
        try withCapture { retina, _ in
            pointer = middle

            modifiers(.option)
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "not on the way down")
            XCTAssertFalse(try press("a", TestKeyEvent.Code.a, .option))
            modifiers([])
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "⌥ and a key")

            modifiers(.option)
            _ = magnifier.handle(try mouse(.leftMouseDown, at: pointer, in: retina))
            modifiers([])
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "⌥, then a drag")

            isButtonDown = true
            tap(.option)
            isButtonDown = false
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "⌥ during a drag")

            retina.view.rightMouseDown(with: try mouse(.rightMouseDown, at: pointer, in: retina))
            tap(.option)
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "⌥ while the selection follows the pointer")
        }
        try withCapture { retina, _ in
            pointer = middle
            retina.view.applySelection(area)
            XCTAssertTrue(retina.view.startKeyboardMoveSelection())
            tap(.option)
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "⌥ while the Move key is held")
        }
        heldAtStart = [.option, .command]
        try withCapture { retina, _ in
            pointer = middle
            modifiers(.option)
            modifiers([])
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "letting go of the capture's own hotkey")
            tap(.option)
            XCTAssertTrue(magnifier.isShowing(on: retina.view))
        }
    }

    func testItMakesRoomForEverythingElseThatNeedsThePointer() throws {
        try withCapture(.always) { retina, _ in
            pointer = middle
            magnifier.refresh()
            XCTAssertTrue(magnifier.isShowing(on: retina.view))

            retina.view.isRecording = true  // the live screen shows, not the capture
            magnifier.refresh()
            XCTAssertFalse(magnifier.isShowing(on: retina.view))
            retina.view.isRecording = false

            retina.view.applySelection(area)
            retina.view.currentTool = .text
            retina.view.mouseDown(with: try mouse(.leftMouseDown, at: pointer, in: retina))
            retina.view.mouseUp(with: try mouse(.leftMouseUp, at: pointer, in: retina))
            XCTAssertNotNil(retina.view.textEditView)
            magnifier.refresh()
            XCTAssertFalse(magnifier.isShowing(on: retina.view))
            XCTAssertFalse(try pressC(), "C is a letter of the label")
        }
    }

    // MARK: - Pixels

    func testItReadsThePixelThePointerIsOn() throws {
        try withCapture(.always) { _, _ in
            // The pointer's y is the pixel's upper edge, so the top row of a
            // display is at its frame's maxY and the bottom one at 1.
            for (point, pixel) in [
                (NSPoint(x: 0, y: 500), [0, 0]), (NSPoint(x: 799.5, y: 0.5), [1599, 999]),
                (NSPoint(x: 300, y: 200), [600, 600]), (NSPoint(x: 300.5, y: 199.5), [601, 601]),
                (NSPoint(x: 800, y: 500), [0, 0]), (NSPoint(x: 1599, y: 1), [799, 499]),
                (NSPoint(x: 1100, y: 200), [300, 300]),
            ] {
                pointer = point
                XCTAssertEqual(try copiedPixel(), pixel, "\(point)")
            }
        }
    }

    /// Each press is one pixel of the capture, also where the pointer can only
    /// stop at every second one.
    func testArrowsMoveOnePixelAtATime() throws {
        try withCapture { _, _ in
            pointer = NSPoint(x: 300, y: 200)
            tap(.option)
            XCTAssertTrue(try press(.right))
            XCTAssertEqual(try copiedPixel(), [601, 600])
            XCTAssertEqual(pointer, NSPoint(x: 300, y: 200))
            XCTAssertTrue(try press(.right))
            XCTAssertEqual(try copiedPixel(), [602, 600])
            XCTAssertEqual(pointer, NSPoint(x: 301, y: 200))
            XCTAssertTrue(try press(.up))
            XCTAssertEqual(try copiedPixel(), [602, 599])
            XCTAssertEqual(pointer, NSPoint(x: 301, y: 201))
            XCTAssertTrue(try press(.down, .shift))
            XCTAssertEqual(try copiedPixel(), [602, 609])
            XCTAssertTrue(try press(.left, .shift))
            XCTAssertEqual(try copiedPixel(), [592, 609])

            pointer.x += 3  // the mouse takes over
            XCTAssertEqual(try copiedPixel(), [598, 608])

            pointer = NSPoint(x: 1599, y: 1)
            XCTAssertTrue(try press(.right))
            XCTAssertTrue(try press(.down))
            XCTAssertEqual(try copiedPixel(), [799, 499], "no farther than the picture")
        }
    }

    func testAClickStartsAtThePixelTheArrowsPicked() throws {
        try withCapture { retina, _ in
            pointer = NSPoint(x: 300, y: 200)
            tap(.option)
            let click = try mouse(.leftMouseDown, at: pointer, in: retina)
            XCTAssertTrue(magnifier.handle(click) === click)
            XCTAssertTrue(try press(.right))
            XCTAssertTrue(try press(.down))
            XCTAssertEqual(magnifier.handle(click)?.locationInWindow, NSPoint(x: 300.5, y: 199.5))
            pointer.x += 1
            XCTAssertTrue(magnifier.handle(click) === click)
        }
    }

    func testArrowsMoveASelectionThatFollowsThePointer() throws {
        try withCapture { retina, _ in
            pointer = NSPoint(x: 300, y: 200)
            tap(.option)
            retina.view.rightMouseDown(with: try mouse(.rightMouseDown, at: pointer, in: retina))
            for _ in 0..<5 { XCTAssertTrue(try press(.right)) }
            for _ in 0..<3 { XCTAssertTrue(try press(.up)) }
            XCTAssertEqual(retina.view.selectionRect, NSRect(x: 300, y: 200, width: 2.5, height: 1.5))
        }
    }

    // MARK: - Whose key it is

    func testEscapeClosesItFirstAndThenBelongsToTheOverlay() throws {
        try withCapture { retina, _ in
            pointer = middle
            XCTAssertFalse(try pressEscape())
            tap(.option)
            XCTAssertTrue(try pressEscape())
            XCTAssertFalse(magnifier.isShowing(on: retina.view))
            XCTAssertFalse(try pressEscape())

            tap(.option)
            retina.view.rightMouseDown(with: try mouse(.rightMouseDown, at: pointer, in: retina))
            XCTAssertFalse(try pressEscape(), "it takes back the selection that follows the pointer")
        }
        try withCapture { retina, _ in
            pointer = middle
            retina.view.applySelection(area)
            tap(.option)
            XCTAssertTrue(magnifier.isShowing(on: retina.view))
            retina.view.redactions.redactor = { _, _ in nil }
            retina.view.performAutoRedact()
            XCTAssertFalse(try pressEscape(), "it ends the search, and the output that waits for it")
        }
        try withCapture(.always) { _, _ in
            pointer = middle
            XCTAssertFalse(try pressEscape(), "nothing to close")
        }
    }

    func testArrowsStayWithAnExistingSelection() throws {
        try withCapture(.always) { retina, _ in
            pointer = middle
            XCTAssertTrue(try press(.right), "nothing is selected yet")
            retina.view.applySelection(area)
            XCTAssertFalse(try press(.right))
        }
        try withCapture { retina, _ in
            pointer = middle
            tap(.option)
            retina.view.applySelection(area)
            XCTAssertTrue(try press(.right), "opened by hand, to aim with")
            XCTAssertFalse(try press(.right, .command))

            let line = Annotation(tool: .line, startPoint: NSPoint(x: 250, y: 200), endPoint: NSPoint(x: 350, y: 260),
                                  color: .red, strokeWidth: 3)
            retina.view.setAnnotations([line])
            retina.view.selectAnnotations([line])
            XCTAssertTrue(retina.view.hasSelectedAnnotations)
            XCTAssertFalse(try press(.right), "they nudge the selected line")
        }
    }

    func testAToolTheUserGaveCWinsOnceThereIsASelection() throws {
        let original = ToolShortcutManager.key(for: .pencil)
        defer { ToolShortcutManager.setKey(original, for: .pencil) }
        for mode in [MagnifierMode.always, .optionToggle] {
            try withCapture(mode) { retina, _ in
                pointer = middle
                if mode == .optionToggle { tap(.option) }
                ToolShortcutManager.setKey("c", for: .pencil)
                XCTAssertTrue(try pressC(), "no tool can be picked before there is a selection")
                retina.view.applySelection(area)
                XCTAssertFalse(try pressC())
                retina.view.currentTool = .arrow
                retina.view.keyDown(with: TestKeyEvent.keyDown(characters: "c", keyCode: TestKeyEvent.Code.c))
                XCTAssertEqual(retina.view.currentTool, .pencil)
                ToolShortcutManager.setKey(original, for: .pencil)
                XCTAssertTrue(try pressC())
            }
        }
    }

    func testKeysTypedInAnotherWindowAreLeftAlone() throws {
        try withCapture(.always) { retina, _ in
            pointer = middle
            let savePanel = NSWindow(contentRect: left, styleMask: [.titled], backing: .buffered, defer: false)
            savePanel.isReleasedWhenClosed = false
            defer { savePanel.close() }
            XCTAssertFalse(try press("c", TestKeyEvent.Code.c, in: savePanel))
            XCTAssertFalse(try press("\u{F700}", Arrow.left.rawValue, in: savePanel))
            XCTAssertTrue(try press("c", TestKeyEvent.Code.c, in: retina.window))
        }
    }

    /// Overlays are pooled: the next capture shows the same ones again.
    func testAPooledOverlayTakesNoKeys() throws {
        try withDefaults([MagnifierMode.defaultsKey: MagnifierMode.always.rawValue]) {
            let screen = try XCTUnwrap(NSScreen.main)
            let picture = try XCTUnwrap(ImageProbe.solidImage(width: 40, height: 30).backingCGImage)
            pointer = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
            for finish in [OverlayWindowController.dismiss, OverlayWindowController.tearDown] {
                let controller = OverlayWindowController(screen: screen)
                defer { controller.tearDown() }
                controller.setScreenshot(picture)
                let window = try XCTUnwrap(NSApp.windows.first { $0.windowNumber == Int(controller.windowNumber) })
                let view = try XCTUnwrap(window.contentView?.subviews.first { $0 is OverlayView } as? OverlayView)
                XCTAssertFalse(try pressC(), "not on screen yet")

                magnifier.begin(on: view)  // as `showOverlay()` does
                XCTAssertTrue(magnifier.isListening)
                XCTAssertTrue(magnifier.isShowing(on: view))
                XCTAssertTrue(try pressC())

                finish(controller)()
                XCTAssertFalse(magnifier.isListening)
                XCTAssertFalse(magnifier.isShowing(on: view))
                XCTAssertFalse(try pressC())
                XCTAssertFalse(try press(.right))
                XCTAssertFalse(try pressEscape())
            }
        }
    }

    // MARK: - Copying

    func testCopyingAColorEndsACaptureOnlyWithNothingSelected() throws {
        try withCapture { retina, other in
            other.view.applySelection(area)
            pointer = NSPoint(x: 300, y: 200)
            tap(.option)
            XCTAssertEqual(try copiedPixel(), [600, 600])
            XCTAssertEqual([retina, other].map(\.delegate.cancels), [0, 0], "the other display has a selection")
            XCTAssertFalse(magnifier.isShowing(on: retina.view), "done with it")
        }
        try withCapture { retina, _ in
            pointer = NSPoint(x: 300, y: 200)
            tap(.option)
            XCTAssertEqual(try copiedPixel(), [600, 600])
            XCTAssertEqual(retina.delegate.cancels, 1)
        }
        try withCapture(.always) { retina, _ in
            pointer = NSPoint(x: 300, y: 200)
            retina.view.applySelection(area)
            XCTAssertEqual(try copiedPixel(), [600, 600])
            XCTAssertEqual(retina.delegate.cancels, 0)
            XCTAssertTrue(magnifier.isShowing(on: retina.view))
        }
    }

    func testShiftOnItsOwnChangesTheFormat() throws {
        try withCapture { _, _ in
            pointer = NSPoint(x: 300, y: 200)
            tap(.shift)
            XCTAssertEqual(MagnifierColorFormat.current, .hexHash, "the magnifier is closed")
            tap(.option)
            modifiers(.shift)
            XCTAssertTrue(try press(.right, .shift))
            modifiers([])
            XCTAssertEqual(MagnifierColorFormat.current, .hexHash, "⇧ and an arrow")
            tap(.shift)
            XCTAssertEqual(MagnifierColorFormat.current, .rgb)
        }
    }
}
