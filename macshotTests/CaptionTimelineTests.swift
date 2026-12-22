import AppKit
import XCTest

/// Captions on the timeline: only one is on screen at a time, so dragging one
/// never puts it over another.
@MainActor
final class CaptionTimelineTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!

    /// Four seconds of recording at 100 points a second.
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        timeline = VideoTimelineView(document: document)
        timeline.fitWidth = VideoTimelineView.leadingInset + 400 + VideoTimelineView.trailingInset
        timeline.setFrameSize(NSSize(width: timeline.fitWidth, height: 400))
        XCTAssertEqual(timeline.effectivePointsPerSecond, 100, accuracy: 0.5)
    }

    override func tearDown() async throws {
        timeline.tearDown()
        document.saveNow(synchronously: true)
        (timeline, document) = (nil, nil)
        try FileManager.default.removeItem(at: directory)
    }

    private func use(_ captions: [VideoCaptionSegment]) { document.edit([.segments, .render]) { $0.captions = captions } }

    private var captions: [VideoCaptionSegment] { document.project.captions }

    /// Drags what is `from` s into the recording on the captions' lane, in steps
    /// as a hand does.
    private func drag(from: Double, to: Double) throws {
        let y = timeline.laneRect(.captions).midY
        func send(_ type: NSEvent.EventType, _ time: Double) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: timeline.convert(NSPoint(x: timeline.x(for: time), y: y), to: nil),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        timeline.mouseDown(with: try send(.leftMouseDown, from))
        for step in 1...10 { timeline.mouseDragged(with: try send(.leftMouseDragged, from + (to - from) * Double(step) / 10)) }
        timeline.mouseUp(with: try send(.leftMouseUp, to))
    }

    private func assertPlace(_ caption: VideoCaptionSegment, _ start: Double, _ end: Double, line: UInt = #line) {
        XCTAssertEqual(caption.startTime, start, accuracy: 0.011, line: line)
        XCTAssertEqual(caption.endTime, end, accuracy: 0.011, line: line)
    }

    func testAnEdgeStopsAtTheNeighbour() throws {
        use([CaptionPanelFixture.caption(0.5, 1, "One"), CaptionPanelFixture.caption(1.5, 2.5, "Two words"),
             CaptionPanelFixture.caption(3, 3.5, "Three")])
        try drag(from: 2.5, to: 3.9)
        assertPlace(captions[1], 1.5, 3)
        try drag(from: 1.5, to: 0.1)
        assertPlace(captions[1], 1, 3)
        XCTAssertEqual(captions[1].words.map(\.start.source), [1.5, 2], "the words stay where they are said")
        assertPlace(captions[0], 0.5, 1)
        assertPlace(captions[2], 3, 3.5)
        document.undo()
        document.undo()
        assertPlace(captions[1], 1.5, 2.5)
    }

    func testACaptionMovesWithItsWordsWhereThereIsRoom() throws {
        use([CaptionPanelFixture.caption(0.5, 1.5, "Two words"), CaptionPanelFixture.caption(2, 2.5, "Three")])
        try drag(from: 1, to: 1.3)
        assertPlace(captions[0], 0.8, 1.8)
        XCTAssertEqual(captions[0].words.map(\.start.source), [0.8, 1.3].map { $0 + captions[0].startTime - 0.8 })
        // Over the next one there is no room for it, behind it there is.
        try drag(from: 1.3, to: 2.2)
        XCTAssertLessThanOrEqual(captions[0].endTime, 2.0001)
        let place = (captions[0].startTime + captions[0].endTime) / 2
        try drag(from: place, to: 3.1)
        assertPlace(captions[0], 2.6, 3.6)
        XCTAssertEqual(captions[0].words[1].start.source - captions[0].startTime, 0.5, accuracy: 0.0001)
    }
}
