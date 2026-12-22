import AVFoundation
import XCTest

/// Playing the dull parts of a recording faster: what a search finds in a real
/// file, what it leaves alone, and that sound and picture stay together.
@MainActor
final class VideoDullPartsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "videoSpeedUpFactor")
        try FileManager.default.removeItem(at: directory)
    }

    /// A tone while it is on, and silence otherwise.
    nonisolated private static func tone(_ frequency: Double, _ spans: ClosedRange<Double>...) -> StudioAudioFixture.Sound {
        let tone = StudioAudioFixture.tone(frequency)
        return { time in spans.contains { $0.contains(time) } ? tone(time) : 0 }
    }

    /// 24 seconds in which someone speaks from 0 to 2 s and from 12 to 13 s,
    /// clicks at 7 s and sees the screen change at 18 s.
    private func demo(microphone: StudioAudioFixture.Sound? = tone(440, 0...2, 12...13), system: StudioAudioFixture.Sound? = nil,
                      keys: [Double] = []) async throws -> VideoEditorDocument {
        let movie = try await StudioAudioFixture.recordedTake(in: directory, seconds: 24, microphone: microphone, system: system,
                                                              clicks: [7...7.1], keys: keys, shows: { $0 < 18 * 30 ? 0 : 4095 })
        return try await StudioAudioFixture.document(for: movie, in: directory)
    }

    private func check(_ found: [DullPartFinder.Span], _ expected: [DullPartFinder.Span], line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(found)", line: line)
        for (found, expected) in zip(found, expected) {
            XCTAssertEqual(found.0, expected.0, accuracy: 0.12, "\(found)", line: line)
            XCTAssertEqual(found.1, expected.1, accuracy: 0.12, "\(found)", line: line)
        }
    }

    // MARK: Idle time

    func testIdleTimeIsWhereNothingHappens() async throws {
        let document = try await demo()
        check(try await VideoDullParts(document: document).find(.idle), [(2.4, 6.7), (7.7, 11.7), (13.4, 17.7), (18.6, 24)])
    }

    /// Music goes on evenly for minutes, unlike speech.
    func testWhatTheMacPlaysCountsAsWell() async throws {
        let document = try await demo(system: Self.tone(880, 13.5...30))
        check(try await VideoDullParts(document: document).find(.idle), [(2.4, 6.7), (7.7, 11.7)])
    }

    func testASingleTrackCanHoldTheMacsSound() async throws {
        let document = try await demo(microphone: nil, system: Self.tone(880, 8...30))
        XCTAssertEqual(document.audioTrackCount, 1)
        check(try await VideoDullParts(document: document).find(.idle), [(0, 6.7)])
    }

    func testARecordingWithoutSoundIsOnlyLookedAt() async throws {
        let document = try await demo(microphone: nil)
        check(try await VideoDullParts(document: document).find(.idle), [(0, 6.7), (7.7, 17.7), (18.6, 24)])
    }

    func testOnlyTheEditIsSearched() async throws {
        let document = try await demo()
        document.edit([.timing, .segments]) { project in
            project.trimStart = 3
            project.trimEnd = 20
            project.cuts = [VideoCutSegment(startTime: 8, endTime: 8.4)]
        }
        check(try await VideoDullParts(document: document).find(.idle), [(3, 6.7), (8.4, 11.7), (13.4, 17.7)])
    }

    func testWhatCannotBeReadDoesNotPassForStillness() async throws {
        let document = try await demo()
        try FileManager.default.removeItem(at: document.source.mediaURL)
        do {
            _ = try await VideoDullParts(document: document).find(.idle)
            XCTFail("nobody knows what is heard")
        } catch VideoDullParts.Failure.unreadableSound {}
        XCTAssertFalse(document.canUndo)
    }

    func testASearchCanBeCancelled() async throws {
        let document = try await demo()
        let search = Task { try await VideoDullParts(document: document).find(.idle) }
        search.cancel()
        do {
            _ = try await search.value
            XCTFail("it went on")
        } catch is CancellationError {}
    }

    // MARK: Typing

    func testTypingIsFasterWhereNobodySpeaks() async throws {
        // From 3 to 6 seconds, with something said in the middle, and from 14 to 17.
        let document = try await demo(microphone: Self.tone(440, 0...1, 4.5...5), keys: Array(stride(from: 3.0, through: 6, by: 0.2)) + Array(stride(from: 14.0, through: 17, by: 0.2)))
        check(try await VideoDullParts(document: document).find(.typing), [(14.4, 17)])
        // An automatic zoom follows typing. Only while the camera stands still may that be faster.
        document.edit([.segments]) { $0.zooms = [VideoZoomSegment(startTime: 13.5, endTime: 17.2, fadeIn: 1.2, fadeOut: 0.4, isAutomatic: true)] }
        check(try await VideoDullParts(document: document).find(.typing), [(14.7, 16.8)])
        document.edit([.segments]) { $0.zooms[0].isAutomatic = false }
        check(try await VideoDullParts(document: document).find(.typing), [])
    }

    // MARK: What stays as it is

    func testEverythingPlacedKeepsItsPace() {
        let project = VideoProject(sourceDuration: 100, look: VideoLook())
        func isFree(_ start: Double, _ end: Double, _ kind: VideoDullParts.Kind = .idle) -> Bool {
            !DullPartFinder.free(of: VideoDullParts.placed(in: project, for: kind), in: [(start, end)], shortest: end - start - 0.001).isEmpty
        }
        XCTAssertTrue(isFree(0, 100))
        project.texts = [VideoTextSegment(startTime: 1, endTime: 2)]
        project.zooms = [VideoZoomSegment(startTime: 11, endTime: 15, fadeIn: 1, fadeOut: 1, isAutomatic: true), VideoZoomSegment(startTime: 21, endTime: 25, fadeIn: 1, fadeOut: 1)]
        project.cuts = [VideoCutSegment(startTime: 31, endTime: 32, isAutomatic: true)]
        project.speeds = [VideoSpeedSegment(startTime: 41, endTime: 42, speedFactor: 0.5), VideoSpeedSegment(startTime: 43, endTime: 44, speedFactor: 4, automatic: .idle),
                          VideoSpeedSegment(startTime: 45, endTime: 46, speedFactor: 4, automatic: .typing)]
        project.freezes = [VideoFreezeSegment(atTime: 51, holdDuration: 1)]
        project.captions = [VideoCaptionSegment(startTime: 61, endTime: 62, text: "hello")]
        project.markers = [VideoMarker(time: 71)]
        project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 81, endTime: 82, layout: .fullScreen), VideoCameraLayoutSegment(startTime: 83, endTime: 84, layout: .hidden)]
        project.censors = [VideoCensorSegment(startTime: 91, endTime: 92, style: .blur)]
        for (start, end) in [(0.5, 1.5), (11.5, 11.9), (22, 24), (31.2, 31.8), (41.2, 41.8), (50.8, 51.2), (61.2, 61.8), (70.5, 71.5), (73, 73.9), (81.2, 81.8)] {
            XCTAssertFalse(isFree(start, end), "\(start)")
            XCTAssertFalse(isFree(start, end, .typing), "\(start)")
        }
        for (start, end) in [(2.1, 10.9), (74.1, 80.9), (83, 84), (91, 92)] {
            XCTAssertTrue(isFree(start, end), "\(start)")
            XCTAssertTrue(isFree(start, end, .typing), "\(start)")
        }
        // A new search replaces what its own kind found, and works around the other's.
        XCTAssertTrue(isFree(43, 44))
        XCTAssertFalse(isFree(45, 46))
        XCTAssertFalse(isFree(43, 44, .typing))
        XCTAssertTrue(isFree(45, 46, .typing))
        // The camera moves at its own pace, what it then shows needn't.
        XCTAssertFalse(isFree(12.1, 13.9))
        XCTAssertTrue(isFree(12.1, 13.9, .typing))
        XCTAssertFalse(isFree(14.1, 14.9, .typing))
    }

    func testShortSoundsKeepWhatIsSeenWithThem() throws {
        let project = VideoProject(sourceDuration: 100, look: VideoLook())
        project.audioClips = [VideoAudioClip(kind: .music, fileName: "ding.caf", displayName: "Ding", startTime: 10, duration: 2, mediaDuration: 2),
                              VideoAudioClip(kind: .music, fileName: "song.caf", displayName: "Song", startTime: 20, duration: 60, mediaDuration: 60),
                              VideoAudioClip(kind: .voiceover, fileName: "voice.caf", displayName: "Voice", startTime: 85, duration: 12, mediaDuration: 12)]
        let free = DullPartFinder.free(of: VideoDullParts.placed(in: project, for: .idle), in: [(0, 100)], shortest: 3)
        XCTAssertEqual(free.map { [$0.0, $0.1] }, [[0, 10], [12, 85], [97, 100]])
    }

    // MARK: Applying

    func testASearchReplacesOnlyWhatItsKindFound() async throws {
        let document = try await demo()
        let parts = VideoDullParts(document: document)
        document.edit([.timing, .segments]) { project in
            project.speeds = [VideoSpeedSegment(startTime: 0, endTime: 1, speedFactor: 0.5)]
        }
        let own = document.project.speeds[0].id
        XCTAssertEqual(parts.apply([(14, 17)], as: .typing).count, 1)
        var result = parts.apply([(2, 6), (8, 12), (19, 24)], as: .idle)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.saved, 13 * 0.75, accuracy: 0.001)
        XCTAssertEqual(document.project.speeds.map(\.startTime), [0, 2, 8, 14, 19])
        XCTAssertEqual(document.project.speeds.map(\.automatic), [nil, .idle, .idle, .typing, .idle])
        XCTAssertEqual(document.project.speeds.map(\.speedFactor), [0.5, 4, 4, 4, 4])

        // One was changed by hand and is the user's now, and a marker came while the search was running.
        document.select(.speed(document.project.speeds[1].id))
        document.edit([.timing, .segments]) { project in
            project.speeds[1].chooseFactor(2)
            project.markers = [VideoMarker(time: 22)]
        }
        result = parts.apply([(2, 6), (8, 12), (17.5, 24)], as: .idle)
        XCTAssertEqual(document.project.speeds.map(\.startTime), [0, 2, 8, 14, 17.5])
        XCTAssertEqual(document.project.speeds.last?.endTime ?? 0, 22 - MarkerZoomPlanner.lead, accuracy: 0.001)
        XCTAssertEqual(result.count, 2)
        XCTAssertNotNil(document.selection)
        document.undo()
        XCTAssertEqual(document.project.speeds.count, 5)
        XCTAssertEqual(document.project.speeds.last?.startTime, 19, "one step back")
        document.redo()

        document.select(.speed(document.project.speeds[3].id))
        parts.removeAll()
        XCTAssertEqual(document.project.speeds.map(\.startTime), [0, 2])
        XCTAssertEqual(document.project.speeds[0].id, own)
        XCTAssertNil(document.selection)
        document.undo()
        XCTAssertEqual(document.project.speeds.count, 5, "and all are back at once")
    }

    func testAnotherSpeedIsForAllThatWereFound() async throws {
        let document = try await demo(microphone: nil)
        let parts = VideoDullParts(document: document)
        XCTAssertEqual(VideoDullParts.factor, 4)
        parts.choose(factor: 6)
        XCTAssertFalse(document.canUndo, "nothing plays faster yet")
        parts.apply([(2, 6), (8, 12)], as: .idle)
        document.edit([.timing, .segments]) { $0.speeds.append(VideoSpeedSegment(startTime: 20, endTime: 22, speedFactor: 0.5)) }
        parts.choose(factor: 3)
        XCTAssertEqual(document.project.speeds.map(\.speedFactor), [3, 3, 0.5])
        document.undo()
        XCTAssertEqual(document.project.speeds.map(\.speedFactor), [6, 6, 0.5])
        XCTAssertEqual(VideoDullParts.factor, 3, "for the next search")
        UserDefaults.standard.set(17, forKey: "videoSpeedUpFactor")
        XCTAssertEqual(VideoDullParts.factor, 4, "a number nobody can choose")
        XCTAssertTrue(VideoDullParts.factors.contains(VideoDullParts.defaultFactor))
    }

    // MARK: The finished file

    /// Someone speaks, waits six seconds for a result, and speaks again. What
    /// is said and shown afterwards must come together, and at its own pace.
    func testSoundAndPictureStayTogetherInTheFile() async throws {
        let movie = try await StudioAudioFixture.recordedTake(in: directory, seconds: 12, microphone: Self.tone(440, 0...1, 8.5...9.5),
                                                              system: Self.tone(880, 10...10.5), shows: { (60..<240).contains($0) ? 60 : $0 })
        let document = try await StudioAudioFixture.document(for: movie, in: directory)
        document.edit([.render]) { $0.look = VideoLook() }
        let parts = VideoDullParts(document: document)
        let found = try await parts.find(.idle)
        check(found, [(2.6, 7.7)])
        let saved = parts.apply(found, as: .idle).saved
        XCTAssertEqual(saved, (found[0].1 - found[0].0) * 0.75, accuracy: 0.001)

        for quality in [VideoQuality.high, .medium] {
            let file = try await StudioAudioFixture.export(document, quality: quality, in: directory)
            XCTAssertEqual(file.duration.seconds, 12 - saved, accuracy: 0.05)
            let samples = try StudioAudioFixture.samples(of: file)
            for (frequency, start, end, from) in [(440.0, 8.5, 9.5, 2.0), (880, 10, 10.5, 2)] {
                let begins = try XCTUnwrap(StudioAudioFixture.start(of: frequency, amplitude: 0.3, in: samples, from: from), "\(frequency) Hz")
                XCTAssertEqual(begins, start - saved, accuracy: 0.02)
                // Neither shorter nor higher.
                XCTAssertGreaterThan(StudioAudioFixture.level(of: frequency, in: samples, at: end - saved - 0.05), 0.15)
                XCTAssertLessThan(StudioAudioFixture.level(of: frequency, in: samples, at: end - saved + 0.08), 0.02)
            }
            let shown = try StudioAudioFixture.frameNumbers(of: file)
            for number in [255, 300, 340] {
                let time = try XCTUnwrap(shown.first { $0.number >= number }?.time)
                XCTAssertEqual(time, Double(number) / 30 - saved, accuracy: 0.04, "frame \(number)")
            }
        }
    }
}
