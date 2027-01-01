import Accelerate
import AVFoundation
import XCTest

/// Cleaning up a recorded microphone: what it does to a voice and to noise,
/// that nothing moves in time, and how an edit gets the result.
@MainActor
final class VideoAudioCleanupTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Fixture = StudioAudioFixture

    /// Someone speaks quietly, then loudly, over a steady hum.
    nonisolated private static let phrases = [1.0...2.5, 4.0...5.5]
    nonisolated private static let speaking: Fixture.Sound = { time in
        let hum = Fixture.tone(2_500, 0.004)(time)
        guard let phrase = phrases.firstIndex(where: { $0.contains(time) }) else { return hum }
        // Swells like syllables do.
        return hum + Fixture.tone(440, phrase == 0 ? 0.03 : 0.5)(time) * Float(0.75 + 0.25 * sin(2 * .pi * 4 * time))
    }

    /// A click every half second, each a little different.
    nonisolated private static let clicking: Fixture.Sound = { time in
        let since = time.truncatingRemainder(dividingBy: 0.5)
        guard time >= 0.5, since < 0.004 else { return 0 }
        let count = (time * 2).rounded(.down)
        return Float(0.6 * exp(-since * 900) * cos(2 * .pi * (1_500 + 170 * count) * since))
    }

    /// What cleans up where the system can't isolate voices.
    nonisolated private static let noIsolation: MicrophoneCleanup.Isolation = { _, _ in nil }

    /// Cleans up a take's microphone the way the editor does.
    private func cleaned(_ take: URL, isolation: @escaping MicrophoneCleanup.Isolation = noIsolation) async throws -> [Float] {
        let asset = AVURLAsset(url: take)
        let levels = try SoundLevels.read(Array(asset.tracks(withMediaType: .audio).prefix(1)), of: asset)
        let url = directory.appendingPathComponent(UUID().uuidString + ".m4a")
        try await MicrophoneCleanup.write(take, levels: levels, speech: SpeechDetector.spans(in: levels.voice), to: url, isolation: isolation)
        return try Fixture.samples(of: AVURLAsset(url: url))
    }

    /// How many samples later `other` has what `samples` has around `time`.
    private func delay(of other: [Float], against samples: [Float], at time: Double) -> Int {
        let start = Int(time * Fixture.rate), count = 9_600, reach = 6_000
        let pattern = Array(samples[start..<start + count]), area = Array(other[(start - reach)..<(start + count + reach)])
        var match = [Float](repeating: 0, count: 2 * reach)
        vDSP_conv(area, 1, pattern, 1, &match, 1, vDSP_Length(match.count), vDSP_Length(count))
        return (match.indices.max { match[$0] < match[$1] } ?? 0) - reach
    }

    func testNothingMovesInTime() async throws {
        let take = try await Fixture.take(in: directory, seconds: 6, microphone: Self.clicking)
        let original = try Fixture.samples(of: AVURLAsset(url: take))
        // Voice isolation takes most of a click out, but not all of it.
        for (name, isolation) in [("plain", Self.noIsolation), ("isolated", MicrophoneCleanup.systemIsolation)] {
            let clean = try await cleaned(take, isolation: isolation)
            XCTAssertEqual(clean.count, original.count, accuracy: 1_024)
            for time in [0.9, 2.9, 4.9] {
                XCTAssertEqual(delay(of: clean, against: original, at: time), 0, accuracy: 1, "at \(time), \(name)")
            }
        }
    }

    func testAMicrophoneThatStartsLateStaysLate() async throws {
        // Left to AVFoundation, the second one would come 10 ms early (see
        // `SoundReader`).
        for rate in [48_000.0, 44_100] {
            let movie = directory.appendingPathComponent("late-\(Int(rate)).mov")
            try await Fixture.write([(sound: Fixture.tone(440, 0.2), start: 8, seconds: 1)], rate: rate, to: movie)
            let clean = try await cleaned(movie)
            XCTAssertEqual(try XCTUnwrap(Fixture.start(of: 440, amplitude: 0.11, in: clean)), 8, accuracy: 0.003, "\(rate) Hz")
        }
    }

    func testQuietAndLoudPhrasesComeOutAlikeAndPausesQuieter() async throws {
        let take = try await Fixture.take(in: directory, seconds: 7, microphone: Self.speaking)
        let original = try Fixture.samples(of: AVURLAsset(url: take))
        let clean = try await cleaned(take)
        func voice(_ samples: [Float], _ time: Double) -> Double { Fixture.level(of: 440, in: samples, at: time, over: 0.5) }
        func hum(_ samples: [Float], _ time: Double) -> Double { Fixture.level(of: 2_500, in: samples, at: time, over: 0.2) }
        XCTAssertGreaterThan(voice(original, 4.75) / voice(original, 1.75), 15)
        XCTAssertLessThan(voice(clean, 4.75) / voice(clean, 1.75), 2)
        XCTAssertEqual(20 * log10(voice(clean, 4.75) / 2.0.squareRoot() / VoiceLeveler.target), 0, accuracy: 2, "in decibels")
        // Turned up with the quiet phrase, the hum would be louder than before.
        XCTAssertLessThan(hum(clean, 6.5), hum(original, 6.5) / 3)
        XCTAssertLessThan(hum(clean, 3.3) / voice(clean, 1.75), hum(original, 3.3) / voice(original, 1.75) / 4)
        XCTAssertLessThanOrEqual(Fixture.peak(clean, 0, 7), PeakLimiter.ceiling + 0.001)
    }

    func testAFilterThatFailsPartWayIsLeftOut() async throws {
        final class Failing: VoiceFilter {
            let latency = 0
            private var blocks = 0
            func process(_ samples: inout [Float]) throws {
                blocks += 1
                if blocks > 20 { throw CocoaError(.featureUnsupported) }
                samples = samples.map { _ in 0 }
            }
        }
        let take = try await Fixture.take(in: directory, seconds: 4, microphone: Self.clicking)
        let clean = try await cleaned(take, isolation: { _, _ in Failing() })
        let plain = try await cleaned(take)
        XCTAssertEqual(clean.count, plain.count)
        XCTAssertGreaterThan(Fixture.peak(clean, 0.49, 0.51), 0.3)
        XCTAssertEqual(zip(clean, plain).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 0.001)
    }

    func testVoiceIsolationTakesOutNoise() async throws {
        try XCTSkipIf(VoiceIsolation(sampleRate: 48_000, blockSize: 4_096) == nil, "this macOS has no voice isolation")
        var random = SeededGenerator(seed: 7)
        // Hiss at about 50 dB below full scale. Of noise as loud as a voice, with
        // no voice in it, the system lets some through.
        let noise = (0..<96_000).map { _ in Float.random(in: -0.005...0.005, using: &random) }
        let take = try await Fixture.take(in: directory, seconds: 4, microphone: { noise[Int($0 * 48_000) % noise.count] })
        let original = try Fixture.samples(of: AVURLAsset(url: take)), clean = try await cleaned(take, isolation: MicrophoneCleanup.systemIsolation)
        let before = vDSP.rootMeanSquare(original[48_000..<144_000]), after = vDSP.rootMeanSquare(clean[48_000..<144_000])
        XCTAssertLessThan(20 * log10(after / before), -15)
    }

    // MARK: In an edit

    private func document(_ sound: @escaping Fixture.Sound = VideoAudioCleanupTests.speaking) async throws -> VideoEditorDocument {
        let take = try await Fixture.take(in: directory, seconds: 7, microphone: sound)
        let document = try await Fixture.document(for: take, in: directory)
        // A tone is not a voice: isolating voices would take it out.
        document.sounds.cleaner.isolation = Self.noIsolation
        document.edit(.all) { $0.audio.cleansMicrophone = true }
        return document
    }

    private func files(of document: VideoEditorDocument) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: document.projectDirectory?.path ?? "")) ?? []).filter { $0.hasPrefix("clean-") }
    }

    func testAnExportWaitsForTheCleanUpAndKeepsIt() async throws {
        let document = try await document()
        document.edit(.all) { $0.cuts = [VideoCutSegment(startTime: 2.75, endTime: 3.75)] }
        XCTAssertFalse(document.sounds.isReady(for: document.project))
        XCTAssertTrue(VideoEditorExporter(document: document).needsRender(VideoExportSettings()))
        let exported = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(document.sounds.cleaner.state, .ready)
        let quiet = Fixture.level(of: 440, in: exported, at: 1.75, over: 0.4), loud = Fixture.level(of: 440, in: exported, at: 3.75, over: 0.4)
        XCTAssertGreaterThan(quiet, 0.05)
        XCTAssertLessThan(loud / quiet, 2.5, "the loud phrase, a second earlier")

        // Kept for the next time, and never written into the recording.
        let kept = files(of: document)
        XCTAssertEqual(kept.count, 1, "\(kept)")
        let file = try XCTUnwrap(document.projectMediaURL(kept[0]))
        let written = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int)
        let again = try await Fixture.document(for: document.source.originalURL, in: directory)
        again.edit(.all) { $0.audio.cleansMicrophone = true }
        try await again.sounds.waitUntilReady(for: again.project)
        XCTAssertEqual(again.sounds.cleaner.state, .ready)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int, written, "not made again")
        XCTAssertEqual(files(of: again), kept)
    }

    /// Turned off, or undone, while an export waits for it: the export keeps
    /// what it was asked for, and it doesn't wait for something nobody makes.
    func testAnExportEndsThoughTheCleanUpIsTurnedOffMeanwhile() async throws {
        let document = try await document()
        let cleaner = document.sounds.cleaner
        cleaner.onChange = {
            guard case .running = cleaner.state else { return }
            document.edit(.all) { $0.audio.cleansMicrophone = false }
            cleaner.update()
        }
        let job = try VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: directory.appendingPathComponent("export.mp4"))
        XCTAssertEqual(job.waitsFor, L("Getting the sound ready..."))
        let export = Task { try await job.export(to: directory.appendingPathComponent("export.mp4")) }
        let limit = Task { try await Task.sleep(nanoseconds: 60_000_000_000); export.cancel() }
        _ = try await export.value
        limit.cancel()
        XCTAssertFalse(document.project.audio.cleansMicrophone)
        XCTAssertEqual(cleaner.state, .idle, "the editor plays the original again")
        let exported = try Fixture.samples(of: AVURLAsset(url: directory.appendingPathComponent("export.mp4")))
        let quiet = Fixture.level(of: 440, in: exported, at: 1.75, over: 0.4), loud = Fixture.level(of: 440, in: exported, at: 4.75, over: 0.4)
        XCTAssertLessThan(loud / quiet, 2.5, "the file has the cleaned-up one")
    }

    func testAReplacedRecordingIsCleanedUpAgain() async throws {
        let first = try await Fixture.take(in: directory, seconds: 1, microphone: Fixture.tone(440))
        let second = try await Fixture.take(in: directory, seconds: 1, microphone: Fixture.tone(880))
        let name = try MicrophoneCleanup.fileName(for: first)
        XCTAssertEqual(try MicrophoneCleanup.fileName(for: first), name)
        XCTAssertNotEqual(try MicrophoneCleanup.fileName(for: second), name)
    }

    func testWhenItFailsTheOriginalPlays() async throws {
        let document = try await document(Fixture.tone(440, 0.3))
        // A file where the project's folder should be.
        let folder = try XCTUnwrap(document.projectDirectory)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: folder)
        try Data([1]).write(to: folder)
        var states: [VideoMicrophoneCleaner.State] = []
        document.sounds.cleaner.onChange = { states.append(document.sounds.cleaner.state) }
        let exported = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(states.last, .failed, "the editor's window is told")
        XCTAssertEqual(Fixture.level(of: 440, in: exported, at: 3, over: 0.2), 0.3, accuracy: 0.02)
        XCTAssertNotNil(VideoInspectorView.cleanupText(.failed))
    }

    func testTurningItOffStopsIt() async throws {
        let document = try await document()
        let cleaner = document.sounds.cleaner
        cleaner.update()
        XCTAssertEqual(cleaner.state, .running(nil))
        document.edit(.all) { $0.audio.cleansMicrophone = false }
        cleaner.update()
        XCTAssertEqual(cleaner.state, .idle)
        XCTAssertTrue(document.sounds.isReady(for: document.project))
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(cleaner.state, .idle)
        XCTAssertNil(cleaner.media)
        XCTAssertEqual(files(of: document), [], "nothing is left behind")
    }

    func testThePreviewSwitchesOnceItIsReady() async throws {
        let document = try await document()
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        XCTAssertFalse(playback.player.currentItem?.asset is AVComposition, "the recording plays meanwhile")
        let generation = playback.itemGeneration
        try await document.sounds.waitUntilReady(for: document.project)
        for _ in 0..<40 where playback.itemGeneration == generation { try await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertEqual(playback.itemGeneration, generation + 1)
        let composition = try XCTUnwrap(playback.player.currentItem?.asset as? AVComposition)
        let track = try XCTUnwrap(composition.tracks(withMediaType: .audio).first)
        XCTAssertEqual(track.segments.first { !$0.isEmpty }?.sourceURL?.lastPathComponent, files(of: document).first)
        document.edit([.render]) { $0.audio.cleansMicrophone = false }
        for _ in 0..<40 where playback.itemGeneration == generation + 1 { try await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertFalse(playback.player.currentItem?.asset is AVComposition)
    }
}
