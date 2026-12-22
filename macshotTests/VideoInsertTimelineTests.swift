import AppKit
import XCTest

/// Inserts on the timeline: blocks that say where something plays without
/// hiding the recording that goes on there, and what the mouse does with them.
@MainActor
final class VideoInsertTimelineTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var scroll: NSScrollView!
    private var editor: Editor!

    /// Stands in for the editor window and notes what it is asked to show.
    private final class Editor: VideoTimelineDelegate {
        var time = 0.0
        var inside: VideoTimelineMapping.InsertMoment?
        var log: [String] = []
        var dropped: [(files: VideoDroppedFiles, time: Double)] = []

        func timeline(_ timeline: VideoTimelineView, seekTo sourceTime: Double) { time = sourceTime; inside = nil; note("seek", sourceTime) }
        func timelineDidBeginScrub(_ timeline: VideoTimelineView) { log.append("scrub") }
        func timelineDidEndScrub(_ timeline: VideoTimelineView) { log.append("end") }
        func timeline(_ timeline: VideoTimelineView, add kind: VideoTimelineView.Lane, at time: Double) { log.append("add") }
        func timelineDidRequestTextEdit(_ timeline: VideoTimelineView, id: UUID) { log.append("text") }
        func timelineDidRequestAnnotationEdit(_ timeline: VideoTimelineView, id: UUID) {}
        func timelineCurrentTime(_ timeline: VideoTimelineView) -> Double { time }
        func timelineCurrentInsert(_ timeline: VideoTimelineView) -> VideoTimelineMapping.InsertMoment? { inside }
        func timeline(_ timeline: VideoTimelineView, show moment: VideoTimelineMapping.InsertMoment) { inside = moment; note("insert", moment.offset) }
        func timeline(_ timeline: VideoTimelineView, showRecordingAt time: Double) { self.time = time; inside = nil; note("recording", time) }
        func timeline(_ timeline: VideoTimelineView, canShow insert: VideoInsertSegment) -> Bool { true }
        func timeline(_ timeline: VideoTimelineView, drop files: VideoDroppedFiles, at time: Double) { dropped.append((files, time)) }

        private func note(_ what: String, _ time: Double) { log.append(String(format: "%@ %.2f", what, time)) }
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
        XCTAssertEqual(timeline.effectivePointsPerSecond, 100, accuracy: 0.5)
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

    private func use(_ inserts: [VideoInsertSegment], _ change: @escaping (VideoProject) -> Void = { _ in }) {
        document.edit([.segments, .timing, .render]) { $0.inserts = inserts; change($0) }
        editor.log = []
    }

    private func block(_ insert: VideoInsertSegment) throws -> NSRect {
        timeline.itemRect(try XCTUnwrap(timeline.items.first { $0.selection == .insert(insert.id) }))
    }

    private func clip(_ name: String = "Intro.mov", at time: Double, for seconds: Double, of length: Double? = nil) -> VideoInsertSegment {
        VideoInsertSegment(kind: .clip, atTime: time, duration: seconds, fileName: "insert-1.mov", displayName: name,
                           mediaDuration: length ?? seconds, transition: 0)
    }

    // MARK: Blocks

    func testABlockSaysWhereAnInsertPlaysNotHowMuchRecordingItCovers() throws {
        let long = clip(at: 1, for: 16), short = clip(at: 3, for: 0.2)
        use([long, short])
        let first = try block(long)
        XCTAssertEqual(first.minX, timeline.x(for: 1), accuracy: 0.01, "it starts at its moment")
        XCTAssertTrue(VideoInsertBlocks.widths.contains(first.width), "\(first.width)")
        XCTAssertTrue(VideoInsertBlocks.widths.contains(try block(short).width))
        timeline.pointsPerSecond = 400
        XCTAssertEqual(try block(long).width, first.width, accuracy: 0.01, "as readable at any zoom")
        XCTAssertEqual(try block(long).minX, timeline.x(for: 1), accuracy: 0.01)
        // A long file name gets no more room than a block may have.
        use([clip("Screen Recording 2026-12-22 at 09.41.00 of the settings window.mov", at: 1, for: 75)])
        XCTAssertEqual(try block(document.project.inserts[0]).width, VideoInsertBlocks.widths.upperBound, accuracy: 0.01)
        XCTAssertEqual([0.2, 3, 59.94, 59.96, 75, 600].map(VideoTimelineView.lengthLabel), ["0.2s", "3.0s", "59.9s", "1:00", "1:15", "10:00"])
    }

    func testNothingInTheLaneCoversAnythingElse() throws {
        let inserts = [clip(at: 0, for: 1), clip(at: 0.4, for: 5), clip(at: 0.4, for: 5), clip(at: 0.9, for: 2), clip(at: 3.6, for: 9), clip(at: 4, for: 1)]
        use(inserts) { project in
            project.cuts = [VideoCutSegment(startTime: 1, endTime: 1.5)]
            project.freezes = [VideoFreezeSegment(atTime: 0.1, holdDuration: 0.5)]
            project.speeds = [VideoSpeedSegment(startTime: 2.5, endTime: 3, speedFactor: 2)]
        }
        for zoom in [0, 150, 400] as [CGFloat] {
            timeline.pointsPerSecond = zoom
            let edits = timeline.items.filter { $0.lane == .edits }
            XCTAssertEqual(edits.count, 9)
            let rows = try XCTUnwrap(timeline.visibleLanes.first { $0.lane == .edits }).rows
            for (index, item) in edits.enumerated() {
                XCTAssertLessThan(item.row, rows)
                for other in edits[(index + 1)...] {
                    // Touching edges are fine; a freeze is 22 points wide at least.
                    let overlap = timeline.itemRect(item).intersection(timeline.itemRect(other))
                    XCTAssertLessThan(overlap.width * overlap.height, 1, "\(item.title) and \(other.title) at \(zoom)")
                }
            }
            let right = timeline.x(for: 4) + VideoTimelineView.trailingInset
            for insert in inserts { XCTAssertLessThanOrEqual(try block(insert).maxX, right, "an outro stays on the timeline") }
            // Those at one moment read from left to right as they play.
            let (first, second) = (try block(inserts[1]), try block(inserts[2]))
            XCTAssertEqual(first.minY, second.minY)
            XCTAssertEqual(second.minX, first.maxX + VideoInsertBlocks.gap, accuracy: 0.01)
        }
    }

    func testManyClipsAtOneMomentGoOnInTheNextRow() {
        let span: ClosedRange<CGFloat> = 10...210
        let blocks = VideoInsertBlocks.layout([(x: 100, widths: [90, 90, 90, 150]), (x: 205, widths: [60])], taken: [150...170], in: span)
        let first = blocks[0]
        // Two fit side by side; the row moves left to end with the timeline,
        // and below what is there already.
        XCTAssertEqual(first.map(\.row), [1, 1, 2, 3])
        XCTAssertEqual(first.map(\.x), [28, 120, 100, 60])
        XCTAssertEqual(blocks[1], [.init(x: 150, width: 60, row: 4)], "no row above has room for it")
        XCTAssertEqual(VideoInsertBlocks.layout([(x: 100, widths: [80]), (x: 182, widths: [28])], taken: [], in: span).map { $0.map(\.row) }, [[0], [0]])
        XCTAssertTrue(VideoInsertBlocks.layout([], taken: [], in: span).isEmpty)
    }

    // MARK: The mouse

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: timeline.convert(point, to: nil), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: clicks, pressure: 1))
        switch type {
        case .leftMouseDown: timeline.mouseDown(with: event)
        case .leftMouseDragged: timeline.mouseDragged(with: event)
        default: timeline.mouseUp(with: event)
        }
    }

    private func drag(from start: NSPoint, through points: [NSPoint]) throws {
        try mouse(.leftMouseDown, start)
        for point in points { try mouse(.leftMouseDragged, point) }
        try mouse(.leftMouseUp, points.last ?? start)
    }

    private func clipLane(_ time: Double) -> NSPoint { NSPoint(x: timeline.x(for: time), y: timeline.laneRect(.clip).midY) }

    func testAClickShowsAnInsertAndLeavesItWhereItIs() throws {
        let insert = clip(at: 1, for: 2)
        insert.transition = 0.4
        use([insert])
        let undoes = document.canUndo, body = NSPoint(x: try block(insert).minX + 20, y: try block(insert).minY + 6)
        try drag(from: body, through: [NSPoint(x: body.x + 2, y: body.y)])
        XCTAssertEqual(document.selection, .insert(insert.id))
        XCTAssertEqual(editor.log, ["insert 0.40"], "its first picture that isn't half dissolved")
        XCTAssertEqual(insert.atTime, 1)
        XCTAssertEqual(document.canUndo, undoes)
        // One that is on screen already stays as it is.
        editor.inside = .init(id: insert.id, offset: 1.5)
        editor.log = []
        try drag(from: body, through: [])
        XCTAssertEqual(editor.log, [])
    }

    func testDraggingABlockMovesItsMoment() throws {
        let insert = clip(at: 1, for: 2)
        use([insert]) { $0.trimEnd = 3.5; $0.zooms = [VideoZoomSegment(startTime: 1.97, endTime: 3)] }
        editor.time = 1.52
        let body = NSPoint(x: try block(insert).minX + 20, y: try block(insert).minY + 6)
        try mouse(.leftMouseDown, body)
        editor.log = []
        try mouse(.leftMouseDragged, NSPoint(x: body.x + 50, y: body.y))
        XCTAssertEqual(insert.atTime, 1.5, accuracy: 0.001, "the playhead goes along, so it isn't a place to snap to")
        XCTAssertEqual(editor.log, ["recording 1.50"], "shows what it would come before")
        try mouse(.leftMouseDragged, NSPoint(x: body.x + 100, y: body.y))
        XCTAssertEqual(insert.atTime, 1.97, accuracy: 0.001, "snaps to where the zoom starts")
        try mouse(.leftMouseDragged, NSPoint(x: body.x + 2000, y: body.y))
        XCTAssertEqual(insert.atTime, 3.5, accuracy: 0.001, "no further than the trim, where it would never play")
        try mouse(.leftMouseUp, NSPoint(x: body.x + 2000, y: body.y))
        XCTAssertEqual(editor.log.last, "insert 0.00", "shows the insert again")
        document.undo()
        XCTAssertEqual(document.project.inserts[0].atTime, 1, "one drag is one step")
    }

    func testDraggingTheEndChangesHowLongItPlays() throws {
        let still = VideoInsertSegment(kind: .picture, atTime: 1, duration: 3, fileName: "a.png", displayName: "a.png", transition: 0.5)
        let footage = clip(at: 3, for: 1, of: 1.234)
        use([still, footage])
        var end = NSPoint(x: try block(still).maxX - 2, y: try block(still).minY + 6)
        try drag(from: end, through: [NSPoint(x: end.x + 60, y: end.y)])
        XCTAssertEqual(still.duration, 3.6, accuracy: 0.001, "as many seconds as the timeline has under those points")
        XCTAssertEqual(still.atTime, 1)
        XCTAssertEqual(editor.log.last, "insert 3.10", "its last whole picture")
        end = NSPoint(x: try block(footage).maxX - 2, y: try block(footage).minY + 6)
        try drag(from: end, through: [NSPoint(x: end.x + 300, y: end.y)])
        XCTAssertEqual(footage.duration, 1.234, accuracy: 0.0001, "all of the file and no more")
        try drag(from: end, through: [NSPoint(x: end.x - 900, y: end.y)])
        XCTAssertEqual(footage.duration, VideoInsertSegment.minDuration, accuracy: 0.0001)
    }

    func testTheLineUnderABlockScrubsThroughIt() throws {
        let insert = clip(at: 1, for: 4)
        use([insert])
        let rect = try block(insert), y = rect.maxY - 3, undoes = document.canUndo
        try mouse(.leftMouseDown, NSPoint(x: rect.minX + 1, y: y))
        XCTAssertEqual(editor.log, ["scrub", "insert 0.00"], "playback stops before the playhead moves, and goes on after")
        try mouse(.leftMouseDragged, NSPoint(x: rect.minX + 7 + (rect.width - 17) / 2, y: y + 30))
        XCTAssertEqual(try XCTUnwrap(editor.inside).offset, 2, accuracy: 0.05)
        try mouse(.leftMouseDragged, NSPoint(x: rect.maxX + 50, y: y))
        XCTAssertEqual(try XCTUnwrap(editor.inside).offset, 4, accuracy: 0.001)
        try mouse(.leftMouseUp, NSPoint(x: rect.maxX + 50, y: y))
        XCTAssertEqual(editor.log.last, "end")
        XCTAssertEqual(document.canUndo, undoes)
        // Moving the playhead along the recording goes through a block too.
        editor.log = []
        try drag(from: NSPoint(x: timeline.x(for: 0.5), y: 10), through: [NSPoint(x: timeline.x(for: 0.8), y: 10), NSPoint(x: rect.midX, y: rect.midY)])
        XCTAssertEqual(Array(editor.log.prefix(3)), ["scrub", "seek 0.50", "seek 0.80"])
        XCTAssertEqual(try XCTUnwrap(editor.inside).offset, 2, accuracy: 0.2)
    }

    // MARK: Trimming

    func testATrimEdgeTakesAlongWhatSitsOnIt() throws {
        let intro = clip(at: 0, for: 1), title = clip(at: 1, for: 1), outro = clip(at: 4, for: 1)
        use([intro, title, outro])
        let undoes = document.canUndo
        // Past the title, which stays where it is and isn't played any more.
        try drag(from: clipLane(0), through: [clipLane(0.6), clipLane(1), clipLane(1.6)])
        XCTAssertEqual(document.project.trimStart, 1.6, accuracy: 0.001)
        XCTAssertEqual([intro, title, outro].map(\.atTime), [document.project.trimStart, 1, 4])
        XCTAssertEqual(editor.log.last, "recording 1.60", "the recording shows, not the intro in front of it")
        XCTAssertTrue(undoes)
        try drag(from: clipLane(4), through: [clipLane(3.4), clipLane(2.6)])
        XCTAssertEqual(outro.atTime, document.project.trimEnd)
        XCTAssertEqual(document.project.trimEnd, 2.6, accuracy: 0.001)
        XCTAssertEqual(editor.log.last, "recording 2.60")
        document.undo()
        XCTAssertEqual(document.project.trimEnd, 4)
        XCTAssertEqual(document.project.inserts.map(\.atTime), [1.6, 1, 4])
        document.undo()
        XCTAssertEqual(document.project.inserts.map(\.atTime), [0, 1, 4])
    }

    // MARK: Files dropped on it

    func testFilesLandWhereTheyAreDroppedInNameOrder() throws {
        use([]) { $0.trimStart = 1; $0.trimEnd = 3 }
        let y = timeline.laneRect(.edits).midY
        func location(_ time: Double) -> NSPoint { timeline.convert(NSPoint(x: timeline.x(for: time), y: y), to: nil) }
        let files = ["Clip 10.mov", "music.mp3", "Clip 2.mp4", "photo.HEIC", "notes.txt"].map { directory.appendingPathComponent($0) }
        let drag = DraggedFiles(files, at: location(2))
        XCTAssertEqual(timeline.draggingEntered(drag), .copy)
        XCTAssertFalse(timeline.inserts.dropLine.isHidden)
        XCTAssertEqual(timeline.inserts.dropLine.frame.midX, timeline.x(for: 2), accuracy: 0.1, "a line where they will play")
        XCTAssertFalse(timeline.inserts.dropLane.isHidden)
        drag.draggingLocation = location(3.7)
        XCTAssertEqual(timeline.draggingUpdated(drag), .copy)
        XCTAssertEqual(timeline.inserts.dropLine.frame.midX, timeline.x(for: 3), accuracy: 0.1, "not where nothing plays")
        XCTAssertTrue(timeline.performDragOperation(drag))
        let dropped = try XCTUnwrap(editor.dropped.first)
        XCTAssertEqual(dropped.time, 3, accuracy: 0.001)
        XCTAssertEqual(dropped.files.media.map(\.lastPathComponent), ["Clip 2.mp4", "Clip 10.mov", "photo.HEIC"])
        XCTAssertEqual(dropped.files.sounds.map(\.lastPathComponent), ["music.mp3"])
        XCTAssertTrue(timeline.inserts.dropLine.isHidden)
        XCTAssertTrue(timeline.inserts.dropLane.isHidden)

        let useless = DraggedFiles([directory.appendingPathComponent("notes.txt")], at: location(2))
        XCTAssertEqual(timeline.draggingEntered(useless), [])
        XCTAssertFalse(timeline.performDragOperation(useless))
        XCTAssertTrue(timeline.inserts.dropLine.isHidden)
        XCTAssertEqual(editor.dropped.count, 1)
        // Leaving again takes the marks away.
        _ = timeline.draggingEntered(drag)
        timeline.draggingExited(drag)
        XCTAssertTrue(timeline.inserts.dropLine.isHidden)
    }
}

/// Files under the pointer, as Finder hands them over.
final class DraggedFiles: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation: NSPoint
    init(_ files: [URL], at place: NSPoint) {
        draggingLocation = place
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files as [NSURL])
    }
    deinit { draggingPasteboard.releaseGlobally() }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
