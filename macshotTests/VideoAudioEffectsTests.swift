import AVFoundation
import XCTest

/// Click and key sounds: where they are heard in what comes out.
@MainActor
final class VideoAudioEffectsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Fixture = StudioAudioFixture

    private func open(seconds: Double = 6, microphone: Fixture.Sound? = nil, clicks: [ClosedRange<Double>], keys: [Double] = []) async throws -> VideoEditorDocument {
        let take = try await Fixture.recordedTake(in: directory, seconds: seconds, microphone: microphone, clicks: clicks, keys: keys)
        let document = try await Fixture.document(for: take, in: directory)
        document.edit(.all) { $0.look = VideoLook() }
        return document
    }

    /// When something is heard after at least 20 ms of silence.
    private func onsets(in samples: [Float], above threshold: Float = 0.03) -> [Double] {
        var found: [Double] = [], quiet = Int(Fixture.rate)
        for (index, sample) in samples.enumerated() {
            if abs(sample) < threshold { quiet += 1; continue }
            if quiet >= Int(0.02 * Fixture.rate) { found.append(Double(index) / Fixture.rate) }
            quiet = 0
        }
        return found
    }

    private func assertOnsets(_ samples: [Float], _ expected: [Double], file: StaticString = #filePath, line: UInt = #line) {
        let found = onsets(in: samples)
        XCTAssertEqual(found.count, expected.count, "\(found)", file: file, line: line)
        for (found, expected) in zip(found, expected) { XCTAssertEqual(found, expected, accuracy: 0.004, file: file, line: line) }
    }

    func testTheyFollowTheEdit() async throws {
        let document = try await open(clicks: [1...1.1, 2...2.1, 3.5...3.6, 5...5.1], keys: [1.5, 2.2, 4.5])
        document.edit(.all) { project in
            project.look.soundEffects.clicks = true
            project.look.soundEffects.keys = true
            project.cuts = [VideoCutSegment(startTime: 1.8, endTime: 2.4)]
            project.speeds = [VideoSpeedSegment(startTime: 3, endTime: 4, speedFactor: 2)]
            project.freezes = [VideoFreezeSegment(atTime: 4.2, holdDuration: 1)]
        }
        // What was clicked in the cut is gone, the sped-up click comes twice
        // as soon, and what follows the held frame a second later.
        let expected = [1, 1.1, 1.5, 2.65, 2.7, 4.4, 4.9, 5]
        for quality in [VideoQuality.medium, .high] {
            let file = try await Fixture.export(document, quality: quality, in: directory)
            assertOnsets(try Fixture.samples(of: file), expected)
            let duration = try await file.load(.duration).seconds
            XCTAssertEqual(duration, 5.9, accuracy: 0.04, "as long as the edit")
        }
        document.edit(.all) { $0.look.soundEffects.keys = false }
        assertOnsets(try Fixture.samples(of: try await Fixture.export(document, in: directory)), [1, 1.1, 2.65, 2.7, 4.9, 5])
    }

    func testTheyKeepTheirVolumeWhenTheRecordingIsMuted() async throws {
        let document = try await open(seconds: 3, microphone: Fixture.tone(440, 0.2), clicks: [1...1.2])
        document.edit(.all) { $0.look.soundEffects.clicks = true; $0.muted = true }
        let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        assertOnsets(samples, [1, 1.2])
        document.edit(.all) { $0.look.soundEffects.volume = 2 }
        let louder = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(Fixture.peak(louder, 0.99, 1.05), 2 * Fixture.peak(samples, 0.99, 1.05), accuracy: 0.05)
        // Over the recording, which plays on at its own volume.
        document.edit(.all) { $0.muted = false }
        let both = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(Fixture.level(of: 440, in: both, at: 2, over: 0.1), 0.2, accuracy: 0.01)
        XCTAssertGreaterThan(Fixture.peak(both, 1, 1.02), Fixture.peak(both, 1.5, 2) + 0.05)
    }

    func testAFileIsOnlyCopiedWithoutThem() async throws {
        let document = try await open(seconds: 2, microphone: Fixture.tone(440, 0.2), clicks: [1...1.1])
        let exporter = VideoEditorExporter(document: document)
        var settings = VideoExportSettings()
        settings.quality = .high
        func pieces() -> [VideoSpeeds.Piece] { VideoRenderPlanner.pieces(project: document.project, from: document.project.trimStart, to: document.project.trimEnd) }
        XCTAssertFalse(exporter.needsRender(settings))
        XCTAssertEqual(document.sounds.addedSoundCount(project: document.project, pieces: pieces()), 0)
        document.edit(.all) { $0.look.soundEffects.keys = true }
        XCTAssertFalse(exporter.needsRender(settings), "nothing was typed")
        document.edit(.all) { $0.look.soundEffects.clicks = true }
        XCTAssertTrue(exporter.needsRender(settings))
        XCTAssertEqual(document.sounds.addedSoundCount(project: document.project, pieces: pieces()), 1)
        document.edit(.all) { $0.trimEnd = 0.8 }
        XCTAssertEqual(document.sounds.addedSoundCount(project: document.project, pieces: pieces()), 0, "nothing is clicked in what is left")
    }

    // MARK: Preview

    private func file(of result: VideoCompositionBuilder.Result) throws -> URL {
        let sound = try XCTUnwrap(result.sounds.first { $0.source == .effects })
        return try XCTUnwrap(sound.track.segments.first?.sourceURL)
    }

    func testThePreviewMakesThemOnce() async throws {
        let document = try await open(clicks: [1...1.1, 4...4.1])
        document.edit(.all) { $0.look.soundEffects.clicks = true }
        let planner = VideoRenderPlanner(document: document)
        func preview() throws -> VideoCompositionBuilder.Result {
            try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: true, isPreview: true)
        }
        var playing: VideoCompositionBuilder.Result? = try preview()
        let made = try file(of: try XCTUnwrap(playing))
        document.edit(.all) { $0.look.soundEffects.volume = 0.5; $0.trimStart = 0.5; $0.fadeOut = 1 }
        XCTAssertEqual(try file(of: try preview()), made)
        document.edit(.all) { $0.cuts = [VideoCutSegment(startTime: 2, endTime: 3)] }
        XCTAssertNotEqual(try file(of: try preview()), made)
        // The player may still be playing the one before.
        XCTAssertTrue(FileManager.default.fileExists(atPath: made.path))
        playing = nil
        let limit = Date(timeIntervalSinceNow: 5)
        while FileManager.default.fileExists(atPath: made.path), Date() < limit { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.path), "and then it goes away")
    }

    func testTurningThemOnWhileItPlaysKeepsTheVolumeLive() async throws {
        let document = try await open(clicks: [1...1.1])
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        playback.player.volume = 0
        let before = playback.itemGeneration
        document.edit(.all) { $0.look.soundEffects.clicks = true }
        playback.rebuild()
        XCTAssertEqual(playback.itemGeneration, before + 1, "the player gets the sound")
        document.edit(.all) { $0.look.soundEffects.volume = 0.25 }
        playback.rebuild()
        XCTAssertEqual(playback.itemGeneration, before + 1)
        XCTAssertNotNil(playback.player.currentItem?.audioMix)
    }
}
