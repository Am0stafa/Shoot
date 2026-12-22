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

    func testRemovingAllIsOneStep() {
        document.select(.zoom(document.project.zooms[0].id))
        document.removeAllZooms()
        XCTAssertTrue(document.project.zooms.isEmpty)
        XCTAssertNil(document.selection)
        document.undo()
        XCTAssertEqual(document.project.zooms.count, 3)
    }
}
