import AVFoundation
import XCTest

/// Moments marked while recording, from the take's folder to zooms and
/// chapters of the finished video.
@MainActor
final class VideoMarkerToolsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Four seconds of a recording in the library.
    private func take(markers: [Double] = []) async throws -> URL {
        let movie = try await StudioAudioFixture.recordedTake(in: directory, seconds: 4, microphone: nil)
        if !markers.isEmpty {
            try JSONEncoder().encode(RecordingMarkers(markers: markers.map { .init(time: $0) })).write(to: RecordingMarkers.url(forMovie: movie))
        }
        return movie
    }

    /// The pointer goes from a quarter to three quarters of the width at 2 s.
    private func movePointer(in movie: URL) throws {
        let size = CGSize(width: 64, height: 64)
        var data = try CursorTelemetry.encodeHeader(.init(sourcePointSize: size, pixelSize: size, frameRate: 30,
                                                          cursorHiddenInVideo: false, overlaysInTelemetry: false))
        CursorTelemetry.encode(.start(time: 100), into: &data)
        for step in 0...400 {
            CursorTelemetry.encode(.move(time: 100 + Double(step) / 100, x: step < 200 ? 0.25 : 0.75, y: 0.4), into: &data)
        }
        try data.write(to: movie.deletingLastPathComponent().appendingPathComponent(CursorTelemetry.filename))
    }

    // MARK: From the recording

    func testANewProjectTakesTheMarkersOfItsRecordingOnce() async throws {
        let movie = try await take(markers: [2.5, 0.5, 3.9, 9])
        let document = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertEqual(document.project.markers.map(\.time), [0.5, 2.5, 3.9], "in order, and none behind the end")
        XCTAssertEqual(Set(document.project.markers.map(\.id)).count, 3)
        XCTAssertFalse(document.canUndo, "opening a recording is no edit")
        XCTAssertFalse(document.isDirty)
        let plain = VideoProject(sourceDuration: 4, look: VideoLook())
        plain.markers = document.project.markers
        XCTAssertFalse(plain.hasEdits, "a copy of the file is still all an export needs")

        document.edit([.segments]) { $0.markers.removeFirst() }
        document.saveNow(synchronously: true)
        let again = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertFalse(again.isNewProject)
        XCTAssertEqual(again.project.markers, document.project.markers, "a deleted one doesn't come back")
    }

    func testAMovieFromElsewhereBringsNoMarkers() async throws {
        let movie = try await StudioAudioFixture.take(in: directory, seconds: 1, microphone: nil)
        try JSONEncoder().encode(RecordingMarkers(markers: [.init(time: 0.5)])).write(to: RecordingMarkers.url(forMovie: movie))
        let document = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertTrue(document.isNewProject)
        XCTAssertTrue(document.project.markers.isEmpty)
    }

    func testARecordingWithoutMarkersHasNone() async throws {
        let movie = try await take()
        let without = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertTrue(without.project.markers.isEmpty)
        try Data("no markers".utf8).write(to: RecordingMarkers.url(forMovie: movie))
        let unreadable = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertTrue(unreadable.project.markers.isEmpty)
    }

    // MARK: Zooms

    func testZoomsGoToWhereThePointerWas() async throws {
        let movie = try await take(markers: [0.6, 3.4])
        try movePointer(in: movie)
        let document = try await StudioAudioFixture.document(for: movie, in: directory)
        document.edit([.timing, .segments]) { project in
            project.cuts = [VideoCutSegment(startTime: 1.9, endTime: 2.3)]
            project.look.zoom.defaultLevel = 2.4
            project.look.zoom.transition = .snappy
        }
        XCTAssertEqual(document.markersWithoutZoom.count, 2)
        let added = document.addZooms(at: document.project.markers.map(\.time))
        let zooms = document.project.zooms
        XCTAssertEqual(zooms.map(\.id), added)
        XCTAssertEqual(zooms.map(\.startTime), [0, 2.5], "each stays on its side of the cut")
        XCTAssertEqual(zooms.map(\.endTime), [1.9, 4])
        XCTAssertEqual(zooms[0].center.x, 0.25, accuracy: 0.01)
        XCTAssertEqual(zooms[1].center.x, 0.75, accuracy: 0.01)
        for zoom in zooms {
            XCTAssertEqual(zoom.center.y, 0.4, accuracy: 0.01)
            XCTAssertEqual(zoom.zoomLevel, 2.4)
            XCTAssertEqual(zoom.fadeIn, VideoZoomStyle.Transition.snappy.duration)
            XCTAssertTrue(zoom.followsCursor)
            XCTAssertFalse(zoom.isAutomatic, "Auto Zoom works around it")
        }
        XCTAssertTrue(document.markersWithoutZoom.isEmpty)
        XCTAssertTrue(document.addZooms(at: document.project.markers.map(\.time)).isEmpty, "a second click adds none")
        XCTAssertEqual(document.zoom(at: 3.4)?.id, added[1])
        XCTAssertNil(document.zoom(at: 2.1))
        document.undo()
        XCTAssertTrue(document.project.zooms.isEmpty, "all in one step")
        XCTAssertEqual(document.project.cuts.count, 1)
    }

    func testWithoutPointerDataAZoomStaysInTheMiddle() async throws {
        let movie = try await StudioAudioFixture.take(in: directory, seconds: 4, microphone: nil)
        let document = try await StudioAudioFixture.document(for: movie, in: directory)
        XCTAssertEqual(document.addZooms(at: [2]).count, 1)
        XCTAssertEqual(document.project.zooms[0].center, CGPoint(x: 0.5, y: 0.5))
        XCTAssertFalse(document.project.zooms[0].followsCursor)
    }

    func testAMarkerThatIsNotShownNeedsNoZoom() async throws {
        let document = try await StudioAudioFixture.document(for: take(markers: [0.5, 2, 3.5]), in: directory)
        document.edit([.timing, .segments]) { project in
            project.trimStart = 1
            project.cuts = [VideoCutSegment(startTime: 1.8, endTime: 2.2)]
        }
        XCTAssertEqual(document.markersWithoutZoom.map(\.time), [3.5])
        XCTAssertEqual(document.addZooms(at: document.project.markers.map(\.time)).count, 1)
    }

    // MARK: Chapters

    func testTimesAreThoseOfTheFinishedVideo() async throws {
        let document = try await StudioAudioFixture.document(for: take(markers: [0.5, 2, 3.5]), in: directory)
        document.edit([.timing, .segments]) { project in
            project.trimStart = 1
            project.cuts = [VideoCutSegment(startTime: 1.5, endTime: 2.5)]
            project.speeds = [VideoSpeedSegment(startTime: 3, endTime: 4, speedFactor: 2)]
            project.markers[1].title = "Second"
        }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        XCTAssertNil(playback.finishedTime(ofMoment: 0.5), "trimmed away")
        XCTAssertEqual(try XCTUnwrap(playback.finishedTime(ofMoment: 2)), 0.5, accuracy: 0.000_1, "where the cut is")
        XCTAssertEqual(try XCTUnwrap(playback.finishedTime(ofMoment: 3.5)), 1.25, accuracy: 0.000_1)
        let chapters = document.chapters(in: playback.finishedPieces)
        XCTAssertEqual(chapters.text, "0:00 Second\n0:01 Chapter 2")
        // The pieces follow every change.
        document.edit([.timing, .segments]) { $0.cuts = [] }
        XCTAssertEqual(try XCTUnwrap(playback.finishedTime(ofMoment: 3.5)), 2.25, accuracy: 0.000_1)
    }

    func testTheRuleIsOnlyExplainedWhenItIsBroken() {
        func chapters(_ times: [Double], of seconds: Double) -> VideoChapters {
            VideoChapters(markers: times.map { VideoMarker(time: $0, title: "at \(Int($0))") },
                          pieces: [VideoSpeeds.Piece(kind: .normal, srcStart: 0, srcEnd: seconds, compositionDuration: seconds)], trim: 0...seconds,
                          opening: "Intro", untitled: { "\($0)" })
        }
        XCTAssertNil(chapters([], of: 60).hint)
        XCTAssertNil(chapters([0, 20, 40], of: 60).hint)
        XCTAssertNotNil(chapters([0, 20], of: 60).hint, "two are too few")
        XCTAssertNotNil(chapters([0, 20, 40, 55], of: 60).hint, "five seconds are too short")
    }
}
