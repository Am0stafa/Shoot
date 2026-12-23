import AppKit
import XCTest

/// Placing overlays on the stage by hand.
@MainActor
final class VideoOverlayStageTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var playback: VideoEditorPlayback!
    private var stage: VideoStageView!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        open()
    }

    /// Studio around the document as it is now.
    private func open() {
        stage?.tearDown()
        playback?.tearDown()
        playback = VideoEditorPlayback(document: document)
        stage = VideoStageView(document: document, playback: playback)
        stage.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        stage.layoutSubtreeIfNeeded()
    }

    override func tearDown() async throws {
        stage?.tearDown()
        playback?.tearDown()
        document?.saveNow(synchronously: true)
        stage = nil
        playback = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Fixtures and the mouse

    /// Twice as wide as it is high, on a recording of 16 to 9.
    private func overlay(_ rect: CGRect = CGRect(x: 0.3, y: 0.3, width: 0.9 / 4, height: 0.2)) -> VideoOverlaySegment {
        VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0.5, duration: 3, mediaDuration: 0,
                            mediaSize: CGSize(width: 200, height: 100), rect: rect)
    }

    private func select(_ overlay: VideoOverlaySegment) {
        document.edit([.segments, .render]) { $0.overlays = [overlay] }
        document.select(.overlay(overlay.id))
        stage.layoutSubtreeIfNeeded()
    }

    /// A place in the recording, in the view that takes the mouse.
    private func point(_ x: CGFloat, _ y: CGFloat) throws -> NSPoint {
        let layout = try XCTUnwrap(stage.layoutForDisplay), scene = layout.sceneNormalized(forContent: CGPoint(x: x, y: y)), canvas = stage.canvasRectInOverlay
        return NSPoint(x: canvas.minX + scene.x * canvas.width, y: canvas.minY + scene.y * canvas.height)
    }

    private func drag(from start: NSPoint, to end: NSPoint) throws {
        for (type, place) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)),
                              (.leftMouseDragged, end), (.leftMouseUp, end)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: stage.overlay.convert(place, to: nil), modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                         eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: stage.overlay.mouseDown(with: event)
            case .leftMouseDragged: stage.overlay.mouseDragged(with: event)
            default: stage.overlay.mouseUp(with: event)
            }
        }
    }

    private func checkInside(_ rect: CGRect, _ name: String) {
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-9, dy: -1e-9).contains(rect), "\(name): \(rect)")
    }

    // MARK: Shape

    /// Width and height were cut one by one at the edges: a logo pushed into a
    /// corner was squashed, and stayed so when it was taken out of it.
    func testAnOverlayAtAnEdgeKeepsItsShape() throws {
        for isFramed in [false, true] {
            document.edit([.render]) { $0.look.frame.enabled = isFramed }
            for (x, y) in [(2.0, 0.5), (-1, 0.5), (0.5, 2), (0.5, -1), (1.2, 1.2), (-0.3, -0.3)] {
                let overlay = overlay(), name = "\(isFramed ? "framed, " : "")to \(x), \(y)"
                select(overlay)
                try drag(from: point(overlay.rect.midX, overlay.rect.midY), to: point(x, y))
                XCTAssertEqual(overlay.rect.width, 0.225, accuracy: 1e-6, name)
                XCTAssertEqual(overlay.rect.height, 0.2, accuracy: 1e-6, name)
                checkInside(overlay.rect, name)
                // As far as it goes, not a little before.
                if x > 1 { XCTAssertEqual(overlay.rect.maxX, 1, accuracy: 1e-6, name) }
                if y > 1 { XCTAssertEqual(overlay.rect.maxY, 1, accuracy: 1e-6, name) }
                if x < 0 { XCTAssertEqual(overlay.rect.minX, 0, accuracy: 1e-6, name) }
            }
        }
    }

    func testScalingAndNudgingAtAnEdgeKeepTheShape() throws {
        let corner = overlay(CGRect(x: 0.75, y: 0.78, width: 0.225, height: 0.2))
        select(corner)
        try drag(from: point(corner.rect.minX, corner.rect.minY), to: point(0.5, 0.55))
        XCTAssertGreaterThan(corner.rect.width, 0.4)
        XCTAssertEqual(corner.rect.width / corner.rect.height, 0.225 / 0.2, accuracy: 1e-6)
        checkInside(corner.rect, "larger")
        // Far larger than the picture, and far too small to take hold of.
        try drag(from: point(corner.rect.minX, corner.rect.minY), to: point(-9, -9))
        XCTAssertEqual(corner.rect.width, 1, accuracy: 1e-6, "as wide as the picture")
        XCTAssertEqual(corner.rect.width / corner.rect.height, 0.225 / 0.2, accuracy: 1e-6)
        try drag(from: point(corner.rect.minX, corner.rect.minY), to: point(corner.rect.midX - 0.001, corner.rect.midY - 0.001))
        try drag(from: point(corner.rect.minX, corner.rect.minY), to: point(corner.rect.midX - 0.001, corner.rect.midY - 0.001))
        XCTAssertEqual(corner.rect.width, VideoOverlaySegment.minSide, accuracy: 1e-6)
        XCTAssertEqual(corner.rect.width / corner.rect.height, 0.225 / 0.2, accuracy: 1e-6)

        let nudged = overlay(CGRect(x: 0.77, y: 0.3, width: 0.225, height: 0.2))
        select(nudged)
        for _ in 0..<4 { XCTAssertTrue(stage.overlay.nudgeSelection(keyCode: 124, shift: true)) }
        XCTAssertEqual(nudged.rect.maxX, 1, accuracy: 1e-6)
        XCTAssertEqual(nudged.rect.width, 0.225, accuracy: 1e-6)
    }

    /// The same goes for the texts and blurs beside it.
    func testATextOrABlurMovedToAnEdgeKeepsItsSize() throws {
        document.edit([.render]) { $0.look.frame.enabled = true }
        let rect = CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2)
        let text = VideoTextSegment(startTime: 0, endTime: 3, rect: rect), blur = VideoCensorSegment(startTime: 0, endTime: 3, rect: rect)
        document.edit([.segments, .render]) { $0.texts = [text]; $0.censors = [blur] }
        for (selection, now) in [(VideoSelection.text(text.id), { text.rect }), (.censor(blur.id), { blur.rect })] {
            document.select(selection)
            stage.layoutSubtreeIfNeeded()
            try drag(from: point(0.45, 0.4), to: point(1.4, 1.4))
            XCTAssertEqual(now().width, 0.3, accuracy: 1e-6, "\(selection)")
            XCTAssertEqual(now().height, 0.2, accuracy: 1e-6, "\(selection)")
            XCTAssertEqual(now().maxX, 1, accuracy: 1e-6, "\(selection)")
        }
    }

    // MARK: Keyframes

    /// During a freeze the recording stands still and an overlay plays on. A
    /// keyframe set there landed where the freeze begins, each on the last.
    func testKeyframesSetDuringAFreezeStayWhereTheyWereSet() async throws {
        let start = CGRect(x: 0.05, y: 0.65, width: 0.225, height: 0.2)
        let overlay = overlay(start), file = try XCTUnwrap(document.projectMediaURL(overlay.fileName))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try InsertFixture.picture(.red, size: overlay.mediaSize, to: file)
        overlay.fadeIn = 0
        overlay.keyframes = [VideoKeyframe(time: 0, value: .identity, easing: .linear)]
        document.edit([.segments, .timing, .render]) { project in
            project.overlays = [overlay]
            project.freezes = [VideoFreezeSegment(atTime: 1, holdDuration: 1)]
        }
        open()
        document.select(.overlay(overlay.id))

        for (time, before, after) in [(1.2, start.midX, 0.45), (1.8, 0.45, 0.75)] {
            playback.seek(toComposition: time)
            XCTAssertEqual(playback.currentSourceTime, 1, accuracy: 0.001, "the recording waits")
            XCTAssertEqual(playback.localTime(of: overlay), time - 0.5, accuracy: 0.001)
            try drag(from: point(before, start.midY), to: point(after, start.midY))
        }
        XCTAssertEqual(overlay.keyframes.map { ($0.time * 1000).rounded() / 1000 }, [0, 0.7, 1.3])
        // Next and Previous Keyframe, and a click on one in the timeline.
        playback.seek(toSource: 0.2)
        for key in overlay.keyframes {
            playback.seek(to: key.time, of: overlay)
            XCTAssertEqual(playback.localTime(of: overlay), key.time, accuracy: 0.001)
            XCTAssertEqual(playback.currentCompositionTime, 0.5 + key.time, accuracy: 0.001)
        }
        // What was put there is there, in the preview and in the file.
        let places = [(1.2, 0.45), (1.8, 0.75), (2.5, 0.75)]
        let movie = try InsertFixture.shots(try await InsertFixture.export(document, "high", to: directory))
        for (time, x) in places {
            let box = CGRect(x: x - start.width / 2, y: start.minY, width: start.width, height: start.height)
            for (shot, name) in [(try XCTUnwrap(InsertFixture.preview(document, at: [time]).first), "preview"),
                                 (try XCTUnwrap(movie.last { $0.time <= time + 0.001 }), "file")] {
                XCTAssertEqual(shot.mark(in: box), .red, "\(name) at \(time) s")
                XCTAssertEqual(shot.mark(in: start), .recording, "\(name) at \(time) s")
            }
        }
    }

    // MARK: The project file

    /// Exports work on a decoded copy: a long, flat banner or a thin line was
    /// thicker in the file than on the stage.
    func testAnOverlaysPlaceSurvivesTheProjectFile() throws {
        for rect in [CGRect(x: 0.05, y: 0.9, width: 0.9, height: 0.02), CGRect(x: 0.4, y: 0.1, width: 0.012, height: 0.7),
                     CGRect(x: 0.775, y: 0.8, width: 0.225, height: 0.2), CGRect(x: 0.95, y: 0.95, width: 0.05, height: 0.05)] {
            document.edit([.segments, .render]) { $0.overlays = [self.overlay(rect)] }
            XCTAssertEqual(try XCTUnwrap(document.project.copy()).overlays.first?.rect, rect)
        }
        // Damaged ones still open.
        for (rect, wanted) in [(CGRect(x: 0.9, y: 0.2, width: 0.4, height: 0.2), CGRect(x: 0.6, y: 0.2, width: 0.4, height: 0.2)),
                               (CGRect(x: 0, y: 0, width: 2, height: 1), CGRect(x: 0, y: 0.25, width: 1, height: 0.5)),
                               (CGRect(x: 0.2, y: 0.2, width: 0, height: 0.3), CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3))] {
            let placed = VideoOverlaySegment.clampedRect(rect)
            for (value, other) in [(placed.minX, wanted.minX), (placed.minY, wanted.minY), (placed.width, wanted.width), (placed.height, wanted.height)] {
                XCTAssertEqual(value, other, accuracy: 1e-9, "\(rect)")
            }
        }
    }

    // MARK: Replace Media

    func testOtherMediaKeepsItsOwnShapeInTheOldPlace() throws {
        let content = document.contentSize
        for (width, height) in [(200.0, 100.0), (100, 100), (90, 160), (1000, 40)] {
            let overlay = overlay(), old = overlay.rect
            overlay.replaceMedia(with: VideoMediaInfo(kind: .image, size: CGSize(width: width, height: height)), fileName: "b.png",
                                 displayName: "Logo.png", contentSize: content)
            let shape = overlay.rect.width * content.width / (overlay.rect.height * content.height)
            XCTAssertEqual(shape, width / height, accuracy: 1e-6)
            XCTAssertEqual(overlay.rect.midX, old.midX, accuracy: 1e-6)
            XCTAssertEqual(overlay.rect.midY, old.midY, accuracy: 1e-6)
            XCTAssertTrue(old.insetBy(dx: -1e-9, dy: -1e-9).contains(overlay.rect), "covers nothing it didn't cover")
            XCTAssertEqual(max(overlay.rect.width / old.width, overlay.rect.height / old.height), 1, accuracy: 1e-6, "as large as it can be")
            XCTAssertEqual([overlay.fileName, overlay.displayName], ["b.png", "Logo.png"])
            XCTAssertEqual(overlay.duration, 3)
        }
    }

    /// The preview moved towards a keyframe that a file no longer had.
    func testAShorterMovieInItsPlaceMovesAsBefore() throws {
        let overlay = overlay()
        let keys = [VideoKeyframe(time: 0.5, value: .identity), VideoKeyframe(time: 2.5, value: .init(offset: CGPoint(x: 0.4, y: 0)))]
        overlay.keyframes = keys
        overlay.replaceMedia(with: VideoMediaInfo(kind: .video, duration: 1.4, size: CGSize(width: 200, height: 100)), fileName: "b.mov",
                             displayName: "b.mov", contentSize: document.contentSize)
        XCTAssertEqual(overlay.duration, 1.4)
        document.edit([.segments, .render]) { $0.overlays = [overlay] }
        let file = try XCTUnwrap(document.project.copy()?.overlays.first)
        for time in stride(from: 0, through: 1.4, by: 0.1) {
            let wanted = try XCTUnwrap(VideoKeyframes.sample(keys, at: time)).offset.x
            XCTAssertEqual(overlay.transform(atLocal: time).offset.x, wanted, accuracy: 1e-9)
            XCTAssertEqual(file.transform(atLocal: time).offset.x, wanted, accuracy: 1e-9)
        }
        XCTAssertEqual(overlay.keyframes.map(\.time), [0.5, 1.4], "nothing left past its end")
    }

    // MARK: The arrow keys

    /// Each repeat of an arrow key held down was a step to undo, and only 200 are
    /// kept: moving one picture a little pushed out everything done before.
    func testAnArrowKeyHeldDownIsOneStep() async throws {
        let picture = overlay(), line = Annotation(tool: .line, startPoint: .zero, endPoint: NSPoint(x: 90, y: 60), color: .red, strokeWidth: 4)
        let drawing = VideoAnnotationSegment(startTime: 0.5, endTime: 3, canvasSize: CGSize(width: 320, height: 180),
                                             annotationData: try XCTUnwrap(AnnotationSerializer.encode([line])))
        document.edit([.segments, .render]) { ($0.overlays, $0.annotations) = ([picture], [drawing]) }
        func nudge(_ key: UInt16 = 124) { XCTAssertTrue(stage.overlay.nudgeSelection(keyCode: key, shift: false)) }
        for selection in [VideoSelection.overlay(picture.id), .annotation(drawing.id)] {
            let first = document.project.encoded()
            document.edit([.render]) { $0.fadeIn += 0.1 }
            let before = document.project.encoded()
            document.select(selection)
            stage.layoutSubtreeIfNeeded()
            for repeated in 0..<250 { nudge(repeated % 50 < 30 ? 124 : 123) }
            let after = document.project.encoded()
            XCTAssertNotEqual(after, before)
            document.undo()
            XCTAssertEqual(document.project.encoded(), before, "\(selection)")
            document.redo()
            XCTAssertEqual(document.project.encoded(), after)

            // Whatever happens in between ends it, and so does a while without a key.
            nudge()
            document.undo()
            XCTAssertEqual(document.project.encoded(), after)
            nudge()
            document.edit([.render]) { $0.fadeOut += 0.1 }
            let changed = document.project.encoded()
            nudge()
            let nudged = document.project.encoded()
            try await Task.sleep(nanoseconds: 1_600_000_000)
            nudge()
            for state in [nudged, changed] {
                document.undo()
                XCTAssertEqual(document.project.encoded(), state, "\(selection)")
            }
            for _ in 0..<3 { document.undo() }
            XCTAssertEqual(document.project.encoded(), before, "\(selection)")
            document.undo()
            XCTAssertEqual(document.project.encoded(), first, "\(selection): what was done before is still there")
        }

        // At the edge a press moves nothing. The next one, away from it, is a step.
        let atEdge = overlay(CGRect(x: 0.775, y: 0.3, width: 0.225, height: 0.2))
        select(atEdge)
        let before = document.project.encoded()
        nudge()
        XCTAssertEqual(document.project.encoded(), before)
        nudge(123)
        XCTAssertLessThan(try XCTUnwrap(document.project.overlays.first).rect.minX, 0.775)
        document.undo()
        XCTAssertEqual(document.project.encoded(), before)
    }
}
