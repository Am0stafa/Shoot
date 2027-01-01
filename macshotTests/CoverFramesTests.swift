import AVFoundation
import XCTest

/// The playhead is often in the middle of a frame when a cover is added there,
/// and its edges are dragged to any moment. The frames that are up then are covered
/// from beginning to end: the file would show them uncovered for a moment that
/// nobody notices when looking through the video.
@MainActor
final class CoverFramesTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private enum Kind: CaseIterable { case censor, drawing }

    /// When a frame of the 60 fps file shows the middle of the picture.
    /// - Parameter covers: Start and end of each.
    private func uncovered(_ movie: URL, _ kind: Kind, _ covers: [(Double, Double)], edit: (VideoProject) -> Void = { _ in }) async throws -> [Bool] {
        let document = try await ExportFixture.document(movie, in: directory)
        let canvas = VideoAnnotationSegment.canvasSize(forContent: document.contentSize)
        let middle = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        let boxes = try covers.map { start, end in
            try VideoAnnotationSegment.covering([(middle.applying(CGAffineTransform(scaleX: canvas.width, y: canvas.height)), .filledRectangle)],
                                                canvasSize: canvas, from: start, to: end)
        }
        document.edit([.render, .segments, .timing]) { project in
            edit(project)
            // It moves something between the frames, so the file has 60 of them.
            project.zooms = [VideoZoomSegment(startTime: 0, endTime: document.duration, zoomLevel: 1.05)]
            switch kind {
            case .censor: project.censors = covers.map { VideoCensorSegment(startTime: $0.0, endTime: $0.1, rect: middle, style: .solid) }
            case .drawing: project.annotations = boxes
            }
        }
        var settings = VideoExportSettings()
        settings.frameRate = .fixed(60)
        let output = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: output).export(to: output)
        return try ExportedMovie.read(output).frames().map { ExportedMovie.number(of: $0) >= 0 }
    }

    /// Which frames of the file are covered.
    private func covered(_ movie: URL, _ kind: Kind, _ covers: [(Double, Double)], count: Int = 60, line: UInt = #line,
                         edit: (VideoProject) -> Void = { _ in }) async throws -> [Int] {
        let shown = try await uncovered(movie, kind, covers, edit: edit)
        XCTAssertEqual(shown.count, count, line: line)
        return shown.indices.filter { !shown[$0] }
    }

    func testTheFramesItStartsAndEndsInAreCovered() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        for kind in Kind.allCases {
            // From the middle of the frame at 0.5 to the start of the one at 0.6, and from the start of the one at
            // 0.8 to the middle of the one at 0.9.
            var frames = try await covered(movie, kind, [(0.52, 0.6), (0.8, 0.92)])
            XCTAssertEqual(frames, Array(30...37) + Array(48...55), "\(kind)")
            // A hair before the next frame, as where one take ends and another begins.
            frames = try await covered(movie, kind, [(0.52, 0.598)])
            XCTAssertEqual(frames, Array(30...35), "\(kind)")
        }
    }

    /// Everyone can see what is up for so long. The cover starts and ends where it was put.
    func testAFrameThatIsUpForLonger() async throws {
        let movie = try await ExportFixture.movie(in: directory, fps: 5, frames: 5)
        for kind in Kind.allCases {
            let frames = try await covered(movie, kind, [(0.27, 0.32), (0.55, 0.65)])
            XCTAssertEqual(frames, Array(12...23) + Array(33...39), "\(kind)")
        }
    }

    /// A frame that is up for long in the recording can be there for a moment only in the
    /// video: where that begins or ends, at a cut, and in a part that plays faster.
    func testWhatIsLeftOfALongFrameInTheVideo() async throws {
        let movie = try await ExportFixture.movie(in: directory, fps: 5, frames: 5)
        for kind in Kind.allCases {
            var frames = try await covered(movie, kind, [(0.55, 0.65)], count: 12) { ($0.trimStart, $0.trimEnd) = (0.5, 0.7) }
            XCTAssertEqual(frames, Array(0...11), "\(kind), trimmed")
            frames = try await covered(movie, kind, [(0.55, 0.65)], count: 42) {
                $0.cuts = [VideoCutSegment(startTime: 0.2, endTime: 0.5)]
            }
            XCTAssertEqual(frames, Array(12...21), "\(kind), behind a cut")
            frames = try await covered(movie, kind, [(0.55, 0.65)], count: 15) {
                $0.speeds = [VideoSpeedSegment(startTime: 0, endTime: 1, speedFactor: 4)]
            }
            XCTAssertEqual(frames, Array(6...11), "\(kind), four times as fast")
        }
    }

    /// At a cut the frame before it can be of another page. It isn't covered for
    /// one that comes after it.
    func testACoverBehindACut() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        for kind in Kind.allCases {
            let frames = try await covered(movie, kind, [(0.52, 0.6)], count: 42) { $0.cuts = [VideoCutSegment(startTime: 0.2, endTime: 0.5)] }
            XCTAssertEqual(frames, Array(12...19), "\(kind)")
        }
    }

    /// The preview holds a frozen frame for as long as the file does.
    func testAFrozenFrame() async throws {
        let movie = AVURLAsset(url: try await ExportFixture.movie(in: directory, fps: 5, frames: 5))
        let frames = VideoCoverFrames(picture: movie.tracks(withMediaType: .video).first, frameDuration: CMTime(value: 1, timescale: 5))
        func times(frozenAt freeze: Double) -> CoverTimes {
            let project = VideoProject(sourceDuration: 1, look: VideoLook())
            (project.trimStart, project.trimEnd) = (0.5, 0.7)
            project.freezes = [VideoFreezeSegment(atTime: freeze, holdDuration: 1)]
            return frames.times(from: 0.55, to: 0.65, in: VideoRenderPlanner.pieces(project: project, from: 0.5, to: 0.7))
        }
        // The rest of either frame is seen for 0.05 s, or for a second longer.
        XCTAssertEqual(times(frozenAt: 0.6).start, 0.4, accuracy: 0.000_1)
        XCTAssertEqual(times(frozenAt: 0.6).end, 0.8, accuracy: 0.000_1)
        XCTAssertEqual(times(frozenAt: 0.52).start, 0.55)
        XCTAssertEqual(times(frozenAt: 0.52).end, 0.8, accuracy: 0.000_1)
        XCTAssertEqual(times(frozenAt: 0.68).start, 0.4, accuracy: 0.000_1)
        XCTAssertEqual(times(frozenAt: 0.68).end, 0.65)
    }
}
