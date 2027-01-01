import AVFoundation
import XCTest

/// Going through a video frame by frame adds up fractions, and the sum is often a
/// hair before the frame that is on screen. An edit made there begins with that frame,
/// not with the one before.
@MainActor
final class EditOnAFrameTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// Where the arrow key is after so many presses.
    private func pressed(_ times: Int) -> Double { (0..<times).reduce(0.0) { time, _ in time + 1 / 30.0 } }

    func testEverythingBeginsWithTheFrameOnScreen() async throws {
        let movie = AVURLAsset(url: try await ExportFixture.movie(in: directory, frames: 30))
        let isBefore = (1..<29).filter { pressed($0) < Double($0) / 30 }
        XCTAssertFalse(isBefore.isEmpty)
        for index in 1..<29 {
            let start = pressed(index), frame = CMTime(value: CMTimeValue(index), timescale: 30), end = pressed(index + 1)
            let insert = VideoCompositionBuilder.InsertInput(id: UUID(), asset: movie, mediaStart: start)
            let overlay = VideoCompositionBuilder.OverlayInput(id: UUID(), asset: movie, startTime: start, duration: 0.2, mediaStart: start)
            let pieces = [VideoSpeeds.Piece(kind: .insert, srcStart: start, srcEnd: start, compositionDuration: 0.2, insertID: insert.id),
                          VideoSpeeds.Piece(kind: .normal, srcStart: start, srcEnd: end, compositionDuration: end - start)]
            let built = try VideoCompositionBuilder.build(asset: movie, pieces: pieces, includeAudio: false, overlays: [overlay], inserts: [insert])
            func first(_ track: AVAssetTrack?, at time: Double) throws -> CMTimeRange {
                try XCTUnwrap(track?.segment(forTrackTime: CMTime(seconds: time, preferredTimescale: 600))).timeMapping.source
            }
            let recording = try first(built.videoTrack, at: 0.21)
            XCTAssertEqual(CMTimeCompare(recording.start, frame), 0, "\(index): \(recording.start.seconds)")
            XCTAssertLessThanOrEqual(CMTimeCompare(recording.end, CMTimeAdd(frame, CMTime(value: 1, timescale: 30))), 0, "nothing of the next frame")
            let clip = built.composition.track(withTrackID: try XCTUnwrap(built.insertPlacements[insert.id]?.trackID))
            XCTAssertEqual(CMTimeCompare(try first(clip, at: 0.01).start, frame), 0, "\(index), a clip")
            let above = built.composition.track(withTrackID: try XCTUnwrap(built.overlayPlacements[overlay.id]).trackID)
            XCTAssertEqual(CMTimeCompare(try first(above, at: 0.21).start, frame), 0, "\(index), an overlay")
        }
    }

    /// The same in a finished file.
    func testATrimmedVideoBeginsWithTheFrameOnScreen() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        let document = try await ExportFixture.document(movie, in: directory)
        XCTAssertLessThan(pressed(6), 0.2)
        document.edit([.timing, .render]) { $0.trimStart = self.pressed(6) }
        let output = directory.appendingPathComponent("trimmed.mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: output).export(to: output)
        XCTAssertEqual(try ExportedMovie.read(output).frames().map { ExportedMovie.number(of: $0) }, (6..<30).map { $0 % 16 })
    }

    func testTheClosestTick() {
        XCTAssertEqual(CMTime(seconds: 0.19999999999999998, preferredTimescale: 600).value, 119, "why it isn't used")
        XCTAssertEqual(CMTime.nearest(0.19999999999999998, timescale: 600), CMTime(value: 120, timescale: 600))
        XCTAssertEqual(CMTime.nearest(-0.0009, timescale: 600).value, -1)
        // No tick is close to these. They are what they were.
        for value in [Double.nan, .infinity, 1e300] {
            XCTAssertEqual(CMTimeCompare(CMTime.nearest(value, timescale: 600), CMTime(seconds: value, preferredTimescale: 600)), 0, "\(value)")
        }
    }
}
