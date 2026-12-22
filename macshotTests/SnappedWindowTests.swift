import Cocoa
import XCTest

/// The time around a window snap's own capture: waiting for it, showing it,
/// letting go of it. `WindowShadowCaptureTests` covers what comes out of it.
/// ScreenCaptureKit needs Screen Recording, so a synthetic capture stands in.
@MainActor
final class SnappedWindowTests: XCTestCase {

    private final class Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var open = false
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func release() { open = true; waiter?.resume(); waiter = nil }
    }

    private typealias Fixture = WindowShadowCaptureTests

    /// The snapped window: 38 × 26 pt, its shadow reaching 6 pt around and 12
    /// below, on a 200 × 160 pt display at 1x.
    private let frame = NSRect(x: 40, y: 30, width: 38, height: 26)
    private static let bounds = NSRect(x: 0, y: 0, width: 200, height: 160)
    /// Another app's window over the right part of the snapped one.
    private static let cover = NSRect(x: 60, y: 20, width: 60, height: 60)

    private static let red = CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    private static let green = CGColor(srgbRed: 0.1, green: 0.9, blue: 0.1, alpha: 1)

    private func makeOverlay() -> (OverlayView, RecordingOverlayDelegate) {
        let view = OverlayView()
        view.frame = Self.bounds
        view.screenshotImage = ImageProbe.makeImage(width: 200, height: 160) { context in
            context.setFillColor(Self.red)
            context.fill(Self.bounds)
            context.setFillColor(Self.green)
            context.fill(Self.cover)
        }
        let delegate = RecordingOverlayDelegate()
        view.overlayDelegate = delegate
        view.applySelection(frame)
        view.selectionIsWindowSnap = true
        view.snappedWindowID = 7
        return (view, delegate)
    }

    private func overlayGeometry(of view: OverlayView) -> SnappedWindowCompositor.Overlay {
        SnappedWindowCompositor.Overlay(
            origin: .zero, primaryHeight: 160, bounds: view.bounds, selection: view.pixelSnappedSelectionRect,
            frozenScreen: view.screenshotImage?.backingCGImage)
    }

    /// The window's own capture, prepared like the app does it.
    private func capturedWindow(in view: OverlayView, attached: [CGRect] = []) throws -> SnappedWindowCompositor.Window {
        let capture = ScreenCaptureManager.WindowCapture(
            image: try Fixture.isolatedCapture(),
            frame: CGRect(x: 40, y: 104, width: 38, height: 26),  // CG: 160 - 30 - 26
            shadowInsets: Fixture.insets, scale: 1)
        return SnappedWindowCompositor.window(from: capture, attached: attached, in: overlayGeometry(of: view))
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1)!
    }

    private func assertColor(_ image: NSImage?, _ point: NSPoint, _ expected: CGColor,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let color = try XCTUnwrap(ImageProbe.pixelColor(try XCTUnwrap(image), x: Int(point.x), y: 159 - Int(point.y)))
        let parts = try XCTUnwrap(expected.components)
        XCTAssertEqual(color.redComponent, parts[0], accuracy: 0.03, "red", file: file, line: line)
        XCTAssertEqual(color.greenComponent, parts[1], accuracy: 0.03, "green", file: file, line: line)
        XCTAssertEqual(color.blueComponent, parts[2], accuracy: 0.03, "blue", file: file, line: line)
    }

    // MARK: - Waiting

    func testACaptureThatNeverAnswersLeavesTheFrozenScreen() async throws {
        let (view, _) = makeOverlay()
        let late = try capturedWindow(in: view)
        let gate = Gate()
        let finished = expectation(description: "the overlay goes on without it")
        view.waitForSnappedWindow(atMost: 0.05, from: { await gate.wait(); return late }) { finished.fulfill() }
        XCTAssertTrue(view.isCapturingSnappedWindow)
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertFalse(view.isCapturingSnappedWindow, "the overlay takes input again")
        XCTAssertFalse(view.exportsSnappedWindow)
        XCTAssertEqual(try XCTUnwrap(view.captureSelectedRegion()).size, frame.size, "the crop of the frozen screen")

        gate.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(view.snappedWindowImage, "an answer after the deadline must not swap the image being edited")
    }

    func testAFailedCaptureLeavesTheFrozenScreen() async throws {
        let (view, _) = makeOverlay()
        let finished = expectation(description: "finished")
        view.waitForSnappedWindow(atMost: 5, from: { nil }) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertFalse(view.isCapturingSnappedWindow)
        XCTAssertEqual(try XCTUnwrap(view.captureSelectedRegion()).size, frame.size)
    }

    func testEscapeDuringTheCaptureEndsTheSession() async throws {
        let (view, delegate) = makeOverlay()
        let captured = try capturedWindow(in: view)
        let gate = Gate()
        view.waitForSnappedWindow(atMost: 5, from: { await gate.wait(); return captured }) {
            XCTFail("a cancelled snap must not open its toolbars or run its action")
        }
        view.keyDown(with: TestKeyEvent.keyDown(characters: "\u{1b}", keyCode: TestKeyEvent.Code.escape))
        XCTAssertEqual(delegate.cancels, 1, "Escape doesn't wait for the capture")
        view.reset()  // what the window controller does on cancel
        gate.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(view.snappedWindowImage)
    }

    // MARK: - Input during the capture

    /// Runs `input` while the capture is under way, then lets it land.
    private func finishCapture(_ view: OverlayView, after input: () -> Void) async throws {
        let captured = try capturedWindow(in: view)
        let gate = Gate()
        let finished = expectation(description: "finished")
        view.waitForSnappedWindow(atMost: 5, from: { await gate.wait(); return captured }) { finished.fulfill() }
        input()
        gate.release()
        await fulfillment(of: [finished], timeout: 5)
        for _ in 0..<5 { await Task.yield() }
    }

    func testCopyPressedDuringTheCaptureCopiesTheWindow() async throws {
        let (view, delegate) = makeOverlay()
        try await finishCapture(view) {
            XCTAssertTrue(view.performKeyEquivalent(with: TestKeyEvent.keyDown(
                characters: "c", keyCode: TestKeyEvent.Code.c, modifiers: .command)))
            XCTAssertEqual(delegate.confirms, 0, "nothing to copy yet")
        }
        XCTAssertEqual(delegate.confirms, 1)
        XCTAssertTrue(view.exportsSnappedWindow)
    }

    func testReturnPressedDuringTheCaptureSavesOnce() async throws {
        let (view, delegate) = makeOverlay()
        try await finishCapture(view) {
            view.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey))
            view.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey,
                                                    isARepeat: true))
        }
        XCTAssertEqual(delegate.quickSaveRequests, 1)
    }

    /// The first click of a double-click snaps the window, so the second one
    /// always lands while its capture is under way.
    func testDoubleClickingAWindowCopiesIt() async throws {
        let (view, delegate) = makeOverlay()
        let point = NSPoint(x: 50, y: 40)
        try await finishCapture(view) {
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))
            view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2))
        }
        XCTAssertEqual(delegate.confirms, 1)
        XCTAssertTrue(view.annotations.isEmpty)
    }

    func testALoneClickDuringTheCaptureDrawsNothing() async throws {
        let (view, delegate) = makeOverlay()
        view.currentTool = .pencil
        try await finishCapture(view) {
            view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 50, y: 40)))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 60, y: 45)))
            view.mouseUp(with: mouse(.leftMouseUp, at: NSPoint(x: 60, y: 45)))
        }
        XCTAssertTrue(view.annotations.isEmpty)
        XCTAssertEqual(delegate.confirms, 0)
    }

    func testInputThatEndsTheSessionStopsTheRest() async throws {
        let (view, delegate) = makeOverlay()
        let ending = EndingDelegate(view: view)
        view.overlayDelegate = ending
        try await finishCapture(view) {
            for _ in 0..<2 {
                _ = view.performKeyEquivalent(with: TestKeyEvent.keyDown(
                    characters: "c", keyCode: TestKeyEvent.Code.c, modifiers: .command))
            }
        }
        XCTAssertEqual(ending.confirms, 1, "the first copy closed the overlay")
        XCTAssertEqual(delegate.confirms, 0)
    }

    // MARK: - Letting go of the window

    func testAnotherSelectionForgetsTheWindow() throws {
        let other = NSRect(x: 100, y: 90, width: 50, height: 40)
        let changes: [(String, (OverlayView) -> Void, NSSize)] = [
            ("cleared for another display", { $0.clearSelection(); $0.applySelection(other) }, other.size),
            ("resized from another display", { $0.applySelection(other) }, other.size),
            ("full screen", { $0.applyFullScreenSelection() }, Self.bounds.size),
            ("a typed size", { _ = $0.applyPixelSize(w: 100, h: 80) }, other.size),
            ("a new drag", { [self] view in
                view.clearSelection()
                view.mouseDown(with: mouse(.leftMouseDown, at: other.origin))
                view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: other.maxX, y: other.maxY)))
                view.mouseUp(with: mouse(.leftMouseUp, at: NSPoint(x: other.maxX, y: other.maxY)))
            }, other.size),
        ]
        for (name, change, size) in changes {
            let (view, _) = makeOverlay()
            let frozen = try XCTUnwrap(view.screenshotImage)
            view.adoptSnappedWindow(try capturedWindow(in: view))
            XCTAssertTrue(view.exportsSnappedWindow, name)
            withDefaults(["boundarySnapEnabled": false]) { change(view) }
            XCTAssertFalse(view.selectionIsWindowSnap, name)
            XCTAssertNil(view.snappedWindowImage, name)
            XCTAssertNil(view.snappedWindowID, name)
            XCTAssertTrue(view.screenshotImage === frozen, "\(name): the frozen screen is back")
            XCTAssertEqual(try XCTUnwrap(view.captureSelectedRegion()).size, size, name)
        }
    }

    func testAnInvertedScreenIsNotReplacedByTheOldOne() throws {
        let (view, _) = makeOverlay()
        view.adoptSnappedWindow(try capturedWindow(in: view))
        view.handleToolbarAction(.invertColors)
        let inverted = try XCTUnwrap(view.screenshotImage)
        view.selectionIsWindowSnap = false
        XCTAssertTrue(view.screenshotImage === inverted)
    }

    // MARK: - What you see is what is exported

    func testTheOverlayShowsTheWholeWindowItExports() throws {
        let (view, _) = makeOverlay()
        let covered = NSPoint(x: 70, y: 45)
        try assertColor(view.screenshotImage, covered, Self.green)

        view.adoptSnappedWindow(try capturedWindow(in: view))
        try assertColor(view.screenshotImage, covered, Fixture.windowColor)
        try assertColor(view.screenshotImage, NSPoint(x: 90, y: 45), Self.green)
        try assertColor(view.screenshotImage, NSPoint(x: 20, y: 45), Self.red)
        // The frozen screen has the shadow at the window's corners already.
        try assertColor(view.screenshotImage, NSPoint(x: 40, y: 30), Self.red)
        // The shadow outside the selection isn't drawn over the screen either.
        try assertColor(view.screenshotImage, NSPoint(x: 50, y: 25), Self.red)

        let exported = try XCTUnwrap(view.captureSelectedRegion())
        XCTAssertTrue(Fixture.isWindowColor(ImageProbe.pixelColor(exported, x: 36, y: 17)), "the same place, exported")
    }

    /// A censor bakes the pixels under it: over a covered part it has to hide
    /// the window's content, which gets exported, not the cover's.
    func testACensorHidesTheWindowNotItsCover() throws {
        let (view, _) = makeOverlay()
        view.adoptSnappedWindow(try capturedWindow(in: view))
        let source = try XCTUnwrap(view.compositedImage())
        try assertColor(source, NSPoint(x: 70, y: 45), Fixture.windowColor)
    }

    // MARK: - Export

    private func censor(_ rect: NSRect, in view: OverlayView) -> Annotation {
        let annotation = Annotation(tool: .pixelate, startPoint: rect.origin,
                                    endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 2)
        annotation.censorMode = .solid
        annotation.sourceImage = view.screenshotImage
        annotation.sourceImageBounds = view.captureDrawRect
        return annotation
    }

    func testACensorOverACornerKeepsItClear() throws {
        let (view, _) = makeOverlay()
        view.adoptSnappedWindow(SnappedWindowCompositor.Window(
            image: Fixture.shadowlessCapture(), frame: frame, shadowInsets: .zero, scale: 1, screen: nil))
        view.annotations = [censor(NSRect(x: 40, y: 30, width: 12, height: 26), in: view)]
        let image = try XCTUnwrap(view.captureSelectedRegion())
        XCTAssertLessThan(try XCTUnwrap(ImageProbe.pixelColor(image, x: 0, y: 0)).alphaComponent, 0.02)
        let censored = try XCTUnwrap(ImageProbe.pixelColor(image, x: 6, y: 13))
        XCTAssertFalse(Fixture.isWindowColor(censored), "the window is hidden there")
        XCTAssertGreaterThan(censored.alphaComponent, 0.98)
    }

    /// The selection stops at the screen's edge, the capture doesn't.
    func testTheSpotlightDimsTheWindowPastTheScreenEdge() throws {
        let (view, _) = makeOverlay()
        let hanging = NSRect(x: -20, y: 30, width: 38, height: 26)
        view.applySelection(hanging.intersection(Self.bounds))
        view.selectionIsWindowSnap = true
        view.adoptSnappedWindow(SnappedWindowCompositor.Window(
            image: Fixture.shadowlessCapture(), frame: hanging, shadowInsets: .zero, scale: 1, screen: nil))
        view.annotations = [Annotation(tool: .highlight, startPoint: NSPoint(x: 5, y: 35),
                                       endPoint: NSPoint(x: 12, y: 45), color: .black, strokeWidth: 2)]
        let image = try XCTUnwrap(view.captureSelectedRegion())
        XCTAssertEqual(image.size, hanging.size, "the whole window, not the visible part")
        XCTAssertLessThan(try XCTUnwrap(ImageProbe.pixelColor(image, x: 10, y: 13)).blueComponent, 0.6)
    }

    /// Not all of the window squeezed into the part on the display: that isn't
    /// what gets saved.
    func testBeautifyShowsAWindowPastTheScreenEdgeAtItsOwnSize() throws {
        let hanging = NSRect(x: -20, y: 30, width: 38, height: 26)
        for insets in [WindowShadowInsets.zero, Fixture.insets] {
            let (view, _) = makeOverlay()
            view.applySelection(hanging.intersection(Self.bounds))
            view.selectionIsWindowSnap = true
            // Red up to the display's edge, green from there on.
            let size = insets.outset(hanging).size
            let window = ImageProbe.makeImage(width: Int(size.width), height: Int(size.height)) { context in
                context.setFillColor(Self.red)
                context.fill(CGRect(x: insets.left, y: insets.bottom, width: 20, height: 26))
                context.setFillColor(Self.green)
                context.fill(CGRect(x: insets.left + 20, y: insets.bottom, width: 18, height: 26))
            }
            view.adoptSnappedWindow(SnappedWindowCompositor.Window(
                image: try XCTUnwrap(window.backingCGImage), frame: hanging, shadowInsets: insets, scale: 1, screen: nil))
            view.beautifyEnabled = true

            let preview = ImageProbe.makeImage(width: 200, height: 160) { context in
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            for x in [3, 6, 15] { try assertColor(preview, NSPoint(x: x, y: 49), Self.green) }
        }
    }

    /// The overlay can't show the part of a window past its display's edge,
    /// but the outputs hold it: a secret there has to be found and covered.
    func testRedactionSearchesTheWindowPastTheScreenEdge() throws {
        let (view, _) = makeOverlay()
        let hanging = NSRect(x: -20, y: 30, width: 38, height: 26)
        view.applySelection(hanging.intersection(Self.bounds))
        view.selectionIsWindowSnap = true
        view.adoptSnappedWindow(SnappedWindowCompositor.Window(
            image: try Fixture.isolatedCapture(), frame: hanging, shadowInsets: Fixture.insets, scale: 1, screen: nil))
        let source = try XCTUnwrap(view.redactionSource)
        XCTAssertEqual(source.area, hanging)
        XCTAssertEqual(source.imageBounds, Fixture.insets.outset(hanging))
        let shadow = try XCTUnwrap(ImageProbe.pixelColor(source.image, x: 1, y: 1))
        XCTAssertEqual(shadow.alphaComponent, 1, "a censor made from see-through pixels would be see-through")

        // A censor made from it, at the window's edge past the screen.
        let censor = Annotation(tool: .pixelate, startPoint: NSPoint(x: -24, y: 40), endPoint: NSPoint(x: -8, y: 52),
                                color: .black, strokeWidth: 0)
        censor.censorMode = .solid
        censor.bakePixelate()
        view.annotations = [censor]
        let image = try XCTUnwrap(view.captureSelectedRegion())
        XCTAssertTrue(Fixture.isWindowColor(ImageProbe.pixelColor(image, x: 24, y: 12)), "not covered")
        XCTAssertFalse(Fixture.isWindowColor(ImageProbe.pixelColor(image, x: 10, y: 12)), "covered")
    }

    /// From the search to the file: the part of the window the overlay can't
    /// show is covered like the rest, with every cover.
    func testAutomaticRedactionCoversWhatHangsOffTheScreen() async throws {
        let hanging = NSRect(x: -20, y: 30, width: 38, height: 26)
        // Ten columns of the window past the screen's edge, in its middle.
        let secret = NSRect(x: 4, y: 8, width: 10, height: 10)
        let window = ImageProbe.makeImage(width: 38, height: 26) { context in
            context.setFillColor(Fixture.windowColor)
            context.fill(CGRect(x: 0, y: 0, width: 38, height: 26))
            // Every other pixel, like fine print: averaged, none of it stays white.
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            for x in 0..<10 {
                for y in 0..<10 where (x + y) % 2 == 0 {
                    context.fill(CGRect(x: secret.minX + CGFloat(x), y: secret.minY + CGFloat(y), width: 1, height: 1))
                }
            }
        }.backingCGImage
        for mode in CensorMode.allCases {
            let (view, _) = makeOverlay()
            view.applySelection(hanging.intersection(Self.bounds))
            view.selectionIsWindowSnap = true
            view.adoptSnappedWindow(SnappedWindowCompositor.Window(
                image: try XCTUnwrap(window), frame: hanging, shadowInsets: .zero, scale: 1, screen: nil))
            // A search that finds the secret where it is in the window.
            view.redactions.redactor = { request, completion in
                var request = request
                request.cover = mode
                return AutoRedactor.run(request, readText: { image, _, done in
                    let box = CGRect(x: secret.minX / 38, y: secret.minY / 26, width: secret.width / 38, height: secret.height / 26)
                    let lines = image.width == 38 ? [OCRTextObservation(text: "secret", boundingBox: box)] : []
                    done(.success(OCRReading(lines: lines, isAccurate: true)))
                }, completion: completion)
            }
            view.performRedactAllText()
            for _ in 0..<200 where view.redactions.isBusy { try await Task.sleep(nanoseconds: 5_000_000) }

            let censor = try XCTUnwrap(view.annotations.first, mode.label)
            XCTAssertEqual(censor.boundingRect, secret.offsetBy(dx: -20, dy: 30).insetBy(dx: -2, dy: -2), mode.label)
            let grid = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
            XCTAssertEqual(grid.width, 38, "the whole window")
            let whites = (0..<grid.height).flatMap { y in (0..<grid.width).filter { grid.rgba($0, y) == [255, 255, 255, 255] } }
            XCTAssertEqual(whites.count, 0, "\(mode.label) leaves the secret's own pixels")
        }
    }

    /// A window that lies on two displays is one capture already. Stitching it
    /// from the displays again would lose its clear corners and bring back
    /// what covers it there.
    func testASnappedWindowIsNeverStitchedFromTheDisplays() throws {
        let screen = try XCTUnwrap(NSScreen.main, "no main screen in this environment")
        try withDefaults(["captureSnapMode": OverlayView.SnapMode.off.rawValue, "playCopySound": false,
                          "beautifyEnabled": false]) {
            let controller = OverlayWindowController(screen: screen)
            defer { controller.tearDown() }
            controller.setScreenshot(try XCTUnwrap(ImageProbe.solidImage(
                width: Int(screen.frame.width), height: Int(screen.frame.height)).backingCGImage))
            controller.applySelection(frame)
            let view = try XCTUnwrap(OverlayProbe.view(of: controller))
            let delegate = OverlayRequestRecorder()
            delegate.crossScreenImage = ImageProbe.solidImage(width: 300, height: 80)
            controller.overlayDelegate = delegate
            XCTAssertNotNil(controller.overlayViewStitchedSelection(), "an ordinary selection")

            view.selectionIsWindowSnap = true
            view.adoptSnappedWindow(SnappedWindowCompositor.Window(
                image: try Fixture.isolatedCapture(), frame: frame, shadowInsets: Fixture.insets, scale: 1, screen: nil))
            view.annotations = [censor(NSRect(x: 44, y: 34, width: 10, height: 10), in: view)]
            XCTAssertNil(controller.overlayViewStitchedSelection())
            controller.overlayViewDidRequestPin()
            XCTAssertEqual(delegate.pinned?.size, NSSize(width: 50, height: 44), "the window with its shadow")
            XCTAssertEqual(delegate.annotationData?.rawImage.size, NSSize(width: 50, height: 44))
        }
    }

    func testRedactionSearchesTheOverlayWhenItShowsAllOfTheWindow() throws {
        let (view, _) = makeOverlay()
        view.adoptSnappedWindow(try capturedWindow(in: view))
        let source = try XCTUnwrap(view.redactionSource)
        XCTAssertTrue(source.image === view.screenshotImage)
        XCTAssertEqual(source.area, view.selectionRect)
        XCTAssertEqual(source.imageBounds, view.bounds)
    }

    /// The editor's image starts at the shadow's corner, so everything drawn
    /// on the window has to move by that much.
    func testTheEditorGetsTheWindowWithItsAnnotationsInPlace() throws {
        let (view, _) = makeOverlay()
        view.adoptSnappedWindow(try capturedWindow(in: view))
        let loupe = Annotation(tool: .loupe, startPoint: NSPoint(x: 44, y: 34), endPoint: NSPoint(x: 54, y: 44),
                               color: .white, strokeWidth: 2)
        loupe.loupeSourceRect = NSRect(x: 60, y: 40, width: 5, height: 5)
        view.annotations = [loupe]
        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(
            from: view, crossScreenImage: ImageProbe.solidImage(width: 300, height: 80)))
        XCTAssertEqual(handoff.image.size, NSSize(width: 50, height: 44), "the window, not a crop across displays")
        let moved = try XCTUnwrap(handoff.annotations.first)
        XCTAssertEqual(moved.startPoint, NSPoint(x: 10, y: 16))
        XCTAssertEqual(moved.loupeSourceRect, NSRect(x: 26, y: 22, width: 5, height: 5))
    }

    // MARK: - Sheets, popovers and menus

    private func info(_ number: Int, pid: Int = 1, name: String? = nil, layer: Int = 0, alpha: Double = 1,
                      _ frame: CGRect) -> [String: Any] {
        var info: [String: Any] = [
            kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
        ]
        if let name { info[kCGWindowName as String] = name }
        return info
    }

    func testAWindowsSheetsPopoversAndMenusBelongToIt() {
        let window = CGRect(x: 100, y: 100, width: 400, height: 300)
        let sheet = CGRect(x: 200, y: 130, width: 200, height: 100)
        let popover = CGRect(x: 420, y: 300, width: 120, height: 90)
        let menu = CGRect(x: 110, y: 120, width: 90, height: 160)
        let list = [
            info(1, name: "", layer: 101, menu),
            info(2, name: "Save", sheet),
            info(3, popover),
            info(4, name: "Second document", CGRect(x: 150, y: 150, width: 400, height: 300)),
            info(5, pid: 2, CGRect(x: 200, y: 200, width: 100, height: 100)),
            info(6, alpha: 0, CGRect(x: 210, y: 210, width: 50, height: 50)),
            info(8, name: "", CGRect(x: 90, y: 90, width: 420, height: 320)),
            info(9, CGRect(x: 700, y: 100, width: 50, height: 50)),
            info(7, name: "Document", window),
            info(10, CGRect(x: 120, y: 120, width: 50, height: 50)),
        ]
        XCTAssertEqual(SnappedWindowCompositor.attachedWindows(to: 7, in: list), [menu, sheet, popover],
                       "not a second document, another app, a hidden or full-size helper, one elsewhere or behind")
        XCTAssertEqual(SnappedWindowCompositor.attachedWindows(to: 99, in: list), [])
    }

    /// ScreenCaptureKit leaves a window's sheet out of its capture; the frozen
    /// screen still has it.
    func testAnOpenSheetIsPartOfTheCapture() throws {
        let (view, _) = makeOverlay()
        // The cover stands in for the sheet: (60…120, 20…80) in the view.
        let sheet = CGRect(x: 60, y: 80, width: 60, height: 60)
        let captured = try capturedWindow(in: view, attached: [sheet])
        let image = NSImage(cgImage: captured.image, size: NSSize(width: 50, height: 44))
        // Image (36, 17 from the top) is view (70, 44).
        let onSheet = try XCTUnwrap(ImageProbe.pixelColor(image, x: 36, y: 17))
        XCTAssertGreaterThan(onSheet.greenComponent, 0.85)
        XCTAssertLessThan(onSheet.blueComponent, 0.15)
        // Past the window's outline there is only its own shadow.
        let shadow = try XCTUnwrap(ImageProbe.pixelColor(image, x: 36, y: 40))
        XCTAssertEqual(shadow.alphaComponent, 0.4, accuracy: 0.03)
        XCTAssertLessThan(shadow.greenComponent, 0.05)
    }

    func testAWindowFrameOnAnotherDisplay() {
        // A display above and left of a 900 pt high primary one.
        let overlay = SnappedWindowCompositor.Overlay(
            origin: CGPoint(x: -1440, y: 900), primaryHeight: 900, bounds: .zero, selection: .zero, frozenScreen: nil)
        // CG: 100 pt below the top edge of that display, which starts at -1000.
        XCTAssertEqual(overlay.viewRect(CGRect(x: -1400, y: -900, width: 300, height: 200)),
                       CGRect(x: 40, y: 700, width: 300, height: 200))
    }

    // MARK: - Windows and cutouts

    func testACutoutIsNotAWindow() throws {
        func shape(_ draw: @escaping (CGContext) -> Void) -> WindowShadowGeometry.Shape? {
            WindowShadowGeometry.shape(of: ImageProbe.makeImage(width: 80, height: 60, draw: draw))
        }
        let disc = CGRect(x: 0, y: 0, width: 80, height: 60)
        XCTAssertNil(shape { $0.setFillColor(Self.red); $0.fillEllipse(in: disc) }, "a removed background")
        XCTAssertNil(shape {
            $0.setFillColor(Self.red.copy(alpha: 0.5)!)
            $0.fillEllipse(in: disc)
            $0.setFillColor(Self.red)
            $0.fillEllipse(in: disc.insetBy(dx: 6, dy: 6))
        }, "soft edges aren't a window's shadow")
        XCTAssertEqual(shape {
            $0.setFillColor(Self.red.copy(alpha: 0.9)!)
            $0.addPath(CGPath(roundedRect: disc, cornerWidth: 10, cornerHeight: 10, transform: nil))
            $0.fillPath()
        }, WindowShadowGeometry.Shape(shadowInsets: nil), "a translucent window")
    }
}

/// Ends the session on copy, like the window controller.
@MainActor
private final class EndingDelegate: OverlayViewDelegate {
    private weak var view: OverlayView?
    var confirms = 0
    init(view: OverlayView) { self.view = view }

    func overlayViewDidConfirm() {
        confirms += 1
        view?.reset()
    }

    func overlayViewDidFinishSelection(_ rect: NSRect) {}
    func overlayViewSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidCancel() {}
    func overlayViewDidRequestSave() {}
    func overlayViewDidRequestSaveAs() {}
    func overlayViewDidRequestPin() {}
    func overlayViewDidRequestOCR() {}
    func overlayViewDidRequestQuickSave() {}
    func overlayViewDidRequestFileSave() {}
    func overlayViewDidRequestUpload() {}
    func overlayViewDidRequestShare(anchorView: NSView?) {}
    @available(macOS 14.0, *)
    func overlayViewDidRequestRemoveBackground() {}
    func overlayViewDidRequestEnterRecordingMode() {}
    func overlayViewDidRequestStartRecording(rect: NSRect) {}
    func overlayViewDidRequestStopRecording() {}
    func overlayViewDidRequestDetach() {}
    func overlayViewDidRequestScrollCapture(rect: NSRect) {}
    func overlayViewDidRequestStopScrollCapture() {}
    func overlayViewDidRequestCancelScrollCapture() {}
    func overlayViewDidRequestToggleAutoScroll() {}
    func overlayViewDidRequestAccessibilityPermission() {}
    func overlayViewDidRequestInputMonitoringPermission() {}
    func overlayViewDidBeginSelection() {}
    func overlayViewRemoteSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidChangeSnapMode() {}
    func overlayViewRemoteSelectionDidFinish(_ rect: NSRect) {}
    func overlayViewDidRequestAddCapture() {}
}
