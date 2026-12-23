import AVFoundation
import XCTest

/// The playhead is often in the middle of a frame when a cover is added there,
/// and its edge is dragged to any moment. The frame that is up then is covered
/// from its beginning: the file would show it uncovered for a moment that nobody
/// notices when looking through the video.
@MainActor
final class CoverStartTests: XCTestCase {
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

    func testTheFrameItStartsInIsCovered() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        for kind in Kind.allCases {
            // In the middle of the frame from 0.5 to 0.5333, and at the start of the one from 0.8.
            let shown = try await uncovered(movie, kind, [(0.52, 0.6), (0.8, 0.9)])
            XCTAssertEqual(shown.count, 60)
            XCTAssertEqual(shown.indices.filter { !shown[$0] }, Array(30...36) + Array(48...54), "\(kind)")
        }
    }

    /// Everyone can see what is up for so long. The cover starts where it was put.
    func testAFrameThatHasBeenUpForLongerStays() async throws {
        let movie = try await ExportFixture.movie(in: directory, fps: 5, frames: 5)
        for kind in Kind.allCases {
            let shown = try await uncovered(movie, kind, [(0.27, 0.3), (0.55, 0.65)])
            XCTAssertEqual(shown.count, 60)
            XCTAssertEqual(shown.indices.filter { !shown[$0] }, Array(12...18) + Array(33...39), "\(kind)")
        }
    }

    /// At a cut the frame before it can be of another page. It isn't covered for
    /// one that comes after it.
    func testACoverBehindACut() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        for kind in Kind.allCases {
            let shown = try await uncovered(movie, kind, [(0.52, 0.6)]) { $0.cuts = [VideoCutSegment(startTime: 0.2, endTime: 0.5)] }
            XCTAssertEqual(shown.count, 42)
            XCTAssertEqual(shown.indices.filter { !shown[$0] }, Array(12...18), "\(kind)")
        }
    }
}
