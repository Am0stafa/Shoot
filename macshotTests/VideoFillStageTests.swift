import AppKit
import XCTest

/// Working on the preview while the recording fills the canvas: a handle is
/// around what it changes, wherever the window is at the playhead, and what is
/// dragged stays under the mouse.
@MainActor
final class VideoFillStageTests: XCTestCase {
    private var directory: URL!
    private var take: FilledTakeFixture!
    private var playback: VideoEditorPlayback!
    private var stage: VideoStageView!
    private var window: NSWindow!
    private var document: VideoEditorDocument { take.document }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        take = try await FilledTakeFixture.make(in: directory, stops: [.init(time: 0, x: 0.2), .init(time: 3, x: 0.8, y: 0.6)])
        take.fill()
        playback = VideoEditorPlayback(document: document)
        stage = VideoStageView(document: document, playback: playback)
        // The canvas is as large on the stage as in the file: 202 by 360.
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 416), styleMask: .titled, backing: .buffered, defer: true)
        stage.frame = window.contentLayoutRect
        window.contentView?.addSubview(stage)
        stage.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.size, NSSize(width: 202, height: 360))
    }

    override func tearDown() async throws {
        stage?.tearDown()
        playback?.tearDown()
        window?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        take?.document.saveNow(synchronously: true)
        stage = nil; playback = nil; window = nil; take = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var overlay: VideoStageOverlay { stage.overlay }
    private var canvas: NSRect { stage.canvasRectInOverlay }

    /// A rectangle of the overlay in the canvas's pixels.
    private func onCanvas(_ rect: CGRect?) -> CGRect? { rect?.offsetBy(dx: -canvas.minX, dy: -canvas.minY) }

    /// The window's left edge at the playhead.
    private func edge() throws -> CGFloat {
        let path = try XCTUnwrap(playback.planner.shownPath(options: playback.options))
        return path.origin(at: playback.currentSourceTime).x
    }

    private func press(_ view: NSView, _ type: NSEvent.EventType, at point: NSPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: view.mouseDragged(with: event)
        }
    }

    /// Drags in a few steps, like a hand.
    private func drag(_ view: NSView, from start: NSPoint, by way: CGSize, release: Bool = true) throws {
        try press(view, .leftMouseDown, at: start)
        for step in 1...4 {
            try press(view, .leftMouseDragged, at: NSPoint(x: start.x + way.width * CGFloat(step) / 4, y: start.y + way.height * CGFloat(step) / 4))
        }
        if release { try press(view, .leftMouseUp, at: NSPoint(x: start.x + way.width, y: start.y + way.height)) }
    }

    private func assertEqual(_ a: CGRect?, _ b: CGRect, within accuracy: CGFloat = 0.6, _ message: String = "", line: UInt = #line) throws {
        let a = try XCTUnwrap(a, line: line)
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.maxX, b.maxX), (a.maxY, b.maxY)] {
            XCTAssertEqual(x, y, accuracy: accuracy, "\(message) \(a) against \(b)", line: line)
        }
    }

    // MARK: On the recording

    func testACensorIsWorkedOnWhereItShowsAtThePlayhead() async throws {
        // One beside each place where the window rests.
        let left = VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.15, y: 0.4, width: 0.1, height: 0.2), style: .solid, fadeIn: 0, fadeOut: 0)
        let right = VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.75, y: 0.4, width: 0.1, height: 0.2), style: .solid, fadeIn: 0, fadeOut: 0)
        document.edit([.render, .segments]) { $0.censors = [left, right] }
        var edges: [CGFloat] = []
        for (time, id) in [(1.0, left.id), (5.0, right.id)] {
            func rect() throws -> CGRect { try XCTUnwrap(document.project.censors.first { $0.id == id }).rect }
            playback.seek(toSource: time)
            document.select(.censor(id))
            edges.append(try edge())
            // Around the pixels it hides.
            let picture = try await take.picture(at: time)
            let hidden = try XCTUnwrap(FilledTakeFixture.box(in: picture) { $0.allSatisfy { $0 < 20 } })
            try assertEqual(onCanvas(overlay.selectionRect), hidden, within: 1.6)

            let start = try XCTUnwrap(overlay.selectionRect), before = try rect()
            try drag(overlay, from: NSPoint(x: start.midX, y: start.midY), by: CGSize(width: 24, height: -30))
            try assertEqual(overlay.selectionRect, start.offsetBy(dx: 24, dy: -30))
            try assertEqual(rect().applying(CGAffineTransform(scaleX: 640, y: 360)),
                            before.offsetBy(dx: 24.0 / 640, dy: -30.0 / 360).applying(CGAffineTransform(scaleX: 640, y: 360)))
            // By a corner: the one across from it stays.
            try drag(overlay, from: NSPoint(x: start.maxX + 24, y: start.maxY - 30), by: CGSize(width: 16, height: 18))
            try assertEqual(overlay.selectionRect, CGRect(x: start.minX + 24, y: start.minY - 30, width: start.width + 16, height: start.height + 18))
            document.undo(); document.undo()
            XCTAssertEqual(try rect(), before, "one step each")
        }
        XCTAssertGreaterThan(edges[1] - edges[0], 300)
    }

    func testACensorGoesToTheRecordingsEdgeAndNotFurther() throws {
        let censor = VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.75, y: 0.4, width: 0.1, height: 0.2))
        document.edit([.render, .segments]) { $0.censors = [censor] }
        playback.seek(toSource: 5)
        document.select(.censor(censor.id))
        let start = try XCTUnwrap(overlay.selectionRect)
        // Past the left end of the canvas, and of the recording.
        try drag(overlay, from: NSPoint(x: start.midX, y: start.midY), by: CGSize(width: -280, height: 0))
        XCTAssertEqual(censor.rect.minX * 640, 480 - 280, accuracy: 0.6, "what lies beside the window can be hidden too")
        let next = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: next.midX, y: next.midY), by: CGSize(width: -900, height: 400))
        try assertEqual(censor.rect, CGRect(x: 0, y: 0.8, width: 0.1, height: 0.2), within: 0.002)
    }

    func testADrawingIsMovedWhereItShows() throws {
        let square = Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 480, y: 160), endPoint: NSPoint(x: 520, y: 200),
                                color: .blue, strokeWidth: 2)
        let drawing = VideoAnnotationSegment(startTime: 0, endTime: 8, canvasSize: FilledTakeFixture.size,
                                             annotationData: AnnotationSerializer.encode([square]) ?? Data(), fadeIn: 0, fadeOut: 0,
                                             entrance: .none, exit: .none)
        document.edit([.render, .segments]) { $0.annotations = [drawing] }
        playback.seek(toSource: 5)
        playback.rebuild()
        document.select(.annotation(drawing.id))
        let start = try XCTUnwrap(overlay.selectionRect), edge = try edge()
        XCTAssertEqual(try XCTUnwrap(onCanvas(start)).midX + edge, 500, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(onCanvas(start)).midY, 180, accuracy: 1.5)
        try drag(overlay, from: NSPoint(x: start.midX, y: start.midY), by: CGSize(width: 32, height: 36))
        XCTAssertEqual(drawing.offset.x, 32.0 / 640, accuracy: 0.002)
        XCTAssertEqual(drawing.offset.y, 36.0 / 360, accuracy: 0.002)
    }

    // MARK: On the picture

    func testTextsAndPicturesAreInTheSamePlaceAtEveryTime() throws {
        let text = VideoTextSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.42, y: 0.7, width: 0.15, height: 0.1), text: "Title")
        let media = VideoOverlaySegment(kind: .image, fileName: "none.png", displayName: "none.png", startTime: 0, duration: 8,
                                        mediaDuration: 0, mediaSize: CGSize(width: 16, height: 9), rect: CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.1))
        document.edit([.render, .segments]) { $0.texts = [text]; $0.overlays = [media] }
        let resting = try XCTUnwrap(document.fillWindow).resting
        for selection in [VideoSelection.text(text.id), .overlay(media.id)] {
            func rect() -> CGRect { selection == .text(text.id) ? document.project.texts[0].rect : document.project.overlays[0].rect }
            var boxes: [CGRect] = [], results: [CGRect] = []
            let before = rect()
            for time in [1.0, 5.0] {
                playback.seek(toSource: time)
                document.select(selection)
                let box = try XCTUnwrap(overlay.selectionRect)
                boxes.append(box)
                try assertEqual(onCanvas(box), CGRect(x: before.minX * 640 - resting.minX * 640, y: before.minY * 360,
                                                      width: before.width * 640, height: before.height * 360))
                try drag(overlay, from: NSPoint(x: box.midX, y: box.midY), by: CGSize(width: -20, height: 12))
                try assertEqual(overlay.selectionRect, box.offsetBy(dx: -20, dy: 12))
                results.append(rect())
                document.undo()
                XCTAssertEqual(rect(), before)
            }
            XCTAssertEqual(boxes[0], boxes[1])
            XCTAssertEqual(results[0], results[1])
            XCTAssertEqual(results[0].minX * 640, before.minX * 640 - 20, accuracy: 0.6)
        }
    }

    func testAPictureCantBeDraggedOutOfTheWindow() throws {
        let media = VideoOverlaySegment(kind: .image, fileName: "none.png", displayName: "none.png", startTime: 0, duration: 8,
                                        mediaDuration: 0, mediaSize: CGSize(width: 16, height: 9), rect: CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.1))
        document.edit([.render, .segments]) { $0.overlays = [media] }
        document.select(.overlay(media.id))
        let box = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: box.midX, y: box.midY), by: CGSize(width: -400, height: 0))
        let left = try XCTUnwrap(onCanvas(overlay.selectionRect))
        XCTAssertEqual(left.midX, 0, accuracy: 0.6, "half of it still shows")
        // As close as it is, it can be taken back.
        let next = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: next.maxX - 12, y: next.midY), by: CGSize(width: 60, height: 0))
        XCTAssertEqual(try XCTUnwrap(onCanvas(overlay.selectionRect)).midX, 60, accuracy: 0.6)
    }

    /// By hand it gets as small as can still be taken hold of in the picture, which is a lot
    /// less than on the whole recording. The panel says how much of the picture it takes.
    func testAPictureIsScaledByWhatItTakesOfThePicture() throws {
        let media = VideoOverlaySegment(kind: .image, fileName: "none.png", displayName: "none.png", startTime: 0, duration: 8,
                                        mediaDuration: 0, mediaSize: CGSize(width: 16, height: 9), rect: CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.1))
        document.edit([.render, .segments]) { $0.overlays = [media] }
        document.select(.overlay(media.id))
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        panel.frame = NSRect(x: 0, y: 0, width: 360, height: 900)
        func size() throws -> TrackingSlider {
            panel.rebuild()
            var open: [NSView] = [panel], found: TrackingSlider?
            while let view = open.popLast() {
                if let slider = view as? TrackingSlider, slider.accessibilityLabel() == L("Size") { found = slider }
                open += view.subviews
            }
            return try XCTUnwrap(found)
        }
        func width() throws -> CGFloat { try XCTUnwrap(overlay.selectionRect).width }
        XCTAssertEqual(try width(), 64, accuracy: 0.6)
        XCTAssertEqual(try size().doubleValue, 64.0 / 202, accuracy: 0.003)

        // By a corner, to almost nothing.
        let box = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: box.maxX, y: box.maxY), by: CGSize(width: 1 - box.width / 2, height: 1 - box.height / 2))
        XCTAssertEqual(try width(), 0.05 * 202, accuracy: 0.1)
        XCTAssertEqual(try size().doubleValue, 0.05, accuracy: 0.001)
        // Moved, it stays that small.
        let small = document.project.overlays[0].rect
        for key in [123, 126] as [UInt16] { XCTAssertTrue(overlay.nudgeSelection(keyCode: key, shift: true)) }
        XCTAssertEqual(document.project.overlays[0].rect.width, small.width, accuracy: 0.000_001)
        XCTAssertEqual(document.project.overlays[0].rect.minX * 640, small.minX * 640 - 10, accuracy: 0.01)

        let slider = try size()
        slider.doubleValue = 0.5
        slider.sendAction(slider.action, to: slider.target)
        XCTAssertEqual(try width(), 101, accuracy: 0.6, "half of the picture's width")
        XCTAssertEqual(try XCTUnwrap(overlay.selectionRect).height, 101 * 9 / 16, accuracy: 0.6)
        slider.doubleValue = slider.minValue
        slider.sendAction(slider.action, to: slider.target)
        XCTAssertEqual(try width(), 0.05 * 202, accuracy: 0.1)
    }

    /// The same for a text's box.
    func testATextsBoxGetsAsNarrowInThePictureAsOnARecording() throws {
        let text = VideoTextSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.42, y: 0.7, width: 0.15, height: 0.1), text: "Title")
        document.edit([.render, .segments]) { $0.texts = [text] }
        document.select(.text(text.id))
        let box = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: box.maxX, y: box.maxY), by: CGSize(width: -box.width, height: 0))
        XCTAssertEqual(try XCTUnwrap(overlay.selectionRect).width, 0.03 * 202, accuracy: 0.1)
    }

    // MARK: Zooms

    func testAZoomsFrameIsWhereItLooksAndPinsWhenItIsDragged() throws {
        let zoom = VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2, fadeIn: 0, fadeOut: 0, followsCursor: true)
        document.edit([.render, .segments]) { $0.zooms = [zoom] }
        playback.seek(toSource: 5)
        document.select(.zoom(zoom.id))
        XCTAssertTrue(playback.options.suspendCamera)
        let edge = try edge(), frame = try XCTUnwrap(onCanvas(overlay.selectionRect))
        XCTAssertEqual(frame.size.width, 101, accuracy: 0.6)
        XCTAssertTrue(frame.insetBy(dx: 20, dy: 40).contains(CGPoint(x: 0.8 * 640 - edge, y: 0.6 * 360)), "the pointer is well inside")

        // The window doesn't run away from the mouse, and comes to where the
        // frame was put.
        let start = try XCTUnwrap(overlay.selectionRect)
        try drag(overlay, from: NSPoint(x: start.midX, y: start.midY), by: CGSize(width: -30, height: 20), release: false)
        XCTAssertEqual(try self.edge(), edge)
        try assertEqual(overlay.selectionRect, start.offsetBy(dx: -30, dy: 20))
        let looked = CGPoint(x: (frame.midX - 30 + edge) / 640, y: (frame.midY + 20) / 360)
        XCTAssertFalse(zoom.followsCursor)
        XCTAssertEqual(zoom.center.x, looked.x, accuracy: 0.002)
        XCTAssertEqual(zoom.center.y, looked.y, accuracy: 0.002)
        try press(overlay, .leftMouseUp, at: .zero)
        XCTAssertEqual(try self.edge() + 101, zoom.center.x * 640, accuracy: 1, "what it looks at is in the middle now")
        XCTAssertEqual(try XCTUnwrap(onCanvas(overlay.selectionRect)).midX, 101, accuracy: 1)
        // Also from somewhere else on the timeline.
        playback.seek(toSource: 1)
        XCTAssertEqual(try self.edge() + 101, zoom.center.x * 640, accuracy: 1)
        document.select(nil)
        XCTAssertNil(playback.options.heldWindow)
        document.undo()
        XCTAssertEqual(document.project.zooms.first?.followsCursor, true)
    }

    func testAnAutomaticZoomsFrameIsWhatItReallyShows() throws {
        let zoom = VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2, fadeIn: 0, fadeOut: 0, followsCursor: true, isAutomatic: true)
        document.edit([.render, .segments]) { $0.zooms = [zoom] }
        playback.seek(toSource: 5)
        document.select(.zoom(zoom.id))
        let level = zoom.shownLevel(in: document.fillWindow)
        XCTAssertEqual(level, 1.3155, accuracy: 0.001)
        let start = try XCTUnwrap(overlay.selectionRect)
        XCTAssertEqual(start.width, 202 / level, accuracy: 0.6)
        // Dragging it doesn't change how close it is.
        try drag(overlay, from: NSPoint(x: start.midX, y: start.midY), by: CGSize(width: -8, height: 0))
        XCTAssertEqual(zoom.zoomLevel, level, accuracy: 0.001)
        XCTAssertFalse(zoom.isAutomatic)
        XCTAssertEqual(try XCTUnwrap(overlay.selectionRect).width, start.width, accuracy: 0.6)
    }

    // MARK: The picture

    func testAWindowThatDoesntFollowIsDraggedWithThePicture() async throws {
        take.fill(follows: false)
        document.edit([.render]) { $0.look.frame.windowPosition = CGPoint(x: 0.5, y: 0.3) }
        playback.seek(toSource: 1)
        let point = NSPoint(x: stage.bounds.midX, y: stage.bounds.midY)
        let picture = try await take.picture(at: 1), under = take.place(in: picture, 0.5, 0.5)
        try drag(stage, from: point, by: CGSize(width: 40, height: 25))
        let dragged = try await take.picture(at: 1)
        XCTAssertEqual(take.place(in: dragged, 0.5 + 40.0 / 202, 0.5).x, under.x, accuracy: 4, "the recording stays under the mouse")
        XCTAssertEqual(document.project.look.frame.windowPosition.x, (219 - 40) / 438, accuracy: 0.002)
        XCTAssertEqual(document.project.look.frame.windowPosition.y, 0.3, "there is no room in that direction")
        XCTAssertFalse(document.isInGesture)
        document.undo()
        XCTAssertEqual(document.project.look.frame.windowPosition.x, 0.5, "one step")

        // A click is no edit.
        let steps = document.canUndo
        try press(stage, .leftMouseDown, at: point)
        try press(stage, .leftMouseUp, at: point)
        XCTAssertEqual(document.canUndo, steps)
        XCTAssertFalse(document.isInGesture)

        // One that follows the pointer goes where the pointer is.
        take.fill(follows: true)
        try drag(stage, from: point, by: CGSize(width: 40, height: 0))
        XCTAssertEqual(document.project.look.frame.windowPosition.x, 0.5)
    }

    func testCroppingShowsTheWholeRecording() throws {
        stage.isCropping = true
        stage.layoutSubtreeIfNeeded()
        XCTAssertNil(stage.layoutForDisplay?.fill)
        XCTAssertEqual(canvas.width / canvas.height, 16.0 / 9, accuracy: 0.01)
        XCTAssertNil(playback.planner.shownPath(options: playback.options))
        stage.isCropping = false
        stage.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.size, NSSize(width: 202, height: 360))
    }
}
