import XCTest

/// Going through many zooms, and changing all of them at once.
@MainActor
final class VideoZoomToolsTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await StudioAudioFixture.document(for: StudioAudioFixture.take(in: directory, seconds: 4, microphone: nil), in: directory)
        // Not in the order they play.
        document.edit([.segments]) { project in
            project.zooms = [
                VideoZoomSegment(startTime: 2, endTime: 2.8, zoomLevel: 2, fadeIn: 0.2, fadeOut: 0.3, isAutomatic: true),
                VideoZoomSegment(startTime: 0.5, endTime: 1.3, zoomLevel: 1.5, fadeIn: 0.5, fadeOut: 0.6),
                VideoZoomSegment(startTime: 3, endTime: 3.9, zoomLevel: 3, fadeIn: 0.7, fadeOut: 0.8, isAutomatic: true),
            ]
        }
    }

    override func tearDown() async throws {
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func next(_ forward: Bool, from time: Double = 0) -> Double? { document.neighboringZoom(forward: forward, from: time)?.startTime }

    func testFromOneZoomToTheNext() {
        let ids = document.project.zooms.map(\.id)
        document.select(.zoom(ids[0]))
        XCTAssertEqual(next(true), 3)
        XCTAssertEqual(next(false, from: 4), 0.5, "from the selected one, wherever the playhead is")
        document.select(.zoom(ids[1]))
        XCTAssertNil(next(false))
        document.select(.zoom(ids[2]))
        XCTAssertNil(next(true))
        XCTAssertEqual(ids.map { document.number(ofZoom: $0) }, [2, 1, 3])
        XCTAssertNil(document.number(ofZoom: UUID()))
    }

    func testWithoutASelectedZoomThePlayheadCounts() {
        XCTAssertEqual(next(true, from: 0), 0.5)
        XCTAssertEqual(next(true, from: 2.4), 3)
        XCTAssertEqual(next(false, from: 2.4), 2, "the one it is in begins before it")
        XCTAssertNil(next(false, from: 0.5))
        XCTAssertNil(next(true, from: 3))
    }

    func testAllGetTheLevelOrTheSpeedOfOne() {
        let id = document.project.zooms[1].id
        document.giveAllZooms(.level, of: id)
        XCTAssertEqual(document.project.zooms.map(\.zoomLevel), [1.5, 1.5, 1.5])
        XCTAssertEqual(document.project.zooms.map(\.fadeIn), [0.2, 0.5, 0.7])
        document.giveAllZooms(.speed, of: id)
        XCTAssertEqual(document.project.zooms.map(\.fadeIn), [0.5, 0.5, 0.5])
        XCTAssertEqual(document.project.zooms.map(\.fadeOut), [0.6, 0.6, 0.6])
        XCTAssertEqual(document.project.zooms.map(\.isAutomatic), [true, false, true])
        document.undo()
        document.undo()
        XCTAssertEqual(document.project.zooms.map(\.zoomLevel), [2, 1.5, 3])
        XCTAssertEqual(document.project.zooms.map(\.fadeIn), [0.2, 0.5, 0.7])
    }

    /// A recording that fills the canvas shows closer already, so an automatic
    /// zoom goes less close there than its level says. Whatever is done to it by
    /// hand, it mustn't jump closer.
    func testZoomsStayAsCloseAsTheyLookWhereTheRecordingFillsTheCanvas() throws {
        document.edit([.render, .segments]) { project in
            project.look.frame.aspect = .vertical9x16
            project.look.frame.fillsCanvas = true
            project.look.zoom.defaultLevel = 2
        }
        let window = try XCTUnwrap(document.fillWindow)
        func check(_ levels: [CGFloat], _ message: String = "", line: UInt = #line) {
            let shown = document.project.zooms.map { $0.shownLevel(in: window) }
            XCTAssertEqual(shown.count, levels.count, message, line: line)
            for (seen, level) in zip(shown, levels) { XCTAssertEqual(seen, level, accuracy: 0.000_1, message, line: line) }
        }
        check([1.562_5, 1.5, 2.125], "36 of the recording's 64 columns show")

        document.giveAllZooms(.level, of: document.project.zooms[2].id)
        check([2.125, 2.125, 2.125])
        XCTAssertEqual(document.project.zooms.map(\.isAutomatic), [true, false, true])
        document.edit([.render, .segments]) { $0.zooms[1].set(level: 4.5, in: window) }
        document.giveAllZooms(.level, of: document.project.zooms[1].id)
        check([4.5, 4.5, 4.5], "closer than an automatic one can get")
        document.undo()
        document.undo()
        document.undo()

        document.edit([.render, .segments]) { $0.zooms = [$0.zooms[0]] }
        XCTAssertNotNil(VideoItemCopies(document: document).duplicate(.zoom(document.project.zooms[0].id)))
        let timeline = VideoTimelineView(document: document)
        defer { timeline.tearDown() }
        timeline.nudge(.zoom(document.project.zooms[0].id), by: -0.5)
        XCTAssertEqual(document.addZooms(at: [0.4]).count, 1)
        XCTAssertEqual(document.project.zooms.map(\.startTime).sorted(), [0, 1.5, 2.8])
        XCTAssertEqual(document.project.zooms.map(\.isAutomatic), [false, false, false])
        check([1.562_5, 1.562_5, 1.562_5])
    }

    func testRemovingAllIsOneStep() {
        document.select(.zoom(document.project.zooms[0].id))
        document.removeAllZooms()
        XCTAssertTrue(document.project.zooms.isEmpty)
        XCTAssertNil(document.selection)
        document.undo()
        XCTAssertEqual(document.project.zooms.count, 3)
    }
}
