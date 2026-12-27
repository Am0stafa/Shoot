import Carbon
import Cocoa
import XCTest

/// Only one scroll capture runs at a time, and whichever way it ends, nothing of
/// it stays on the screen or keeps a key, the pointer or a scroll event.
@MainActor
final class ScrollCaptureOverlayTests: XCTestCase {

    /// Stands in for the keys and events of the Mac the tests run on.
    private final class Keyboard {
        var bound: [Int: (keyCode: UInt32, modifiers: UInt32, press: () -> Void)] = [:]
        var watched: [Int: (NSEvent) -> Bool] = [:]
        var escapes: [Int: () -> Void] = [:]
        var pointerHolds = 0
        var heldArea = CGRect.null
        var refusesEscape = false
        private var last = 0

        /// Everything taken and not given back.
        var taken: Int { bound.count + watched.count + escapes.count + pointerHolds }

        var sources: ScrollCaptureControls.Sources {
            ScrollCaptureControls.Sources(
                bindKey: { [unowned self] keyCode, modifiers, press in
                    if refusesEscape, keyCode == UInt32(kVK_Escape) { return nil }
                    last += 1
                    bound[last] = (keyCode, modifiers, press)
                    return { [last, unowned self] in bound[last] = nil }
                },
                watchEscape: { [unowned self] press in
                    last += 1
                    escapes[last] = press
                    return { [last, unowned self] in escapes[last] = nil }
                },
                watchKeys: { [unowned self] handler in
                    last += 1
                    watched[last] = handler
                    return { [last, unowned self] in watched[last] = nil }
                },
                holdPointer: { [unowned self] in
                    pointerHolds += 1
                    heldArea = $0
                    return { [unowned self] in pointerHolds -= 1 }
                })
        }

        func press(_ keyCode: Int, _ modifiers: Int = 0) {
            bound.values.filter { $0.keyCode == UInt32(keyCode) && $0.modifiers == UInt32(modifiers) }.forEach { $0.press() }
        }
    }

    /// The parts of the app delegate that a scroll capture talks to.
    private final class App: OverlayWindowControllerDelegate {
        let scrollCapture = ScrollCaptureCoordinator()
        let mac: SimulatedPage
        private(set) var controllers: [ScrollCaptureController] = []
        private(set) var ends: [(result: ScrollCaptureCoordinator.Result?, overlay: OverlayWindowController?)] = []

        init(_ mac: SimulatedPage) {
            self.mac = mac
            scrollCapture.makeController = { [unowned self] rect, screen, _ in
                let controller = ScrollCaptureController(captureRect: rect, screen: screen, environment: mac.environment, settings: ScrollCaptureSettings())
                controllers.append(controller)
                return controller
            }
            scrollCapture.onEnd = { [unowned self] in ends.append(($0, $1)) }
        }

        func overlayDidRequestScrollCapture(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {
            _ = scrollCapture.begin(on: controller, rect: rect, screen: screen)
        }
        func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController) { scrollCapture.stop() }
        func overlayDidRequestCopyScrollCapture(_ controller: OverlayWindowController) { scrollCapture.stop(copying: true) }
        func overlayDidRequestCancelScrollCapture(_ controller: OverlayWindowController) { scrollCapture.cancel() }
        func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController) { scrollCapture.toggleAutoScroll() }
        func overlayDidRequestUndoScrollPart(_ controller: OverlayWindowController) { scrollCapture.undoLastPart() }
        func overlayDidInterruptScrollCapture(_ controller: OverlayWindowController) { scrollCapture.interrupt() }

        /// What went out of the overlay itself: its picture is the page before it was scrolled.
        private(set) var outputs: [String] = []

        func overlayDidCancel(_ controller: OverlayWindowController) { outputs.append("cancel") }
        func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?, annotationData: CaptureAnnotationData?) {
            outputs.append("confirm")
        }
        func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?, source: PinSource?) {
            outputs.append("pin")
        }
        func overlayDidRequestOCR(_ controller: OverlayWindowController, result: OCRScanResult, image: NSImage?) { outputs.append("ocr") }
        func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?) {
            outputs.append("upload")
        }
        func overlayDidRequestStartRecording(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
        func overlayDidRequestStopRecording(_ controller: OverlayWindowController) {}
        func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController) {}
        func overlayDidRequestInputMonitoringPermission(_ controller: OverlayWindowController) {}
        func overlayDidBeginSelection(_ controller: OverlayWindowController) {}
        func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
        func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
        func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect) {}
        func overlayCrossScreenImage(_ controller: OverlayWindowController) -> NSImage? { nil }
        func overlayDidChangeSnapMode(_ controller: OverlayWindowController) {}
    }

    private var keyboard: Keyboard!
    private var app: App!
    private var overlays: [OverlayWindowController] = []
    private let page = ScrollPage(width: 160, viewport: 140, length: 600)

    override func setUp() async throws {
        _ = NSApplication.shared
        keyboard = Keyboard()
        app = App(try SimulatedPage(page))
        for _ in 0..<2 {
            let overlay = OverlayWindowController(screen: app.mac.screen)  // never put on screen
            overlay.overlayDelegate = app
            let view = try XCTUnwrap(OverlayProbe.view(of: overlay))
            view.scrollCaptureSources = keyboard.sources
            view.applySelection(app.mac.captureRect.offsetBy(dx: -app.mac.screen.frame.minX, dy: -app.mac.screen.frame.minY))
            overlays.append(overlay)
        }
    }

    override func tearDown() async throws {
        app.scrollCapture.cancel()
        overlays.forEach { $0.tearDown() }
        overlays = []
    }

    private func begin(on overlay: Int = 0) -> Bool {
        app.scrollCapture.begin(on: overlays[overlay], rect: app.mac.captureRect, screen: app.mac.screen)
    }

    private func isShown(_ overlay: Int = 0) throws -> Bool {
        try XCTUnwrap(OverlayProbe.view(of: overlays[overlay])).isScrollCapturing
    }

    /// Bars and previews on the screen.
    private var panels: Int {
        NSApp.windows.filter { ($0 is ScrollCaptureHUDPanel || $0 is ScrollCapturePreviewPanel) && $0.isVisible }.count
    }

    private func waitForTheFirstFrame() async throws {
        let controller = try XCTUnwrap(app.controllers.last)
        for _ in 0..<2000 where !controller.isActive { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(controller.isActive)
    }

    /// With an overlay on each display, the second display's request is ignored
    /// and changes nothing about the first.
    func testASecondRequestIsIgnored() async throws {
        XCTAssertTrue(begin(on: 0))
        let taken = keyboard.taken, shown = panels
        XCTAssertGreaterThan(taken, 0)
        XCTAssertFalse(begin(on: 1))
        XCTAssertEqual(app.controllers.count, 1)
        XCTAssertTrue(app.scrollCapture.overlay === overlays[0])
        XCTAssertTrue(try isShown(0))
        XCTAssertFalse(try isShown(1))
        XCTAssertEqual(keyboard.taken, taken)
        XCTAssertEqual(panels, shown)

        app.scrollCapture.cancel()
        XCTAssertTrue(begin(on: 1), "the first is over")
    }

    func testEveryWayOutGivesEverythingBack() async throws {
        enum WayOut: CaseIterable { case done, escape, copy, limitOrEndOfPage, reset, tearDown, quit }
        app.mac.glide = 0
        for way in WayOut.allCases {
            app.mac.move(to: 0)
            XCTAssertTrue(begin(), "\(way)")
            try await waitForTheFirstFrame()
            let controller = try XCTUnwrap(app.controllers.last)
            app.mac.swipe(80, after: 0.1, during: 0.4)
            await app.mac.run(controller, for: 1.5)
            XCTAssertGreaterThan(keyboard.taken, 0)
            XCTAssertGreaterThan(panels, 0)
            let ends = app.ends.count
            switch way {
            case .done: overlays[0].overlayViewDidRequestStopScrollCapture()
            case .escape: keyboard.press(kVK_Escape)
            case .copy: overlays[0].overlayViewDidRequestCopyScrollCapture()
            case .limitOrEndOfPage: controller.stopSession()
            case .reset: overlays[0].dismiss()
            case .tearDown: overlays[1].tearDown(); overlays[0].dismiss()
            case .quit: app.scrollCapture.cancel()
            }
            await controller.work?.value
            XCTAssertEqual(keyboard.taken, 0, "\(way)")
            XCTAssertEqual(panels, 0, "\(way)")
            XCTAssertEqual(app.mac.watching, 0, "\(way)")
            XCTAssertFalse(app.scrollCapture.isRunning, "\(way)")
            XCTAssertFalse(try isShown(), "\(way)")
            XCTAssertEqual(app.ends.count, ends + 1, "\(way) is reported once")
            let end = try XCTUnwrap(app.ends.last)
            switch way {
            case .escape, .quit: XCTAssertNil(end.result, "\(way) discards")
            default:
                let result = try XCTUnwrap(end.result, "\(way) keeps what was captured")
                XCTAssertEqual(Int(result.image.size.height * app.mac.scale), 80 + page.viewport, "\(way)")
                XCTAssertEqual(result.copyRequested, way == .copy, "\(way)")
            }
            XCTAssertEqual(end.overlay == nil, way == .reset || way == .tearDown, "\(way)")
        }
    }

    /// The overlay goes away before there is more than the first frame.
    func testAnOverlayThatGoesAwayAtOnceLeavesNothing() async throws {
        XCTAssertTrue(begin())
        overlays[0].dismiss()
        XCTAssertEqual(app.ends.count, 1)
        XCTAssertNil(app.ends.last?.result)
        XCTAssertNil(app.ends.last?.overlay)
        XCTAssertEqual(keyboard.taken, 0)
        XCTAssertEqual(panels, 0)
        XCTAssertFalse(app.scrollCapture.isRunning)
    }

    /// Escape, ⌃⌥A and ⌃⌥Z reach macshot from the page, and only while a capture runs.
    func testKeysAreTakenFromThePageOnlyWhileACaptureRuns() async throws {
        XCTAssertEqual(keyboard.taken, 0)
        XCTAssertTrue(begin())
        XCTAssertEqual(keyboard.bound.count, 3)
        try await waitForTheFirstFrame()
        let controller = try XCTUnwrap(app.controllers.last)
        let a = try XCTUnwrap(keyboard.bound.values.first { KeyboardShortcutMatcher.currentLayoutCharacter(for: $0.keyCode) == "a" })
        XCTAssertEqual(a.modifiers, UInt32(controlKey | optionKey))
        a.press()
        XCTAssertTrue(controller.autoScrollActive)
        a.press()
        XCTAssertFalse(controller.autoScrollActive)
        keyboard.press(kVK_Escape)
        XCTAssertEqual(keyboard.taken, 0)
    }

    /// The overlay often has the keyboard still. U uploaded the first screen, F pinned it, and the
    /// scroll capture was over.
    func testTheOverlaysOwnShortcutsRest() async throws {
        XCTAssertTrue(begin())
        try await waitForTheFirstFrame()
        let view = try XCTUnwrap(OverlayProbe.view(of: overlays[0]))
        view.screenshotImage = ImageProbe.solidImage(width: 400, height: 400)
        let before = view.currentTool
        for letter in "abcdefghijklmnoprstuvwxyz123" {
            let event = TestKeyEvent.keyDown(characters: String(letter), keyCode: 200)
            if !view.performKeyEquivalent(with: event) { view.keyDown(with: event) }
        }
        for (characters, keyCode) in [("s", TestKeyEvent.Code.s), ("z", TestKeyEvent.Code.z), ("v", TestKeyEvent.Code.v)] {
            let event = TestKeyEvent.keyDown(characters: characters, keyCode: keyCode, modifiers: .command)
            XCTAssertFalse(view.performKeyEquivalent(with: event), "⌘\(characters) is the menu's")
        }
        for keyCode in [TestKeyEvent.Code.returnKey, 48, 51, 123, 125] as [UInt16] {
            view.keyDown(with: TestKeyEvent.keyDown(characters: "\u{f700}", keyCode: keyCode))
        }
        XCTAssertEqual(app.outputs, [])
        XCTAssertEqual(view.currentTool, before)
        XCTAssertTrue(app.scrollCapture.isRunning)
        XCTAssertTrue(try isShown())
        view.keyDown(with: TestKeyEvent.keyDown(characters: "\u{1b}", keyCode: TestKeyEvent.Code.escape))
        XCTAssertFalse(app.scrollCapture.isRunning, "but Escape ends it")
    }

    /// Somebody can type in an editor on another display meanwhile.
    func testKeysForAnotherWindowOfMacshotAreItsOwn() async throws {
        XCTAssertTrue(begin())
        try await waitForTheFirstFrame()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let handler = try XCTUnwrap(keyboard.watched.values.first)
        let space = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: TestKeyEvent.Code.space))
        XCTAssertTrue(space.window === window)
        XCTAssertFalse(handler(space))
        XCTAssertFalse(app.controllers[0].autoScrollActive)
        XCTAssertTrue(handler(TestKeyEvent.keyDown(characters: " ", keyCode: TestKeyEvent.Code.space)))
        XCTAssertTrue(app.controllers[0].autoScrollActive)
    }

    /// Links and menus on the other displays react to the pointer.
    func testThePointerIsHeldOverThePageOnly() throws {
        XCTAssertTrue(begin())
        let area = app.mac.area
        XCTAssertEqual(keyboard.heldArea.minX, area.minX, accuracy: 0.5)
        XCTAssertEqual(keyboard.heldArea.minY, area.minY, accuracy: 0.5)
        XCTAssertEqual(keyboard.heldArea.size, area.size)
    }

    /// Another display's Space can change. The capture goes on for as long as its page can be seen.
    func testThePageIsKnownToBeOnTheScreen() async throws {
        XCTAssertFalse(app.scrollCapture.pageIsOnScreen, "nothing runs")
        XCTAssertTrue(begin())
        try await waitForTheFirstFrame()
        XCTAssertTrue(app.scrollCapture.pageIsOnScreen)
        app.mac.isOnAnotherSpace = true
        XCTAssertFalse(app.scrollCapture.pageIsOnScreen)
    }

    /// Another app can hold Escape for itself. It still calls the capture off.
    func testEscapeWorksWhenAnotherAppHoldsIt() throws {
        keyboard.refusesEscape = true
        XCTAssertTrue(begin())
        XCTAssertEqual(keyboard.escapes.count, 1)
        keyboard.escapes.values.first?()
        XCTAssertFalse(app.scrollCapture.isRunning)
        XCTAssertEqual(keyboard.taken, 0)
    }

    /// The bar and the preview are over the overlay: frames show what is behind it.
    func testNothingOfTheCaptureIsBehindItsOverlay() throws {
        XCTAssertTrue(begin())
        let overlay = try XCTUnwrap(OverlayProbe.view(of: overlays[0])?.window)
        let bar = try XCTUnwrap(NSApp.windows.first { $0 is ScrollCaptureHUDPanel && $0.isVisible })
        XCTAssertGreaterThan(bar.level, overlay.level)
        for window in NSApp.windows where window is ScrollCapturePreviewPanel && window.isVisible {
            XCTAssertGreaterThan(window.level, overlay.level)
            XCTAssertLessThan(window.level, bar.level, "the buttons stay clickable")
            XCTAssertEqual(window.collectionBehavior, overlay.collectionBehavior)
        }
        XCTAssertEqual(bar.collectionBehavior, overlay.collectionBehavior, "also over a full-screen window")
        for window in bar.childWindows ?? [] { XCTAssertGreaterThan(window.level, overlay.level) }
    }
}
