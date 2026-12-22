import Cocoa
import XCTest

/// Gestures that confirm (copy) a capture must only fire when the user meant
/// them: a drag is never a double-click, and a ⌘C another app injects right
/// after a mouse-up is not a copy request.
@MainActor
final class OverlayConfirmGestureTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue,
        "doubleClickToCopy": true,
        DoubleClickAction.userDefaultsKey: nil,
    ]

    /// For the places where a double-click must not deliver the capture at
    /// all, whatever it is set to do.
    private func withEitherAction(_ extra: [String: Any?] = [:], _ body: () -> Void) {
        for action in DoubleClickAction.allCases {
            withDefaults(settings.merging(extra) { $1 }) {
                DoubleClickAction.current = action
                body()
            }
        }
    }

    private func makeSelectedOverlay() -> (OverlayView, RecordingOverlayDelegate) {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
        let delegate = RecordingOverlayDelegate()
        view.overlayDelegate = delegate
        let start = NSPoint(x: 20, y: 20), end = NSPoint(x: 380, y: 280)
        view.mouseDown(with: mouse(.leftMouseDown, at: start))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: end))
        view.mouseUp(with: mouse(.leftMouseUp, at: end, timestamp: 0))
        XCTAssertEqual(view.state, .selected)
        return (view, delegate)
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1,
                       timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: timestamp,
                                             windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: clickCount, pressure: 1) else {
            fatalError("could not synthesize \(type)")
        }
        return event
    }

    private func commandC(at timestamp: TimeInterval) -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: timestamp, windowNumber: 0, context: nil,
                                           characters: "c", charactersIgnoringModifiers: "c",
                                           isARepeat: false, keyCode: TestKeyEvent.Code.c) else {
            fatalError("could not synthesize ⌘C")
        }
        return event
    }

    // MARK: - Double-click to copy (#467)

    /// Trackpad "tap to click" users drag with a double tap: the drag's
    /// mouse-down arrives with clickCount 2. Every arrow drawn that way used
    /// to copy the capture and stack another floating thumbnail.
    func testDoubleTapDragDrawsAnAnnotationInsteadOfCopying() {
        withEitherAction {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .arrow
            let tap = NSPoint(x: 100, y: 100), end = NSPoint(x: 220, y: 180)
            view.mouseDown(with: mouse(.leftMouseDown, at: tap))
            view.mouseUp(with: mouse(.leftMouseUp, at: tap))
            view.mouseDown(with: mouse(.leftMouseDown, at: tap, clickCount: 2))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 160, y: 140), clickCount: 2))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: end, clickCount: 2))
            view.mouseUp(with: mouse(.leftMouseUp, at: end, clickCount: 2))

            XCTAssertEqual(delegate.confirms, 0, "a drag is not a double-click")
            XCTAssertEqual(delegate.quickSaveRequests, 0, "a drag is not a double-click")
            XCTAssertEqual(view.annotations.count, 1)
            XCTAssertEqual(view.annotations.first?.tool, .arrow)
        }
    }

    func testDoubleClickWithoutMovingStillCopies() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .arrow
            let point = NSPoint(x: 100, y: 100)
            view.mouseDown(with: mouse(.leftMouseDown, at: point))
            view.mouseUp(with: mouse(.leftMouseUp, at: point))
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))
            view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2))

            XCTAssertEqual(delegate.confirms, 1)
            XCTAssertTrue(view.annotations.isEmpty)
        }
    }

    func testDoubleClickWithANumberToolCopiesWithoutTheFirstClicksNumber() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .number
            let point = NSPoint(x: 100, y: 100)
            view.mouseDown(with: mouse(.leftMouseDown, at: point))
            view.mouseUp(with: mouse(.leftMouseUp, at: point))
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))
            view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2))

            XCTAssertEqual(delegate.confirms, 1)
            XCTAssertTrue(view.annotations.isEmpty, "the first click's number is rewound before copying")
        }
    }

    /// A second click whose mouse-up never arrived must not make the next,
    /// unrelated press copy the capture.
    func testALostSecondClickMouseUpDoesNotTurnTheNextDragIntoACopy() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .arrow
            let point = NSPoint(x: 100, y: 100)
            view.mouseDown(with: mouse(.leftMouseDown, at: point))
            view.mouseUp(with: mouse(.leftMouseUp, at: point))
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))   // mouse-up lost

            let start = NSPoint(x: 250, y: 60), end = NSPoint(x: 330, y: 200)
            view.mouseDown(with: mouse(.leftMouseDown, at: start))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: end))
            view.mouseUp(with: mouse(.leftMouseUp, at: end))

            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertEqual(view.annotations.count, 1)
        }
    }

    private func doubleClick(_ view: OverlayView, at point: NSPoint) {
        view.mouseDown(with: mouse(.leftMouseDown, at: point))
        view.mouseUp(with: mouse(.leftMouseUp, at: point))
        view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))
        view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2))
    }

    /// The whole canvas is the selection in the editor, so a double-click on a
    /// shape used to copy the image (and close the editor after copying).
    func testDoubleClickInTheEditorNeverCopies() {
        withEitherAction {
            let editor = EditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            editor.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
            editor.applySelection(NSRect(x: 0, y: 0, width: 400, height: 300))
            let delegate = RecordingOverlayDelegate()
            editor.overlayDelegate = delegate
            for tool in [AnnotationTool.arrow, .number, .select] {
                editor.currentTool = tool
                doubleClick(editor, at: NSPoint(x: 100, y: 100))
            }
            XCTAssertEqual(delegate.confirms, 0, "a double-click in the editor acts on what is under it")
            XCTAssertEqual(delegate.quickSaveRequests, 0, "a double-click in the editor acts on what is under it")
        }
    }

    // MARK: - What a double-click delivers (#512)

    func testMissingOrUnknownActionKeepsCopyOnlyEvenWhenEnterSaves() {
        for value: Any? in [nil, 99, "sameAsEnter"] {
            withDefaults(settings.merging([
                DoubleClickAction.userDefaultsKey: value,
                QuickCaptureMode.userDefaultsKey: QuickCaptureMode.saveAndCopyImage.rawValue,
            ], uniquingKeysWith: { _, new in new })) {
                let (view, delegate) = makeSelectedOverlay()
                doubleClick(view, at: NSPoint(x: 100, y: 100))
                XCTAssertEqual(DoubleClickAction.current, .copyImage)
                XCTAssertEqual(delegate.confirms, 1)
                XCTAssertEqual(delegate.quickSaveRequests, 0)
            }
        }
    }

    /// The view only asks for the Return action. Which Quick Capture mode
    /// applies is decided by the delegate, in the same code Return runs.
    func testSameAsEnterRequestsTheReturnAction() {
        withDefaults(settings) {
            DoubleClickAction.current = .sameAsEnter
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .number
            doubleClick(view, at: NSPoint(x: 100, y: 100))
            XCTAssertEqual(delegate.quickSaveRequests, 1)
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertTrue(view.annotations.isEmpty, "rewind the first click before delivering")

            let (returnView, returnDelegate) = makeSelectedOverlay()
            returnView.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey))
            XCTAssertEqual(returnDelegate.quickSaveRequests, 1)
            XCTAssertEqual(returnDelegate.confirms, 0)
        }
    }

    func testOutsideSelectionDoubleClickUsesTheConfiguredAction() {
        for action in DoubleClickAction.allCases {
            withDefaults(settings) {
                DoubleClickAction.current = action
                let (view, delegate) = makeSelectedOverlay()
                view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 5, y: 150), clickCount: 2))
                XCTAssertEqual(delegate.confirms, action == .copyImage ? 1 : 0)
                XCTAssertEqual(delegate.quickSaveRequests, action == .sameAsEnter ? 1 : 0)
            }
        }
    }

    func testDisabledDoubleClickNeverDeliversTheEnterAction() {
        withEitherAction(["doubleClickToCopy": false]) {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .select
            doubleClick(view, at: NSPoint(x: 100, y: 100))
            XCTAssertEqual(delegate.quickSaveRequests, 0)
            XCTAssertEqual(delegate.confirms, 0)
        }
    }

    func testDoubleClickingALabelLeavesItToBeEdited() {
        withEitherAction {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .text
            let annotation = Annotation(tool: .text, startPoint: NSPoint(x: 100, y: 100),
                                        endPoint: NSPoint(x: 220, y: 150), color: .red, strokeWidth: 3)
            annotation.text = "Existing text"
            annotation.textDrawRect = NSRect(x: 100, y: 100, width: 120, height: 50)
            view.annotations = [annotation]
            let point = NSPoint(x: annotation.textDrawRect.midX, y: annotation.textDrawRect.midY)
            doubleClick(view, at: point)
            XCTAssertEqual(delegate.quickSaveRequests, 0)
            XCTAssertEqual(delegate.confirms, 0)
            // Direct headless dispatch has no NSApp.currentEvent to enter edit
            // mode, but must leave the existing annotation intact.
            XCTAssertTrue(view.annotations.first === annotation)
            XCTAssertEqual(view.annotations.count, 1)
        }
    }

    func testDoubleClickingAWordWhileTypingDoesNotFinish() throws {
        try withDefaults(settings) {
            DoubleClickAction.current = .sameAsEnter
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .text
            let start = NSPoint(x: 100, y: 100)
            view.mouseDown(with: mouse(.leftMouseDown, at: start, timestamp: 10))
            view.mouseUp(with: mouse(.leftMouseUp, at: start, timestamp: 10.1))
            let editor = try XCTUnwrap(view.textEditView)
            editor.string = "Editing text"
            let frame = try XCTUnwrap(editor.enclosingScrollView).frame
            let point = NSPoint(x: frame.midX, y: frame.midY)
            // A later word-selection double-click is not the initial text-tool
            // placement gesture that #247 permits to finish a capture.
            view.mouseDown(with: mouse(.leftMouseDown, at: point, timestamp: 20))
            view.mouseUp(with: mouse(.leftMouseUp, at: point, timestamp: 20.1))
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2, timestamp: 20.2))
            view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2, timestamp: 20.3))
            XCTAssertEqual(delegate.quickSaveRequests, 0)
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertTrue(view.textEditView === editor)
            XCTAssertEqual(editor.string, "Editing text")
        }
    }

    // MARK: - Recording setup and scroll capture (#375)

    private let recordingSetup: [String: Any?] = [
        "recordMicAudio": false, "recordWebcam": false,
        "recordMouseHighlight": false, "recordKeystroke": false,
    ]

    private func makeIdleOverlay() -> (OverlayView, RecordingOverlayDelegate) {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
        let delegate = RecordingOverlayDelegate()
        view.overlayDelegate = delegate
        return (view, delegate)
    }

    /// Record Area: the first click of a double-click (snapping a window, or
    /// selecting the screen) finishes the selection and enters recording
    /// setup. The second click used to copy a screenshot and drop the take.
    func testADoubleClickThatEntersRecordingSetupDoesNotCopy() {
        withEitherAction(recordingSetup) {
            let (view, delegate) = makeIdleOverlay()
            delegate.onEnterRecordingMode = { [unowned view] in view.isRecording = true }
            view.autoEnterRecordingMode = true
            doubleClick(view, at: NSPoint(x: 100, y: 100))

            XCTAssertEqual(delegate.enterRecordingRequests, 1)
            XCTAssertTrue(view.isRecording, "still setting up the take")
            XCTAssertEqual(delegate.confirms, 0, "the second click must not turn the take into a screenshot")
            XCTAssertEqual(delegate.quickSaveRequests, 0, "nor save one")
        }
    }

    /// The same double-click on a screenshot capture still copies.
    func testTheSameDoubleClickOnAScreenshotStillCopies() {
        withDefaults(settings) {
            let (view, delegate) = makeIdleOverlay()
            doubleClick(view, at: NSPoint(x: 100, y: 100))
            XCTAssertEqual(delegate.confirms, 1)
        }
    }

    func testDoubleClicksDuringRecordingSetupNeverCopy() {
        withEitherAction(recordingSetup) {
            let (view, delegate) = makeSelectedOverlay()
            view.isRecording = true
            doubleClick(view, at: NSPoint(x: 100, y: 100))   // inside the selection
            doubleClick(view, at: NSPoint(x: 10, y: 10))     // outside it
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertEqual(delegate.quickSaveRequests, 0)
            XCTAssertTrue(view.isRecording)
            XCTAssertEqual(view.state, .selected)
        }
    }

    /// Entering recording setup between the second press and its release
    /// drops the pending copy.
    func testAPendingCopyIsDroppedWhenRecordingSetupBegins() {
        withEitherAction(recordingSetup) {
            let (view, delegate) = makeSelectedOverlay()
            let point = NSPoint(x: 100, y: 100)
            view.mouseDown(with: mouse(.leftMouseDown, at: point))
            view.mouseUp(with: mouse(.leftMouseUp, at: point))
            view.mouseDown(with: mouse(.leftMouseDown, at: point, clickCount: 2))
            view.isRecording = true
            view.mouseUp(with: mouse(.leftMouseUp, at: point, clickCount: 2))
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertEqual(delegate.quickSaveRequests, 0)
        }
    }

    func testDoubleClickDuringScrollCaptureDoesNotCopy() {
        withEitherAction {
            let (view, delegate) = makeSelectedOverlay()
            view.isScrollCapturing = true
            doubleClick(view, at: NSPoint(x: 100, y: 100))
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertEqual(delegate.quickSaveRequests, 0)
        }
    }

    // MARK: - Recording setup by keyboard (#375)

    /// Recording setup shows the live screen, so a ⌘C there is easily meant
    /// for the app underneath. It used to confirm the overlay: the frame
    /// frozen before setup was copied and shown as a preview, and no take
    /// started.
    func testCommandCDuringRecordingSetupNeverTurnsTheTakeIntoAScreenshot() {
        withDefaults(settings.merging(recordingSetup) { $1 }) {
            let (view, delegate) = makeSelectedOverlay()   // mouse-up at t = 0
            view.isRecording = true
            XCTAssertTrue(view.performKeyEquivalent(with: commandC(at: 10)), "taken, so it reaches nothing else")
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertTrue(view.isRecording, "still setting up the take")
            XCTAssertEqual(view.state, .selected)
        }
    }

    func testUndoAndDuplicateDuringRecordingSetupLeaveTheHiddenCaptureAlone() {
        withDefaults(settings.merging(recordingSetup) { $1 }) {
            let (view, _) = makeSelectedOverlay()
            view.currentTool = .arrow
            view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 100, y: 100), timestamp: 1))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 200, y: 200), timestamp: 1.1))
            view.mouseUp(with: mouse(.leftMouseUp, at: NSPoint(x: 200, y: 200), timestamp: 1.2))
            XCTAssertEqual(view.annotations.count, 1)
            view.isRecording = true

            let undo = TestKeyEvent.keyDown(characters: "z", keyCode: TestKeyEvent.Code.z, modifiers: .command)
            XCTAssertTrue(view.performKeyEquivalent(with: undo))
            XCTAssertEqual(view.annotations.count, 1, "nothing the user can see may be undone")
            let duplicate = TestKeyEvent.keyDown(characters: "d", keyCode: 2, modifiers: .command)
            XCTAssertTrue(view.performKeyEquivalent(with: duplicate))
            XCTAssertEqual(view.annotations.count, 1)
        }
    }

    func testOtherCommandKeysStillPassDuringRecordingSetup() {
        withDefaults(settings.merging(recordingSetup) { $1 }) {
            let (view, _) = makeSelectedOverlay()
            view.isRecording = true
            let quit = TestKeyEvent.keyDown(characters: "q", keyCode: 12, modifiers: .command)
            XCTAssertFalse(view.performKeyEquivalent(with: quit), "⌘Q still reaches the app menu")
        }
    }

    // MARK: - Injected ⌘C (#477)

    func testCommandCRightAfterAnAnnotationDragDoesNotConfirm() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()
            view.currentTool = .arrow
            view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 100, y: 100), timestamp: 10))
            view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 200, y: 200), timestamp: 10.1))
            view.mouseUp(with: mouse(.leftMouseUp, at: NSPoint(x: 200, y: 200), timestamp: 10.2))
            XCTAssertTrue(view.performKeyEquivalent(with: commandC(at: 10.3)))
            XCTAssertEqual(delegate.confirms, 0)
            XCTAssertTrue(view.performKeyEquivalent(with: commandC(at: 11)))
            XCTAssertEqual(delegate.confirms, 1)
        }
    }

    func testCommandCRightAfterTheSelectionMouseUpDoesNotConfirm() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()   // mouse-up at t = 0
            XCTAssertTrue(view.performKeyEquivalent(with: commandC(at: 0.1)))
            XCTAssertEqual(delegate.confirms, 0, "a ⌘C posted ~100 ms after the drag is another app's")
        }
    }

    func testCommandCAfterThePauseConfirms() {
        withDefaults(settings) {
            let (view, delegate) = makeSelectedOverlay()
            XCTAssertTrue(view.performKeyEquivalent(with: commandC(at: 0.5)))
            XCTAssertEqual(delegate.confirms, 1)
        }
    }
}
