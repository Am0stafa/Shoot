import AppKit
import XCTest

/// Dragging overlays and drawings on the timeline.
@MainActor
final class VideoOverlayTimelineTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var scroll: NSScrollView!
    private var editor: Editor!

    /// Stands in for the editor window.
    private final class Editor: VideoTimelineDelegate {
        var time = 0.0
        /// Where an overlay is shown, on its own clock.
        var overlayTime: Double?

        func timeline(_ timeline: VideoTimelineView, seekTo sourceTime: Double) { time = sourceTime }
        func timelineDidBeginScrub(_ timeline: VideoTimelineView) {}
        func timelineDidEndScrub(_ timeline: VideoTimelineView) {}
        func timeline(_ timeline: VideoTimelineView, add kind: VideoTimelineView.Lane, at time: Double) {}
        func timelineDidRequestTextEdit(_ timeline: VideoTimelineView, id: UUID) {}
        func timelineDidRequestAnnotationEdit(_ timeline: VideoTimelineView, id: UUID) {}
        func timelineCurrentTime(_ timeline: VideoTimelineView) -> Double { time }
        func timelineCurrentInsert(_ timeline: VideoTimelineView) -> VideoTimelineMapping.InsertMoment? { nil }
        func timeline(_ timeline: VideoTimelineView, show moment: VideoTimelineMapping.InsertMoment) {}
        func timeline(_ timeline: VideoTimelineView, showRecordingAt time: Double) { self.time = time }
        func timeline(_ timeline: VideoTimelineView, canShow insert: VideoInsertSegment) -> Bool { true }
        func timeline(_ timeline: VideoTimelineView, drop files: VideoDroppedFiles, at time: Double) {}
        func timeline(_ timeline: VideoTimelineView, show overlay: VideoOverlaySegment, at time: Double) { overlayTime = time }
    }

    /// Four seconds of recording at 100 points a second.
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        timeline = VideoTimelineView(document: document)
        editor = Editor()
        timeline.delegate = editor
        let width = VideoTimelineView.leadingInset + 400 + VideoTimelineView.trailingInset
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        scroll.documentView = timeline
        timeline.fitWidth = width
        timeline.setFrameSize(NSSize(width: width, height: 400))
    }

    override func tearDown() async throws {
        timeline?.tearDown()
        document?.saveNow(synchronously: true)
        timeline = nil
        scroll = nil
        editor = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: The mouse

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: timeline.convert(point, to: nil), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: timeline.mouseDown(with: event)
        case .leftMouseDragged: timeline.mouseDragged(with: event)
        default: timeline.mouseUp(with: event)
        }
    }

    private enum Grip { case start, middle, end }

    /// Takes hold of an item and drags it to the given times, in one drag.
    private func drag(_ selection: VideoSelection, by grip: Grip, to times: [Double], then check: () throws -> Void = {}) throws {
        let rect = timeline.itemRect(try XCTUnwrap(timeline.items.first { $0.selection == selection }))
        // Off the middle line, where the keyframes are.
        let y = rect.minY + 1
        let x = grip == .start ? rect.minX : grip == .end ? rect.maxX : rect.midX
        let place = grip == .middle ? x - rect.minX : 0
        try mouse(.leftMouseDown, NSPoint(x: x, y: y))
        for time in times {
            try mouse(.leftMouseDragged, NSPoint(x: timeline.x(for: time) + place, y: y))
            try check()
        }
        try mouse(.leftMouseUp, NSPoint(x: timeline.x(for: times.last ?? 0) + place, y: y))
    }

    // MARK: Motion

    /// Two motions that overlap in nothing: across, then larger and round.
    private func keyframes(_ easing: VideoKeyframe.Easing) -> [VideoKeyframe] {
        [VideoKeyframe(time: 0.5, value: .init(offset: CGPoint(x: -0.2, y: 0), scale: 0.5, opacity: 0.4), easing: easing),
         VideoKeyframe(time: 1.5, value: .init(offset: CGPoint(x: 0.3, y: 0.1), scale: 2), easing: easing),
         VideoKeyframe(time: 2.4, value: .init(offset: CGPoint(x: 0.3, y: -0.2), scale: 1, rotation: 2, opacity: 0.7), easing: easing)]
    }

    private func check(_ left: [VideoKeyframe], movesLike whole: [VideoKeyframe], from start: Double, for duration: Double, _ name: String) throws {
        for step in 0...40 {
            let time = duration * Double(step) / 40
            let value = try XCTUnwrap(VideoKeyframes.sample(left, at: time), name), wanted = try XCTUnwrap(VideoKeyframes.sample(whole, at: start + time))
            for (part, other) in [(value.offset.x, wanted.offset.x), (value.offset.y, wanted.offset.y), (value.scale, wanted.scale),
                                  (value.rotation, wanted.rotation), (value.opacity, wanted.opacity)] as [(Double, Double)]
            where abs(part - other) > 1e-6 {
                return XCTFail("\(name): \(value) at \(time) s, not \(wanted)")
            }
        }
    }

    private func item(_ kind: String) throws -> (VideoSelection, () -> (start: Double, duration: Double, keyframes: [VideoKeyframe])) {
        if kind == "drawing" {
            let line = Annotation(tool: .line, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 90, y: 60), color: .red, strokeWidth: 4)
            let drawing = VideoAnnotationSegment(startTime: 0.5, endTime: 3.5, canvasSize: CGSize(width: 320, height: 180),
                                                 annotationData: try XCTUnwrap(AnnotationSerializer.encode([line])))
            document.edit([.segments, .render]) { $0.overlays = []; $0.annotations = [drawing] }
            return (.annotation(drawing.id), { (drawing.startTime, drawing.duration, drawing.keyframes) })
        }
        let isMovie = kind == "movie"
        let overlay = VideoOverlaySegment(kind: isMovie ? .video : .image, fileName: "a", displayName: "a", startTime: 0.5, duration: 3,
                                          mediaStart: isMovie ? 1 : 0, mediaDuration: isMovie ? 9 : 0, mediaSize: CGSize(width: 160, height: 90),
                                          rect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2))
        document.edit([.segments, .render]) { $0.annotations = []; $0.overlays = [overlay] }
        return (.overlay(overlay.id), { (overlay.startTime, overlay.duration, overlay.keyframes) })
    }

    /// Keyframes used to go with the part that was cut off: the item stood
    /// still for the rest of a motion, or lost its motion altogether.
    func testAShorterItemMovesAsItDid() throws {
        for kind in ["picture", "movie", "drawing"] {
            for easing in VideoKeyframe.Easing.allCases {
                let name = "\(kind), \(easing)", keys = keyframes(easing)
                func reset() throws -> (VideoSelection, () -> (start: Double, duration: Double, keyframes: [VideoKeyframe])) {
                    let made = try item(kind)
                    document.edit([.segments, .render]) { project in
                        project.overlays.first?.keyframes = keys
                        project.annotations.first?.keyframes = keys
                    }
                    return made
                }
                // Before, in and between the motions, and past them all.
                for end in [0.9, 1.4, 2, 2.6, 3.1] {
                    let (selection, now) = try reset()
                    try drag(selection, by: .end, to: [end])
                    XCTAssertEqual(now().duration, end - 0.5, accuracy: 0.03, name)
                    try check(now().keyframes, movesLike: keys, from: 0, for: now().duration, "\(name), ending at \(end)")
                }
                for start in [0.7, 1.4, 2, 2.6, 3.1] {
                    let (selection, now) = try reset()
                    try drag(selection, by: .start, to: [start])
                    XCTAssertEqual(now().start, start, accuracy: 0.03, name)
                    try check(now().keyframes, movesLike: keys, from: now().start - 0.5, for: now().duration, "\(name), starting at \(start)")
                }
                // Both, one after the other, inside one motion.
                let (selection, now) = try reset()
                try drag(selection, by: .end, to: [1.9])
                try drag(selection, by: .start, to: [1.2])
                try check(now().keyframes, movesLike: keys, from: now().start - 0.5, for: now().duration, "\(name), cut on both sides")
                XCTAssertEqual(now().keyframes.count, 2, "one at each edge")
            }
        }
    }

    func testAnEdgeDraggedBackBringsEverythingBack() throws {
        for kind in ["picture", "movie", "drawing"] {
            let (selection, now) = try item(kind), keys = keyframes(.easeInOut)
            document.edit([.segments, .render]) { project in
                project.overlays.first?.keyframes = keys
                project.annotations.first?.keyframes = keys
            }
            try drag(selection, by: .end, to: [3, 1.2, 0.8, 1.9, 3.5])
            XCTAssertEqual(now().keyframes, keys, kind)
            try drag(selection, by: .start, to: [1, 3, 1.5, 0.5])
            XCTAssertEqual(now().start, 0.5, accuracy: 0.03)
            for (key, original) in zip(now().keyframes, keys) {
                XCTAssertEqual(key.id, original.id, kind)
                XCTAssertEqual(key.time, original.time - (now().start - 0.5), accuracy: 1e-6, kind)
                XCTAssertEqual(key.value, original.value, kind)
            }
            XCTAssertEqual(now().keyframes.count, 3)
            // Longer to the left: the same moments of the recording.
            try drag(selection, by: .start, to: [0.1])
            try check(now().keyframes, movesLike: keys, from: now().start - 0.5, for: now().duration, kind)
            // Moving it changes nothing about its motion.
            let before = now().keyframes
            try drag(selection, by: .middle, to: [0.4])
            XCTAssertEqual(now().keyframes, before)
        }
    }

    /// A picture added in the last seconds reaches past the end of the
    /// recording. It jumped back as soon as it was touched.
    func testAnItemThatReachesPastTheEndIsDraggedFromWhereItIs() throws {
        for kind in ["picture", "movie"] {
            let (selection, now) = try item(kind)
            document.edit([.segments, .render]) { $0.overlays[0].startTime = 3.4 }
            // Also back again, and never off the timeline.
            for (time, wanted) in [(3.4, 3.4), (3.3, 3.3), (3.6, 3.6), (2.7, 2.7), (3.2, 3.2), (3.95, 3.8), (0.6, 0.6), (2, 2)] {
                try drag(selection, by: .middle, to: [time])
                XCTAssertEqual(now().start, wanted, accuracy: 0.03, "\(kind) to \(time)")
                XCTAssertEqual(now().duration, 3, accuracy: 1e-6, kind)
            }
        }
    }

    // MARK: Keyframes

    /// During a freeze an overlay moves on while the recording stands still, so
    /// a click on one of its keyframes can't go by the recording's time.
    func testAKeyframeIsShownOnTheClockItRunsOn() throws {
        let keys = keyframes(.linear)
        func place(_ time: Double) throws -> NSPoint {
            NSPoint(x: timeline.x(for: 0.5 + time), y: timeline.itemRect(try XCTUnwrap(timeline.items.first { !$0.keyframes.isEmpty })).midY)
        }
        for kind in ["picture", "drawing"] {
            let (_, now) = try item(kind), isOverlay = kind == "picture"
            document.edit([.segments, .render]) { project in
                project.overlays.first?.keyframes = keys
                project.annotations.first?.keyframes = keys
            }
            for key in keys {
                editor.time = 0
                editor.overlayTime = nil
                try mouse(.leftMouseDown, place(key.time))
                try mouse(.leftMouseUp, place(key.time))
                XCTAssertEqual(editor.time, isOverlay ? 0 : 0.5 + key.time, accuracy: 1e-6, kind)
                XCTAssertEqual(editor.overlayTime ?? -1, isOverlay ? key.time : -1, accuracy: 1e-6, kind)
            }
            // Taken past the end it stays at the end, and so does the preview.
            try mouse(.leftMouseDown, place(2.4))
            try mouse(.leftMouseDragged, place(2.9))
            XCTAssertEqual(now().keyframes.last?.time ?? 0, 2.9, accuracy: 1e-6, kind)
            try mouse(.leftMouseDragged, place(3.3))
            try mouse(.leftMouseUp, place(3.3))
            XCTAssertEqual(now().keyframes.last?.time ?? 0, 3, accuracy: 1e-6, kind)
            if isOverlay { XCTAssertEqual(editor.overlayTime ?? -1, 3, accuracy: 1e-6) }
        }
    }
}
