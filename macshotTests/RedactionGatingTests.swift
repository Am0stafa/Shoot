import Cocoa
import XCTest

/// Automatic redaction takes a second or more. Whatever leaves macshot
/// meanwhile would leave without the covers, and a result that arrives late
/// used to land on the next capture: overlays are reused.
@MainActor
final class RedactionGatingTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue, "playCopySound": false, "doubleClickToCopy": true,
        "beautifyEnabled": false, "effectsPreset": nil, "autoRedactCensorMode": nil, "censorMode": nil,
        "uploadConfirmEnabled": false, "historySize": 0, "closeEditorAfterCopy": false,
    ]
    private let selection = NSRect(x: 20, y: 30, width: 200, height: 120)
    private let secret = NSRect(x: 60, y: 60, width: 80, height: 20)

    /// Stands in for the search and answers when the test says so.
    @MainActor
    private final class Searches {
        private(set) var requests: [AutoRedactor.Request] = []
        private var answers: [(AutoRedactor.Outcome) -> Void] = []

        init(of view: OverlayView) {
            view.redactions.redactor = { [unowned self] request, completion in
                requests.append(request)
                answers.append(completion)
                return nil
            }
        }

        func answer(_ index: Int = 0, _ outcome: AutoRedactor.Outcome) { answers[index](outcome) }

        /// As the redactor covers a place it found.
        func find(_ place: NSRect, roughly: Bool = false, search index: Int = 0) {
            let censor = Annotation(tool: .pixelate, startPoint: place.origin,
                                    endPoint: NSPoint(x: place.maxX, y: place.maxY),
                                    color: .black, strokeWidth: 0)
            censor.censorMode = .solid
            censor.sourceImage = requests[index].image
            censor.sourceImageBounds = requests[index].imageBounds
            censor.groupID = UUID()
            censor.bakePixelate()
            answer(index, roughly ? .incomplete([censor]) : .found([censor]))
        }
    }

    /// A real overlay with a white screenshot and a selection, in a clean set of preferences.
    private func withOverlay(_ changes: [String: Any?] = [:],
                             _ body: (OverlayWindowController, OverlayView, Searches, OverlayRequestRecorder) throws -> Void) throws {
        let screen = try XCTUnwrap(NSScreen.main, "no main screen in this environment")
        try withDefaults(settings.merging(changes) { $1 }) {
            let controller = OverlayWindowController(screen: screen)
            defer { controller.tearDown() }
            controller.setScreenshot(try XCTUnwrap(white(screen.frame.size).backingCGImage))
            controller.applySelection(selection)
            let view = try XCTUnwrap(OverlayProbe.view(of: controller))
            let delegate = OverlayRequestRecorder()
            controller.overlayDelegate = delegate
            let searches = Searches(of: view)
            try withExtendedLifetime(searches) { try body(controller, view, searches, delegate) }
        }
    }

    private func white(_ size: NSSize) -> NSImage {
        ImageProbe.solidImage(width: Int(size.width), height: Int(size.height), color: .white)
    }

    private func press(escapeIn view: OverlayView) {
        view.keyDown(with: TestKeyEvent.keyDown(characters: "\u{1b}", keyCode: TestKeyEvent.Code.escape, modifiers: []))
    }

    private func click(_ view: OverlayView, at point: NSPoint, count: Int) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                                 eventNumber: 0, clickCount: count, pressure: 1) else {
                return XCTFail("could not synthesize a click")
            }
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    // MARK: - Late results

    func testAResultAfterTheCaptureNeverLandsInTheNextOne() throws {
        try withOverlay { controller, view, searches, _ in
            view.performAutoRedact()
            view.reset()
            controller.setScreenshot(try XCTUnwrap(white(view.bounds.size).backingCGImage))
            controller.applySelection(selection)
            searches.find(secret)
            XCTAssertTrue(view.annotations.isEmpty)
            XCTAssertTrue(view.undoStack.isEmpty)
            XCTAssertNil(view.overlayErrorMessage, "the next capture has nothing to do with it")
        }
    }

    func testAResultForAnotherImageOrSelectionIsDropped() throws {
        let changes: [(String, String, (OverlayView) -> Void)] = [
            ("image", "The image changed", { $0.screenshotImage = self.white($0.bounds.size) }),
            ("selection", "Redaction cancelled", { $0.clearSelection() }),
        ]
        for (name, notice, change) in changes {
            try withOverlay { _, view, searches, _ in
                view.performAutoRedact()
                change(view)
                XCTAssertFalse(view.redactions.isBusy, name)
                XCTAssertTrue(view.overlayErrorMessage?.contains(notice) == true, "\(name): the user is told")
                searches.find(secret)
                XCTAssertTrue(view.annotations.isEmpty, name)
                XCTAssertTrue(view.undoStack.isEmpty, name)
            }
        }
    }

    func testRecordingSetupEndsTheSearch() throws {
        try withOverlay { controller, view, searches, _ in
            view.performAutoRedact()
            view.isRecording = true
            defer { view.isRecording = false }
            XCTAssertFalse(view.redactions.isBusy)
            searches.find(secret)
            XCTAssertTrue(view.annotations.isEmpty)
        }
    }

    // MARK: - Outputs wait

    func testAnOutputWaitsForTheCoversAndThenHasThem() throws {
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            XCTAssertEqual(delegate.requests, [], "nothing leaves while the search runs")
            XCTAssertEqual(view.overlayErrorMessage, L("Waiting for the redaction to finish. Press Esc to cancel."))

            searches.find(secret)
            XCTAssertEqual(delegate.requests, ["pin"], "and then it goes ahead by itself")
            let pin = try XCTUnwrap(delegate.pinned)
            let scale = CGFloat(try PixelGrid(pin).width) / pin.size.width
            let x = Int((secret.midX - selection.minX) * scale), y = Int((selection.maxY - secret.midY) * scale)
            XCTAssertEqual(try PixelGrid(pin).rgba(x, y), [0, 0, 0, 255], "with the cover")
            XCTAssertNil(view.overlayErrorMessage, "nobody has to wait any more")
        }
    }

    /// The outputs themselves would write the clipboard or show a panel here,
    /// so this checks that each one is held, not what it does.
    func testEveryOutputOfACaptureWaits() throws {
        var outputs: [(String, (OverlayWindowController) -> Void)] = [
            ("copy", { $0.overlayViewDidConfirm() }), ("quick save", { $0.overlayViewDidRequestQuickSave() }),
            ("save", { $0.overlayViewDidRequestSave() }), ("save as", { $0.overlayViewDidRequestSaveAs() }),
            ("save to folder", { $0.overlayViewDidRequestFileSave() }), ("pin", { $0.overlayViewDidRequestPin() }),
            ("share", { $0.overlayViewDidRequestShare(anchorView: nil) }), ("text", { $0.overlayViewDidRequestOCR() }),
            ("editor", { $0.overlayViewDidRequestDetach() }),
        ]
        #if !OFFLINE
        outputs.append(("upload", { $0.overlayViewDidRequestUpload() }))
        #endif
        if #available(macOS 14.0, *) { outputs.append(("background", { $0.overlayViewDidRequestRemoveBackground() })) }
        for (name, output) in outputs {
            try withOverlay { controller, view, _, delegate in
                view.performAutoRedact()
                output(controller)
                XCTAssertTrue(view.redactions.holdsOutput, name)
                XCTAssertEqual(delegate.requests, [], name)
                view.cancelRedactions()
            }
        }
    }

    func testEveryOutputOfTheEditorWaits() throws {
        var outputs: [(String, (DetachedEditorWindowController) -> Void)] = [
            ("copy", { $0.overlayViewDidConfirm() }), ("quick save", { $0.overlayViewDidRequestQuickSave() }),
            ("save", { $0.overlayViewDidRequestSave() }), ("save as", { $0.overlayViewDidRequestSaveAs() }),
            ("save to folder", { $0.overlayViewDidRequestFileSave() }), ("pin", { $0.overlayViewDidRequestPin() }),
            ("share", { $0.overlayViewDidRequestShare(anchorView: nil) }), ("text", { $0.overlayViewDidRequestOCR() }),
            ("project", { $0.saveMacshotProject(nil) }), ("project as", { $0.saveMacshotProjectAs(nil) }),
        ]
        #if !OFFLINE
        outputs.append(("upload", { $0.overlayViewDidRequestUpload() }))
        #endif
        if #available(macOS 14.0, *) { outputs.append(("background", { $0.overlayViewDidRequestRemoveBackground() })) }
        withDefaults(settings) {
            for (name, output) in outputs {
                let editor = makeEditor()
                let controller = DetachedEditorWindowController(windowlessFor: editor)
                let searches = Searches(of: editor)
                editor.performAutoRedact()
                output(controller)
                XCTAssertTrue(editor.redactions.holdsOutput, name)
                XCTAssertEqual(searches.requests.count, 1)
                editor.cancelRedactions()
            }
        }
    }

    /// macOS wants the dragged file at once, so a drag can't wait.
    func testNothingIsDraggedOutOfTheEditorWhileTheSearchRuns() throws {
        withDefaults(settings) {
            let editor = makeEditor()
            let controller = DetachedEditorWindowController(windowlessFor: editor)
            let searches = Searches(of: editor)
            editor.performAutoRedact()
            XCTAssertNil(controller.beginDragOut())
            searches.find(secret)
            XCTAssertNotNil(controller.beginDragOut())
        }
    }

    private func makeEditor() -> EditorView {
        let editor = EditorView()
        editor.frame = NSRect(x: 0, y: 0, width: 240, height: 180)
        editor.screenshotImage = white(NSSize(width: 240, height: 180))
        editor.applySelection(NSRect(x: 0, y: 0, width: 240, height: 180))
        return editor
    }

    func testTheOutputWaitsForEverySearch() throws {
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            view.performRedactFaces()
            controller.overlayViewDidRequestPin()
            searches.find(secret, search: 0)
            XCTAssertEqual(delegate.requests, [], "the faces are still being looked for")
            searches.find(NSRect(x: 160, y: 100, width: 20, height: 20), search: 1)
            XCTAssertEqual(delegate.requests, ["pin"])
        }
    }

    // MARK: - Nothing covered

    func testAnUncoveredCaptureNeverLeavesByItself() throws {
        let outcomes: [(AutoRedactor.Outcome, String)] = [
            (.nothing, L("No sensitive text found")), (.failed, L("Text recognition failed, so nothing was redacted")),
            (.incomplete([]), L("Some text could only be read roughly. Check the result, then repeat the last action.")),
        ]
        for (outcome, notice) in outcomes {
            try withOverlay { controller, view, searches, delegate in
                view.performAutoRedact()
                controller.overlayViewDidRequestPin()
                searches.answer(0, outcome)
                XCTAssertEqual(delegate.requests, [])
                XCTAssertTrue(view.overlayErrorMessage?.contains(notice) == true)
                controller.overlayViewDidRequestPin()
                XCTAssertEqual(delegate.requests, ["pin"], "asked for again, it goes out as it is")
            }
        }
    }

    /// What was found is covered, but there can be more. That is for the user
    /// to see, not for whoever the capture was on its way to.
    func testACaptureReadOnlyRoughlyNeverLeavesByItself() throws {
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            searches.find(secret, roughly: true)
            XCTAssertEqual(delegate.requests, [])
            XCTAssertEqual(view.annotations.map(\.boundingRect), [secret], "the covers stay")
            XCTAssertEqual(view.overlayErrorMessage,
                           L("Some text could only be read roughly. Check the result, then repeat the last action."))
            controller.overlayViewDidRequestPin()
            XCTAssertEqual(delegate.requests, ["pin"], "asked for again, it goes out")
        }
        try withOverlay { _, view, searches, _ in
            view.performAutoRedact()
            searches.find(secret, roughly: true)
            XCTAssertEqual(view.overlayErrorMessage,
                           L("Some text could only be read roughly. Check the result before you share it."))
        }
    }

    func testAnEmptySearchIsReported() throws {
        let subjects: [(String, (OverlayView) -> Void)] = [
            ("No sensitive text found", { $0.performAutoRedact() }), ("No text found", { $0.performRedactAllText() }),
            ("No faces found", { $0.performRedactFaces() }), ("No people found", { $0.performRedactPeople() }),
        ]
        for (notice, search) in subjects {
            try withOverlay { _, view, searches, _ in
                search(view)
                searches.answer(0, .nothing)
                XCTAssertEqual(view.overlayErrorMessage, L(notice))
            }
        }
    }

    /// The part added while the search ran was not searched.
    func testASelectionEnlargedDuringTheSearchIsNotShared() throws {
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            view.applySelection(selection.insetBy(dx: -10, dy: -10))
            searches.find(secret)
            XCTAssertEqual(view.annotations.count, 1, "what was found is covered all the same")
            XCTAssertEqual(delegate.requests, [])
            XCTAssertEqual(view.overlayErrorMessage,
                           L("The selection changed during the search. Redact it again before you share it."))
        }
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            view.applySelection(selection.insetBy(dx: 10, dy: 10))
            searches.find(secret)
            XCTAssertEqual(delegate.requests, ["pin"], "a smaller part of what was searched is fine")
        }
    }

    // MARK: - Long searches

    /// After an update macOS prepares its text model for up to a minute. With
    /// nothing but a spinner that looks like a hang.
    func testALongSearchSaysThatItGoesOn() throws {
        try withOverlay { controller, view, searches, _ in
            view.performAutoRedact()
            view.redactions.onLongSearch?()
            XCTAssertEqual(view.overlayErrorMessage,
                           L("Still searching. The first time this can take a minute. Press Esc to cancel."))
            searches.find(secret)
            XCTAssertNil(view.overlayErrorMessage, "it goes with the search")

            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            view.redactions.onLongSearch?()
            XCTAssertEqual(view.overlayErrorMessage, L("Waiting for the redaction to finish. Press Esc to cancel."),
                           "another notice has its time first")
            press(escapeIn: view)
            XCTAssertEqual(view.overlayErrorMessage, L("Redaction cancelled"))
        }
    }

    func testOnlyASearchThatIsStillRunningIsALongOne() {
        let gate = RedactionGate()
        gate.usualTime = 0.05
        var answers: [(AutoRedactor.Outcome) -> Void] = []
        gate.redactor = { _, completion in
            answers.append(completion)
            return nil
        }
        let long = expectation(description: "still searching")
        long.assertForOverFulfill = false
        gate.onLongSearch = { long.fulfill() }
        gate.search(for: .init(subject: .faces, image: white(selection.size), imageBounds: selection, area: selection,
                               cover: .solid, color: .black)) { _ in true }
        wait(for: [long], timeout: 60)

        answers[0](.nothing)
        gate.onLongSearch = { XCTFail("it is over") }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    }

    // MARK: - Cancelling

    func testEscapeCancelsTheSearchBeforeTheCapture() throws {
        try withOverlay { controller, view, searches, delegate in
            view.performAutoRedact()
            controller.overlayViewDidRequestPin()
            press(escapeIn: view)
            XCTAssertEqual(view.overlayErrorMessage, L("Redaction cancelled"))
            searches.find(secret)
            XCTAssertEqual(delegate.requests, [], "neither the pin nor the end of the capture")
            XCTAssertTrue(view.annotations.isEmpty)
            press(escapeIn: view)
            XCTAssertEqual(delegate.requests, ["cancel"])
        }
    }

    // MARK: - What is searched

    func testASecondClickOnTheSameButtonDoesNotSearchTwice() throws {
        try withOverlay { _, view, searches, _ in
            view.performAutoRedact()
            view.performAutoRedact()
            XCTAssertEqual(searches.requests.count, 1)
            view.performRedactFaces()
            XCTAssertEqual(searches.requests.count, 2)
            searches.find(secret)
            view.performAutoRedact()
            XCTAssertEqual(searches.requests.count, 3, "once it is done it can be searched again")
        }
    }

    func testAutomaticRedactionUsesItsOwnCoverWhateverToolIsActive() throws {
        try withOverlay(["autoRedactCensorMode": CensorMode.blur.rawValue]) { _, view, searches, _ in
            view.currentTool = .arrow
            view.performAutoRedact()
            XCTAssertEqual(searches.requests.first?.cover, .blur)
        }
        try withOverlay(["censorMode": CensorMode.pixelate.rawValue]) { _, view, searches, _ in
            view.currentTool = .pixelate
            view.performAutoRedact()
            XCTAssertEqual(searches.requests.first?.cover, .solid, "the censor tool's style is not a choice for this")
        }
    }

    /// This display's screenshot is only a part of such a selection.
    func testASelectionOverTwoDisplaysIsSearchedWhole() throws {
        try withOverlay { _, view, searches, delegate in
            delegate.crossScreenImage = white(NSSize(width: 300, height: 120))
            view.performAutoRedact()
            let request = try XCTUnwrap(searches.requests.first)
            XCTAssertTrue(request.image === delegate.crossScreenImage)
            XCTAssertEqual(request.imageBounds, NSRect(x: 20, y: 30, width: 300, height: 120))

            view.censorText(in: secret, mode: .solid, color: .black)
            XCTAssertTrue(searches.requests.last?.image === view.screenshotImage, "a drag stays on its display")
        }
    }

    // MARK: - Double-click to copy

    /// The first click of a double-click draws something, which the copy takes
    /// back. A cover found between the clicks went with it.
    func testADoubleClickCopyKeepsWhatWasFoundBetweenTheClicks() throws {
        try withDefaults(settings) {
            let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            view.screenshotImage = white(NSSize(width: 400, height: 300))
            let delegate = OutputProbeDelegate()
            view.overlayDelegate = delegate
            view.applySelection(NSRect(x: 0, y: 0, width: 400, height: 300))
            let searches = Searches(of: view)
            view.currentTool = .number
            view.performAutoRedact()

            click(view, at: NSPoint(x: 300, y: 200), count: 1)
            XCTAssertEqual(view.annotations.map(\.tool), [.number])
            searches.find(secret)
            click(view, at: NSPoint(x: 300, y: 200), count: 2)

            XCTAssertEqual(delegate.requests.map(\.name), ["copy"])
            XCTAssertEqual(view.annotations.map(\.tool), [.pixelate], "without the number, with the cover")
            view.undo()
            XCTAssertTrue(view.annotations.isEmpty, "and the cover can still be undone")
        }
    }

    // MARK: - Smart marker

    /// Answers when the test says so, as text recognition does.
    @MainActor
    private final class MarkerReader {
        private(set) var completions: [([OCRTextObservation]) -> Void] = []
        init(_ marker: MarkerToolHandler) {
            marker.recognizeText = { [unowned self] _, completion in completions.append(completion) }
        }
        /// One line of text across the image, at a height of its own.
        func answer(_ index: Int, lineAt y: CGFloat) {
            completions[index]([OCRTextObservation(text: "text", boundingBox: CGRect(x: 0.1, y: y, width: 0.8, height: 0.1),
                                                   substringBounds: { _ in nil })])
        }
    }

    private func stroke(_ marker: MarkerToolHandler, in view: OverlayView, at y: CGFloat) -> Annotation? {
        let stroke = marker.start(at: NSPoint(x: 100, y: y), canvas: view)
        view.activeAnnotation = stroke
        marker.update(to: NSPoint(x: 200, y: y), shiftHeld: false, canvas: view)
        marker.update(to: NSPoint(x: 300, y: y), shiftHeld: false, canvas: view)
        marker.finish(canvas: view)
        return stroke
    }

    private func settle() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    /// Two full-screen captures in a row have the same selection.
    func testTheMarkerReadsTheTextOfEveryCaptureAnew() throws {
        try withDefaults(settings) {
            let bounds = NSRect(x: 0, y: 0, width: 400, height: 300)
            let view = OverlayView(frame: bounds)
            let smart = view.smartMarkerEnabled
            view.smartMarkerEnabled = true
            defer { view.smartMarkerEnabled = smart }
            let marker = try XCTUnwrap(view.toolHandlers[.marker] as? MarkerToolHandler)
            let reader = MarkerReader(marker)

            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)
            _ = stroke(marker, in: view, at: 160)
            reader.answer(0, lineAt: 0.5)
            settle()
            XCTAssertEqual(view.annotations.count, 1)
            XCTAssertEqual(Double(try XCTUnwrap(view.annotations.first).startPoint.y), 166.5, accuracy: 0.01,
                           "the stroke sits on the line")

            view.reset()
            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)
            view.smartMarkerEnabled = true
            _ = stroke(marker, in: view, at: 160)
            XCTAssertEqual(reader.completions.count, 2, "the lines of the capture before are not this one's")
        }
    }

    func testAStrokeOfAnEarlierCaptureIsDropped() throws {
        try withDefaults(settings) {
            let bounds = NSRect(x: 0, y: 0, width: 400, height: 300)
            let view = OverlayView(frame: bounds)
            let smart = view.smartMarkerEnabled
            view.smartMarkerEnabled = true
            defer { view.smartMarkerEnabled = smart }
            let marker = try XCTUnwrap(view.toolHandlers[.marker] as? MarkerToolHandler)
            let reader = MarkerReader(marker)

            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)
            _ = stroke(marker, in: view, at: 160)
            view.reset()
            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)
            view.smartMarkerEnabled = true
            let next = marker.start(at: NSPoint(x: 100, y: 100), canvas: view)
            view.activeAnnotation = next

            reader.answer(0, lineAt: 0.5)
            settle()
            XCTAssertTrue(view.annotations.isEmpty)
            XCTAssertTrue(view.undoStack.isEmpty)
            XCTAssertTrue(view.activeAnnotation === next, "the stroke being drawn now goes on")
        }
    }

    // MARK: - Translation

    private func translation(_ text: String) -> Annotation {
        let annotation = Annotation(tool: .translateOverlay, startPoint: NSPoint(x: 60, y: 60),
                                    endPoint: NSPoint(x: 140, y: 80), color: .white, strokeWidth: 0)
        annotation.text = text
        return annotation
    }

    func testOnlyTheLatestTranslationOfTheImageOnScreenIsShown() throws {
        try withDefaults(settings) {
            let bounds = NSRect(x: 0, y: 0, width: 400, height: 300)
            let view = OverlayView(frame: bounds)
            var answers: [([Annotation]) -> Void] = []
            view.translator = { _, _, _, _, _, completion in answers.append(completion) }
            func translate() {
                view.translateEnabled = true
                view.performTranslate(targetLang: "de")
            }
            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)

            translate()
            translate()
            answers[1]([translation("second")])
            answers[0]([translation("first")])
            XCTAssertEqual(view.annotations.compactMap(\.text), ["second"], "the slower first answer is out of date")

            translate()
            view.handleToolbarAction(.translate)
            answers[2]([translation("switched off")])
            XCTAssertTrue(view.annotations.isEmpty)

            translate()
            view.screenshotImage = white(bounds.size)
            answers[3]([translation("previous image")])
            XCTAssertTrue(view.annotations.isEmpty)
            XCTAssertFalse(view.translateEnabled, "its button must not stay lit for a translation that never comes")

            translate()
            view.reset()
            view.screenshotImage = white(bounds.size)
            view.applySelection(bounds)
            answers[4]([translation("previous capture")])
            XCTAssertTrue(view.annotations.isEmpty)
            XCTAssertTrue(view.undoStack.isEmpty)
        }
    }
}
