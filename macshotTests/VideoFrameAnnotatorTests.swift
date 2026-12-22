import Cocoa
import XCTest

/// Annotate Frame: what is drawn there has to reach the video as it looks in
/// that window.
@MainActor
final class VideoFrameAnnotatorTests: XCTestCase {
    private let settings: [String: Any?] = [
        "beautifyEnabled": false, "effectsPreset": nil, "autoRedactCensorMode": nil, "censorMode": nil, "rememberLastTool": false,
        "overlayToolShortcuts": nil, "uploadConfirmEnabled": false, "enabledTools": nil, "knownToolRawValues": nil, "enabledActions": nil, "knownActionTags": nil,
    ]
    private let secret = NSRect(x: 60, y: 60, width: 80, height: 20)

    /// The window without a window, and what it handed back.
    @MainActor
    private final class Session {
        let view: VideoFrameCanvas
        private(set) var results: [[Annotation]?] = []
        private(set) var annotator: VideoFrameAnnotator!
        /// Stands in for the search and answers when the test says so.
        private(set) var searches: [(request: AutoRedactor.Request, answer: (AutoRedactor.Outcome) -> Void)] = []

        init(size: NSSize = NSSize(width: 240, height: 180)) {
            view = VideoFrameCanvas(frame: NSRect(origin: .zero, size: size))
            view.screenshotImage = ImageProbe.solidImage(width: Int(size.width), height: Int(size.height), color: .white)
            view.applySelection(NSRect(origin: .zero, size: size))
            annotator = VideoFrameAnnotator(windowlessFor: view) { [unowned self] in results.append($0) }
            view.redactions.redactor = { [unowned self] request, completion in
                searches.append((request, completion))
                return nil
            }
        }

        /// As Done and Return do.
        func done() { annotator.overlayViewDidRequestQuickSave() }

        func find(_ place: NSRect, search index: Int = 0) {
            let censor = Annotation(tool: .pixelate, startPoint: place.origin, endPoint: NSPoint(x: place.maxX, y: place.maxY),
                                    color: .black, strokeWidth: 0)
            censor.censorMode = .solid
            censor.sourceImage = searches[index].request.image
            censor.sourceImageBounds = searches[index].request.imageBounds
            censor.bakePixelate()
            searches[index].answer(.found([censor]))
        }
    }

    // MARK: A redaction that is still searching

    func testDoneWaitsForWhatARedactionFinds() throws {
        try withDefaults(settings) {
            let session = Session()
            session.view.performAutoRedact()
            session.done()
            XCTAssertTrue(session.results.isEmpty, "the drawing went into the video without its covers")
            session.find(secret)
            XCTAssertEqual(session.results.count, 1)
            let drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
            XCTAssertEqual(drawing.map(\.tool), [.pixelate])
            XCTAssertEqual(drawing.first?.boundingRect, secret)
            session.done()
            XCTAssertEqual(session.results.count, 1, "handed back once")
        }
    }

    func testDoneAfterASearchThatFoundNothingIsAskedForAgain() {
        withDefaults(settings) {
            let session = Session()
            session.view.performAutoRedact()
            session.done()
            session.searches[0].answer(.nothing)
            XCTAssertTrue(session.results.isEmpty)
            XCTAssertTrue(session.view.overlayErrorMessage?.hasPrefix(L("No sensitive text found")) == true)
            session.done()
            XCTAssertEqual(session.results.count, 1)
        }
    }

    func testClosingDuringASearchAsksFirst() {
        withDefaults(settings) {
            let session = Session()
            XCTAssertFalse(session.annotator.closeNeedsConfirmation(), "nothing drawn yet")
            session.view.performAutoRedact()
            XCTAssertTrue(session.annotator.closeNeedsConfirmation())
            session.view.cancelRedactions()
            XCTAssertFalse(session.annotator.closeNeedsConfirmation())
        }
    }

    // MARK: Censors

    /// One whose cover was never made, or was taken away, hides nothing once it
    /// is saved: a video has no picture to make it from.
    func testEveryCensorLeavesWithItsCover() throws {
        try withDefaults(settings) {
            let session = Session()
            let censor = Annotation(tool: .pixelate, startPoint: secret.origin, endPoint: NSPoint(x: secret.maxX, y: secret.maxY),
                                    color: .black, strokeWidth: 0)
            censor.censorMode = .solid
            session.view.annotations = [censor]
            session.done()
            let drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
            XCTAssertNotNil(drawing.first?.bakedBlurNSImage)
        }
    }

    // MARK: What the canvas offers

    /// A drawing in the video holds what was drawn, over the video's own
    /// picture. The other tools of the screenshot editor did nothing here, or
    /// showed what the video never gets.
    func testItOffersWhatADrawingCanHold() {
        withDefaults(settings) {
            let view = Session().view, buttons = view.bottomButtons + view.rightButtons
            let tools = buttons.compactMap { button -> AnnotationTool? in
                if case .tool(let tool) = button.action { return tool }
                return nil
            }
            XCTAssertEqual(tools, [.select, .pencil, .line, .arrow, .rectangle, .ellipse, .marker, .text, .number,
                                   .pixelate, .highlight, .loupe, .stamp, .colorSampler, .measure])
            XCTAssertEqual(buttons.dropFirst(tools.count).map { String(describing: $0.action) }, ["color", "undo", "redo"])
        }
    }

    /// Also not by a key that the user gave to one of them.
    func testNoKeyReachesTheRest() {
        withDefaults(settings) {
            defer {
                UserDefaults.standard.removeObject(forKey: "overlayToolShortcuts")
                ToolShortcutManager.setKey("", for: .crop)
            }
            let session = Session(), view = session.view, picture = view.screenshotImage, area = view.selectionRect
            for action in ToolShortcutManager.Action.allCases {
                UserDefaults.standard.removeObject(forKey: "overlayToolShortcuts")
                ToolShortcutManager.setKey("c", for: action)
                view.currentTool = .select
                view.keyDown(with: TestKeyEvent.keyDown(characters: "c", keyCode: TestKeyEvent.Code.c))
                XCTAssertTrue(view.screenshotImage === picture && view.selectionRect == area, "\(action) changed the frame")
                XCTAssertFalse(view.beautifyEnabled || view.showBeautifyInOptionsRow || view.translateEnabled || view.effectsActive, "\(action)")
                XCTAssertNotEqual(view.currentTool, .crop, "there is no button to leave Crop with")
                XCTAssertNil(view.overlayErrorMessage, "\(action)")
                XCTAssertTrue(session.results.isEmpty, "\(action)")
            }
            // Where Crop is not there, its key belongs to the tool that also has it.
            UserDefaults.standard.removeObject(forKey: "overlayToolShortcuts")
            ToolShortcutManager.setKey("a", for: .crop)
            view.currentTool = .select
            view.keyDown(with: TestKeyEvent.keyDown(characters: "a", keyCode: TestKeyEvent.Code.a))
            XCTAssertEqual(view.currentTool, .arrow)
        }
    }

    /// It closed the window and copied nothing.
    func testCopyWithNothingSelectedDoesNotFinish() {
        withDefaults(settings) {
            let session = Session()
            XCTAssertTrue(session.view.performKeyEquivalent(with: TestKeyEvent.keyDown(characters: "c", keyCode: TestKeyEvent.Code.c, modifiers: .command)))
            XCTAssertTrue(session.results.isEmpty)
            session.view.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey))
            XCTAssertEqual(session.results.count, 1, "Return does")
        }
    }

    /// What the last screenshot was given is not part of the video.
    func testTheFrameLooksAsInTheVideo() {
        var changed = settings
        changed["beautifyEnabled"] = true
        changed["effectsPreset"] = ImageEffectPreset.allCases.last?.rawValue
        changed["effectsBrightness"] = 0.3
        changed["effectsSaturation"] = 0.1
        withDefaults(changed) {
            XCTAssertTrue(EditorView().effectsActive && EditorView().beautifyEnabled)
            let view = Session().view
            XCTAssertFalse(view.effectsActive)
            XCTAssertFalse(view.beautifyEnabled)
            XCTAssertEqual(UserDefaults.standard.double(forKey: "effectsBrightness"), 0.3, accuracy: 1e-6, "still there for the next screenshot")
            XCTAssertTrue(UserDefaults.standard.bool(forKey: "beautifyEnabled"))
        }
    }

    // MARK: Where things lie

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func box(_ rect: NSRect, _ tool: AnnotationTool = .filledRectangle) -> Annotation {
        Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 0)
    }

    /// The canvas grew for a pasted picture and moved everything on it, while
    /// the drawing kept its old size: in the video, a censor no longer covered
    /// what it was drawn over.
    func testAPastedPictureMovesNothing() throws {
        try withDefaults(settings) {
            let frame = NSRect(x: 0, y: 0, width: 240, height: 180)
            for (size, wanted) in [(NSSize(width: 60, height: 30), NSSize(width: 60, height: 30)),
                                   (NSSize(width: 960, height: 180), NSSize(width: 240, height: 45)),
                                   (NSSize(width: 90, height: 900), NSSize(width: 18, height: 180))] {
                let session = Session(), view = session.view
                view.annotations = [box(secret)]
                view.addCaptureImage(ImageProbe.solidImage(width: Int(size.width), height: Int(size.height)))
                XCTAssertEqual(view.selectionRect, frame)
                XCTAssertEqual(view.annotations.first?.boundingRect, secret)
                let place = try XCTUnwrap(view.annotations.last).boundingRect
                XCTAssertEqual(place.width, wanted.width, accuracy: 1e-6)
                XCTAssertEqual(place.height, wanted.height, accuracy: 1e-6)
                XCTAssertEqual(place.midX, frame.midX, accuracy: 1e-6)
                XCTAssertEqual(place.midY, frame.midY, accuracy: 1e-6)
            }
        }
    }

    /// The same with an emoji: anything dragged over an edge moved the rest.
    func testACensorHidesTheSamePlaceInTheVideo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let canvas = VideoAnnotationSegment.canvasSize(forContent: document.contentSize), hidden = NSRect(x: 200, y: 20, width: 60, height: 40)
        var drawing: [Annotation] = []
        try withDefaults(settings) {
            let session = Session(size: canvas), view = session.view
            let emoji = box(NSRect(x: 100, y: 120, width: 30, height: 30), .stamp)
            emoji.stampImage = ImageProbe.solidImage(width: 30, height: 30, color: InsertFixture.Mark.magenta.color)
            view.annotations = [box(hidden), emoji, box(NSRect(x: 20, y: 30, width: 40, height: 40))]
            view.addCaptureImage(ImageProbe.solidImage(width: 40, height: 60, color: InsertFixture.Mark.blue.color))
            view.currentTool = .select
            view.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 40, y: 50)))
            view.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 25, y: 35)))
            view.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 5, y: 20)))
            view.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 5, y: 20)))
            session.done()
            drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
        }
        XCTAssertLessThan(drawing.map(\.boundingRect.minX).min() ?? 0, -5, "one is over the edge")
        let segment = VideoAnnotationSegment(startTime: 0, endTime: 2, canvasSize: canvas, annotationData: try XCTUnwrap(AnnotationSerializer.encode(drawing)))
        document.edit([.segments, .render]) { $0.annotations = [segment] }
        let shot = try XCTUnwrap(try InsertFixture.preview(document, at: [1]).first)
        func mark(_ x: CGFloat, _ y: CGFloat) -> InsertFixture.Mark? { InsertFixture.Mark(shot.color(x / canvas.width, 1 - y / canvas.height)) }
        for (x, y) in [(204, 24), (256, 24), (204, 56), (256, 56), (230, 40)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(mark(x, y), .black, "hidden at \(x), \(y)")
        }
        for (x, y) in [(194, 40), (266, 40), (230, 14), (230, 66)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(mark(x, y), .recording, "not hidden at \(x), \(y)")
        }
        XCTAssertEqual(mark(160, 70), .blue, "the picture, in the middle of the frame")
        XCTAssertEqual(mark(10, 20), .black, "what is left of the dragged box")
    }

    // MARK: Closing

    private func mouseClick(_ point: NSPoint, in view: OverlayView) {
        view.mouseDown(with: mouse(.leftMouseDown, point))
        view.mouseUp(with: mouse(.leftMouseUp, point))
    }

    /// Types a text on the canvas and leaves its box open.
    private func type(_ text: String, in view: OverlayView) throws {
        view.currentTool = .text
        mouseClick(NSPoint(x: 60, y: 90), in: view)
        try XCTUnwrap(view.textEditView).insertText(text, replacementRange: NSRange(location: 0, length: 0))
    }

    private func draw(in view: OverlayView) {
        let arrow = box(NSRect(x: 40, y: 40, width: 50, height: 50), .arrow)
        view.annotations.append(arrow)
        view.undoStack.append(.added(arrow))
    }

    /// Closed with nothing else drawn, a text went without a question.
    func testATextStillBeingTypedIsAskedAbout() throws {
        try withDefaults(settings) {
            let session = Session()
            try type("Step 1", in: session.view)
            XCTAssertTrue(session.annotator.closeNeedsConfirmation())
            session.done()
            XCTAssertEqual(session.results.first??.map(\.text), ["Step 1"])
        }
    }

    /// The editor closed and left this window open. Done then added nothing.
    func testTheEditorStaysOpenForADrawing() throws {
        try withDefaults(settings) {
            let editor = VideoEditorWindowController(window: nil)
            XCTAssertTrue(editor.windowShouldClose(NSWindow()), "nothing is being drawn")

            let untouched = Session()
            editor.annotator = untouched.annotator
            XCTAssertTrue(editor.windowShouldClose(NSWindow()))
            XCTAssertEqual(untouched.results.count, 1, "closed as well")
            XCTAssertNil(untouched.results.first ?? nil)

            for isTyped in [false, true] {
                let session = Session()
                editor.annotator = session.annotator
                if isTyped { try type("Step 1", in: session.view) } else { draw(in: session.view) }
                XCTAssertFalse(editor.windowShouldClose(NSWindow()))
                XCTAssertTrue(session.results.isEmpty)
                session.done()
                XCTAssertEqual(session.results.first??.map(\.tool), [isTyped ? .text : .arrow], "and Done still adds it")
                XCTAssertTrue(editor.windowShouldClose(NSWindow()))
            }
        }
    }

    /// Quit asks nothing, and dropped it.
    func testQuitKeepsWhatWasDrawn() throws {
        try withDefaults(settings) {
            let session = Session()
            session.annotator.macshotWillQuit()
            XCTAssertTrue(session.results.isEmpty, "nothing drawn")
            draw(in: session.view)
            try type("Step 1", in: session.view)
            session.annotator.macshotWillQuit()
            XCTAssertEqual(session.results.first??.map(\.tool), [.arrow, .text])
            session.annotator.macshotWillQuit()
            XCTAssertEqual(session.results.count, 1)

            let searching = Session()
            draw(in: searching.view)
            searching.view.performAutoRedact()
            searching.annotator.macshotWillQuit()
            XCTAssertTrue(searching.results.isEmpty, "never without the covers it waits for")

            let emptied = Session()
            draw(in: emptied.view)
            emptied.view.annotations = []
            emptied.annotator.macshotWillQuit()
            XCTAssertTrue(emptied.results.isEmpty, "the drawing it was stays")
        }
    }

    // MARK: Loupes

    /// The lens was white in the video: its picture stayed behind with the frame.
    func testALoupeShowsInTheVideoWhatItMagnified() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let canvas = CGSize(width: 320, height: 180)
        /// The video with the loupe that `gesture` draws on a frame of `scale`
        /// pixels per point, red up to the middle and blue from there.
        func shown(scale: CGFloat, over covers: [Annotation] = [], _ gesture: [NSPoint]) throws -> InsertFixture.Shot {
            let frame = try XCTUnwrap(ImageProbe.makeImage(width: Int(320 * scale), height: Int(180 * scale)) { context in
                for (index, mark) in [InsertFixture.Mark.red, .blue].enumerated() {
                    context.setFillColor(mark.color)
                    context.fill(CGRect(x: 160 * scale * CGFloat(index), y: 0, width: 160 * scale, height: 180 * scale))
                }
            }.backingCGImage)
            var drawing: [Annotation] = []
            try withDefaults(settings) {
                let session = Session(size: canvas), view = session.view
                view.screenshotImage = NSImage(cgImage: frame, size: canvas)
                view.annotations = covers
                view.currentTool = .loupe
                view.currentLoupeSize = 80
                view.currentLoupeMagnification = 2
                view.mouseDown(with: mouse(.leftMouseDown, gesture[0]))
                for point in gesture.dropFirst() { view.mouseDragged(with: mouse(.leftMouseDragged, point)) }
                view.mouseUp(with: mouse(.leftMouseUp, gesture[gesture.count - 1]))
                session.done()
                drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
            }
            let loupe = try XCTUnwrap(drawing.last { $0.tool == .loupe })
            XCTAssertEqual(loupe.bakedBlurNSImage?.backingCGImage?.width, Int(80 * scale), "as sharp as the frame")
            let segment = VideoAnnotationSegment(startTime: 0, endTime: 2, canvasSize: canvas,
                                                 annotationData: try XCTUnwrap(VideoAnnotationSegment.data(for: drawing)), entrance: .none, exit: .none)
            document.edit([.segments, .render]) { $0.annotations = [segment] }
            return try XCTUnwrap(try InsertFixture.preview(document, at: [1]).first)
        }
        func mark(_ shot: InsertFixture.Shot, _ x: CGFloat, _ y: CGFloat) -> InsertFixture.Mark? {
            InsertFixture.Mark(shot.color(x / canvas.width, 1 - y / canvas.height))
        }
        let drag = [NSPoint(x: 164, y: 40), NSPoint(x: 230, y: 110), NSPoint(x: 240, y: 120)]
        for scale in [1, 2] as [CGFloat] {
            // A click: it magnifies what is under it. The two colors meet 10
            // points beside its middle, and 20 in the lens.
            let placed = try shown(scale: scale, [NSPoint(x: 150, y: 90)])
            XCTAssertEqual(mark(placed, 125, 90), .red)
            XCTAssertEqual(mark(placed, 166, 90), .red)
            XCTAssertEqual(mark(placed, 176, 90), .blue)
            XCTAssertEqual(mark(placed, 220, 40), .recording, "beside the lens")
            // A drag takes the lens away from the spot: they meet 8 beside its middle.
            let rooted = try shown(scale: scale, drag)
            XCTAssertEqual(mark(rooted, 226, 120), .red)
            XCTAssertEqual(mark(rooted, 238, 120), .blue)
        }
        // Beside the spot itself: a press on it would take hold of it.
        let hiding = try shown(scale: 2, over: [box(NSRect(x: 176, y: 20, width: 40, height: 40))], drag)
        XCTAssertEqual(mark(hiding, 270, 120), .black, "what is hidden at the spot is hidden in the lens")
        XCTAssertEqual(mark(hiding, 216, 120), .red, "beside it")
        XCTAssertEqual(mark(hiding, 250, 120), .blue, "beside it")
    }

    /// The file of a screenshot holds the image, and a lens saved with it would
    /// show what a redaction hides there.
    func testAScreenshotKeepsNoLens() throws {
        let loupe = Annotation(tool: .loupe, startPoint: .zero, endPoint: NSPoint(x: 80, y: 80), color: .black, strokeWidth: 80)
        loupe.bakedBlurNSImage = ImageProbe.solidImage(width: 80, height: 80)
        let screenshot = try XCTUnwrap(AnnotationSerializer.encode([loupe])), drawing = try XCTUnwrap(VideoAnnotationSegment.data(for: [loupe]))
        XCTAssertNil(AnnotationSerializer.decode(screenshot)?.first?.bakedBlurNSImage)
        XCTAssertNotNil(AnnotationSerializer.decode(drawing)?.first?.bakedBlurNSImage)
    }
}
