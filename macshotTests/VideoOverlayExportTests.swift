import AVFoundation
import XCTest

/// Overlays that reach past an edge of the edit: one that is still playing
/// when the video ends, and one that is already on screen when it begins.
@MainActor
final class VideoOverlayExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// The lower right quarter: the recording's own number stays readable.
    private static let corner = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)

    /// - Parameter frames: Length of a movie; nil for a picture.
    private func overlay(_ mark: InsertFixture.Mark, frames: Int? = nil, in document: VideoEditorDocument, at time: Double,
                         for seconds: Double) async throws -> VideoOverlaySegment {
        let size = CGSize(width: 160, height: 90), name = "overlay-\(UUID().uuidString).\(frames == nil ? "png" : "mov")"
        let url = try XCTUnwrap(document.projectMediaURL(name))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let frames {
            try await InsertFixture.write(.init(mark: mark, size: size, frames: frames), to: url)
        } else {
            try InsertFixture.picture(mark, size: size, to: url)
        }
        return VideoOverlaySegment(kind: frames == nil ? .image : .video, fileName: name, displayName: name, startTime: time,
                                   duration: seconds, mediaDuration: frames.map { Double($0) / 30 } ?? 0, mediaSize: size, rect: Self.corner)
    }

    /// Checks every picture of an export, and the preview at the same moments.
    /// - Parameter expected: The overlay's mark, and its frame if it is a movie.
    private func check(_ document: VideoEditorDocument, lasts duration: Double, _ formats: [String] = ["high", "medium", "gif"],
                       expected: (Double) -> (mark: InsertFixture.Mark, number: Int?)?) async throws {
        func check(_ shot: InsertFixture.Shot, _ name: String) {
            let wanted = expected(shot.time + 0.001), moment = "\(name) at \(shot.time) s"
            XCTAssertEqual(shot.mark(in: Self.corner), wanted?.mark ?? .recording, moment)
            if let number = wanted?.number { XCTAssertEqual(shot.number(in: Self.corner), number, moment) }
        }
        for format in formats {
            let shots = try InsertFixture.shots(try await InsertFixture.export(document, format, to: directory))
            XCTAssertEqual(Double(shots.count), duration * (format == "gif" ? 10 : 30), accuracy: 0.5, format)
            for shot in shots { check(shot, format) }
        }
        for shot in try InsertFixture.preview(document, at: Array(stride(from: 0, to: duration - 0.001, by: 0.1))) { check(shot, "preview") }
    }

    // MARK: Past the end

    /// Its track made the composition longer than the picture: files went on
    /// after the end, silent, with the last picture standing still.
    func testAMovieThatOutlastsTheEditEndsWithIt() async throws {
        let document = try await InsertFixture.document(in: directory)
        let movie = try await overlay(.red, frames: 60, in: document, at: 3, for: 2)
        document.edit([.timing, .segments, .render]) { $0.overlays = [movie] }

        // Past the end of the recording itself.
        try await check(document, lasts: 4, ["medium"]) { $0 < 3 ? nil : (.red, Int(($0 - 3) * 30)) }

        document.edit([.timing]) { $0.trimStart = 1; $0.trimEnd = 3.5 }
        try await check(document, lasts: 2.5) { $0 < 2 ? nil : (.red, Int(($0 - 2) * 30)) }

        var settings = VideoExportSettings()
        settings.format = .audio
        let sound = directory.appendingPathComponent("sound.m4a")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: sound).export(to: sound)
        XCTAssertEqual(AVURLAsset(url: sound).duration.seconds, 2.5, accuracy: 0.03, "the sound alone")
    }

    /// The overlay plays in real time, so an edit that gets shorter after its
    /// start leaves less room for it.
    func testAMovieOverAnEditMadeShorterEndsWithIt() async throws {
        let document = try await InsertFixture.document(in: directory)
        let movie = try await overlay(.red, frames: 60, in: document, at: 2, for: 2)
        document.edit([.timing, .segments, .render]) { project in
            project.overlays = [movie]
            project.cuts = [VideoCutSegment(startTime: 2.5, endTime: 3)]
            project.speeds = [VideoSpeedSegment(startTime: 3, endTime: 4, speedFactor: 2)]
        }
        try await check(document, lasts: 3) { $0 < 2 ? nil : (.red, Int(($0 - 2) * 30)) }
    }

    /// Nothing may be longer than the picture: exports and the player go by
    /// the composition's length.
    func testNoOverlayMakesATimelineLonger() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let late = try await overlay(.red, frames: 60, in: document, at: 1, for: 2)
        document.edit([.timing, .segments, .render]) { $0.overlays = [late] }
        let planner = VideoRenderPlanner(document: document)
        for (from, to) in [(0.0, 2.0), (0, 1.0 + 1.0 / 3), (0, 1.0001), (0.7, 1.777)] {
            let built = try planner.processed(project: document.project, from: from, to: to, includeAudio: true)
            XCTAssertEqual(built.composition.duration, built.videoTrack.timeRange.end, "\(from) to \(to)")
        }
    }

    // MARK: Before the start

    /// Freezes, speed changes and cuts between the start of the overlay and the
    /// start of the edit decide how much of it is over by then.
    private func startLate(_ document: VideoEditorDocument) {
        document.edit([.timing, .segments, .render]) { project in
            project.freezes = [VideoFreezeSegment(atTime: 0.4, holdDuration: 0.3)]
            project.speeds = [VideoSpeedSegment(startTime: 0.6, endTime: 1, speedFactor: 2)]
            project.cuts = [VideoCutSegment(startTime: 1, endTime: 1.2)]
            project.trimStart = 1.5
        }
    }

    func testAMovieUnderWayWhenTheEditBeginsPlaysOn() async throws {
        let document = try await InsertFixture.document(in: directory)
        let movie = try await overlay(.blue, frames: 90, in: document, at: 0.2, for: 3)
        document.edit([.timing, .segments, .render]) { $0.overlays = [movie] }
        startLate(document)
        // From 0.2 to 1.5: 0.2 s, a freeze of 0.3, 0.2, then 0.4 at double
        // speed and 0.3 after the cut make 1.2 s.
        try await check(document, lasts: 2.5) { $0 < 1.8 ? (.blue, 36 + Int($0 * 30)) : nil }

        // Later still, and trimmed at its head.
        document.edit([.timing]) { $0.trimStart = 2; $0.overlays[0].mediaStart = 0.5; $0.overlays[0].duration = 2.5 }
        try await check(document, lasts: 2, ["medium"]) { $0 < 0.8 ? (.blue, 15 + 51 + Int($0 * 30)) : nil }
    }

    func testAPictureUnderWayWhenTheEditBeginsStays() async throws {
        let document = try await InsertFixture.document(in: directory)
        let picture = try await overlay(.blue, in: document, at: 0.2, for: 3)
        let gone = try await overlay(.red, in: document, at: 0.2, for: 1.1)
        // Its motion goes by the same clock: hidden 1.6 s after it appeared.
        let blinking = try await overlay(.yellow, in: document, at: 0.2, for: 3)
        blinking.keyframes = [VideoKeyframe(time: 0, value: .identity, easing: .hold),
                              VideoKeyframe(time: 1.6, value: VideoTransformValue(opacity: 0), easing: .hold)]
        document.edit([.timing, .segments, .render]) { $0.overlays = [picture, gone, blinking] }
        startLate(document)
        try await check(document, lasts: 2.5) { $0 < 0.4 ? (.yellow, nil) : $0 < 1.8 ? (.blue, nil) : nil }
    }

    /// The preview shows a title card where the trim begins; the overlay
    /// plays on under it.
    func testAnIntroUsesUpTheTimeOfAnOverlayUnderWay() async throws {
        let document = try await InsertFixture.document(in: directory)
        let movie = try await overlay(.blue, frames: 90, in: document, at: 0.5, for: 2)
        document.edit([.timing, .segments, .render]) { project in
            project.overlays = [movie]
            project.trimStart = 1
            project.inserts = [InsertFixture.card(.magenta, at: 1, for: 0.5)]
        }
        try await check(document, lasts: 3.5, ["medium"]) { $0 < 0.5 ? (.magenta, nil) : $0 < 1.5 ? (.blue, 15 + Int($0 * 30)) : nil }
    }

    /// An overlay whose start was cut out isn't shown, wherever the trim is,
    /// and one a rounding error before the trim starts with the edit.
    func testWhatCountsAsUnderWay() async throws {
        let document = try await InsertFixture.document(in: directory)
        let cut = try await overlay(.blue, frames: 60, in: document, at: 0.5, for: 2)
        document.edit([.timing, .segments, .render]) { project in
            project.overlays = [cut]
            project.cuts = [VideoCutSegment(startTime: 0.4, endTime: 0.6)]
            project.trimStart = 1
        }
        try await check(document, lasts: 3, ["medium"]) { _ in nil }

        document.edit([.timing, .segments, .render]) { $0.cuts = []; $0.overlays[0].startTime = 0.999_95 }
        try await check(document, lasts: 3, ["medium"]) { $0 < 2 ? (.blue, Int($0 * 30)) : nil }
    }
}
