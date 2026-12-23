import AppKit
import XCTest

/// Presses of ⌥← and ⌥→ in a row are one undo step. What is edited right after
/// them, wherever that is done, is a step of its own.
@MainActor
final class VideoEditRunTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var window: NSWindow!
    private var project: VideoProject { document.project }
    private let frame = 1.0 / 30

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        document.edit([.segments, .render, .timing]) {
            $0.texts = [VideoTextSegment(startTime: 0.5, endTime: 1.5, rect: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), text: "One"),
                        VideoTextSegment(startTime: 2, endTime: 3, rect: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), text: "Two")]
        }
        timeline = VideoTimelineView(document: document)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 420), styleMask: .titled, backing: .buffered, defer: true)
        timeline.fitWidth = 700
        timeline.setFrameSize(NSSize(width: 700, height: timeline.intrinsicContentSize.height))
        window.contentView?.addSubview(timeline)
        document.select(.text(project.texts[0].id))
    }

    override func tearDown() async throws {
        timeline?.tearDown()
        window?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        document?.saveNow(synchronously: true)
        timeline = nil
        window = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func drag(_ view: NSView, from start: NSPoint, by way: CGSize) throws {
        for (type, share) in [(.leftMouseDown, 0), (.leftMouseDragged, 0.5), (.leftMouseDragged, 1), (.leftMouseUp, 1)] as [(NSEvent.EventType, CGFloat)] {
            let point = view.convert(NSPoint(x: start.x + way.width * share, y: start.y + way.height * share), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseUp: view.mouseUp(with: event)
            default: view.mouseDragged(with: event)
            }
        }
    }

    /// Two presses, something else at once, and ⌘Z twice: first the other
    /// edit goes, then both presses.
    private func checkTwoSteps(_ name: String, _ edit: () throws -> Void, line: UInt = #line) throws {
        let start = project.texts[0].startTime
        timeline.nudgeSelection(frames: 1)
        timeline.nudgeSelection(frames: 1)
        XCTAssertTrue(document.isInGesture, "another press would belong to them", line: line)
        let nudged = project.encoded()
        try edit()
        XCTAssertFalse(document.isInGesture, line: line)
        XCTAssertNotEqual(project.encoded(), nudged, name, line: line)
        document.undo()
        XCTAssertEqual(project.encoded(), nudged, "\(name) only", line: line)
        document.undo()
        XCTAssertEqual(project.texts[0].startTime, start, accuracy: 0.0001, line: line)
        XCTAssertEqual(project.texts[0].endTime, start + 1, accuracy: 0.0001, line: line)
    }

    func testADragOnTheTimelineIsAStepOfItsOwn() throws {
        try checkTwoSteps("the other text") {
            let item = try XCTUnwrap(timeline.items.first { $0.selection == .text(project.texts[1].id) })
            let rect = timeline.itemRect(item)
            try drag(timeline, from: NSPoint(x: rect.midX, y: rect.midY), by: CGSize(width: 60, height: 0))
            XCTAssertGreaterThan(project.texts[1].startTime, 2.1)
        }
    }

    func testAChangeInThePanelIsAStepOfItsOwn() throws {
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        func all<T: NSView>(_ type: T.Type) -> [T] {
            func look(in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(look) }
            return look(in: panel)
        }
        try checkTwoSteps("the size") {
            let slider = try XCTUnwrap(all(InspectorSliderRow.self).first { row in
                row.subviews.contains { ($0 as? NSTextField)?.stringValue == L("Size") }
            }).slider
            slider.onBegin?()
            for value in [60, 80.0] {
                slider.doubleValue = value
                slider.sendAction(slider.action, to: slider.target)
            }
            slider.onEnd?()
            XCTAssertEqual(project.texts[0].fontSize, 80)
        }
        // A click is an edit without a beginning and an end.
        document.select(.text(project.texts[0].id))
        let wasBold = project.texts[0].bold
        try checkTwoSteps("the weight") {
            let weights = try XCTUnwrap(all(NSSegmentedControl.self).first { $0.segmentCount == 4 })
            weights.selectedSegment = wasBold ? 0 : 1
            weights.sendAction(weights.action, to: weights.target)
            XCTAssertNotEqual(project.texts[0].bold, wasBold)
        }
    }

    func testADragOnThePreviewIsAStepOfItsOwn() throws {
        let playback = VideoEditorPlayback(document: document)
        let stage = VideoStageView(document: document, playback: playback)
        defer {
            stage.tearDown()
            playback.tearDown()
        }
        stage.frame = window.contentLayoutRect
        window.contentView?.addSubview(stage)
        stage.layoutSubtreeIfNeeded()
        playback.seek(toSource: 1)
        try checkTwoSteps("the place") {
            let box = try XCTUnwrap(stage.overlay.selectionRect), place = project.texts[0].rect
            try drag(stage.overlay, from: NSPoint(x: box.midX, y: box.midY), by: CGSize(width: 40, height: 0))
            XCTAssertGreaterThan(project.texts[0].rect.minX, place.minX + 0.05)
        }
    }

    func testARunEndsWithAPauseAndWithAnotherItem() async throws {
        let steps = [0.5 + 2 * frame, 0.5 + 3 * frame]
        timeline.nudgeSelection(frames: 1)
        timeline.nudgeSelection(frames: 1)
        for _ in 0..<500 where document.isInGesture { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(document.isInGesture)
        timeline.nudgeSelection(frames: 1)
        document.select(.text(project.texts[1].id))
        timeline.nudgeSelection(frames: -10)
        XCTAssertEqual(project.texts.map(\.startTime)[0], steps[1], accuracy: 0.0001)
        XCTAssertEqual(project.texts[1].startTime, 2 - 10 * frame, accuracy: 0.0001)
        // At once, while more presses could still come.
        document.undo()
        XCTAssertEqual(project.texts[1].startTime, 2, accuracy: 0.0001)
        XCTAssertEqual(project.texts[0].startTime, steps[1], accuracy: 0.0001)
        document.undo()
        XCTAssertEqual(project.texts[0].startTime, steps[0], accuracy: 0.0001)
        document.undo()
        XCTAssertEqual(project.texts[0].startTime, 0.5, accuracy: 0.0001)
        document.redo()
        XCTAssertEqual(project.texts[0].startTime, steps[0], accuracy: 0.0001)
    }

    /// A file is there at last, a box has been followed, captions are ready: that can come
    /// while the user drags something. Undo goes back through it in that order.
    func testWhatComesDuringADragIsAStepOfItsOwn() throws {
        let start = project.texts[0].startTime, before = project.encoded()
        func drag(to time: Double) { document.edit([.segments, .render]) { $0.texts[0].startTime = time } }
        document.beginGesture()
        drag(to: start + 0.1)
        document.meanwhile {
            document.edit([.segments, .render]) { $0.zooms = [VideoZoomSegment(startTime: 1, endTime: 2)] }
            document.edit([.segments, .render]) { $0.zooms[0].endTime = 3 }
        }
        XCTAssertTrue(document.isInGesture)
        drag(to: start + 0.2)
        document.endGesture()
        let all = project.encoded()
        document.undo()
        XCTAssertEqual(project.texts[0].startTime, start + 0.1, "where the drag was then")
        XCTAssertEqual(project.zooms.map(\.endTime), [3])
        document.undo()
        XCTAssertEqual(project.texts[0].startTime, start + 0.1)
        XCTAssertTrue(project.zooms.isEmpty)
        document.undo()
        XCTAssertEqual(project.encoded(), before)
        for _ in 0..<3 { document.redo() }
        XCTAssertEqual(project.encoded(), all)
    }

    /// A drag that hasn't changed anything, before or after it, leaves no step.
    func testWhatComesDuringAClickIsOneStep() throws {
        let before = project.encoded()
        document.beginGesture()
        document.meanwhile { document.edit([.segments, .render]) { $0.zooms = [VideoZoomSegment(startTime: 1, endTime: 2)] } }
        document.meanwhile {}
        document.endGesture()
        document.undo()
        XCTAssertEqual(project.encoded(), before)
        document.undo()
        XCTAssertTrue(project.texts.isEmpty, "the step before it")
    }

    /// Without a drag it is an edit like any other, and presses of an arrow key end.
    func testWhatComesAfterPresses() throws {
        try checkTwoSteps("the zoom") { document.meanwhile { document.edit([.segments, .render]) { $0.zooms = [VideoZoomSegment(startTime: 1, endTime: 2)] } } }
    }
}
