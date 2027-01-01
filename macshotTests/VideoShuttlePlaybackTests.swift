import AVFoundation
import XCTest

/// J, K, L and looping in a real player, over everything an edit can hold:
/// a cut, a speed change, a freeze, and inserts at its start, in the middle
/// and at its end.
@MainActor
final class VideoShuttlePlaybackTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var playback: VideoEditorPlayback!
    /// Where the playhead was while it played, on the preview's clock.
    private var visited: [Double] = []
    private var states: [Bool] = []
    private var loopCount = 0

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        visited = []
        states = []
        loopCount = 0
    }

    override func tearDownWithError() throws {
        playback?.tearDown()
        document?.saveNow(synchronously: true)
        playback = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func open(_ change: (VideoProject) -> Void = { _ in }) async throws {
        document = try await InsertFixture.document(in: directory, frames: 120)
        document.edit([.timing, .segments, .render], change)
        playback = VideoEditorPlayback(document: document)
        playback.onTime = { [weak self] _ in
            guard let self, self.playback.isPlaying else { return }
            self.visited.append(self.playback.currentCompositionTime)
        }
        playback.onPlayStateChange = { [weak self] in self?.states.append($0) }
        playback.onLoop = { [weak self] in self?.loopCount += 1 }
        try await wait("the player is ready") { self.playback.player.currentItem?.status == .readyToPlay }
    }

    /// Half a second of footage before the trim, then on the preview's clock:
    /// 0.5 intro, 1.0 recording, 1.5 the seam of a cut, 1.9 a freeze, 2.2
    /// recording, 2.4 twice as fast, 2.65 a card, 3.15 the rest of the fast
    /// part, 3.4 recording, 3.9 outro, 4.4 the end.
    private func openEverything() async throws -> [VideoInsertSegment] {
        let inserts = [InsertFixture.card(.red, at: 0.5, for: 0.5), InsertFixture.card(.blue, at: 2.5, for: 0.5),
                       InsertFixture.card(.yellow, at: 3.5, for: 0.5)]
        try await open { project in
            project.trimStart = 0.5
            project.trimEnd = 3.5
            project.cuts = [VideoCutSegment(startTime: 1, endTime: 1.4)]
            project.freezes = [VideoFreezeSegment(atTime: 1.8, holdDuration: 0.3)]
            project.speeds = [VideoSpeedSegment(startTime: 2, endTime: 3, speedFactor: 2)]
            project.inserts = inserts
        }
        XCTAssertEqual(playback.editRange.lowerBound, 0.5, accuracy: 0.001)
        XCTAssertEqual(playback.editRange.upperBound, 4.4, accuracy: 0.001)
        return inserts
    }

    private func wait(_ what: String, line: UInt = #line, until isDone: () -> Bool) async throws {
        for _ in 0..<1500 {
            if isDone() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out: \(what), at \(playback.currentCompositionTime)", line: line)
        throw CancellationError()
    }

    private func settle(at time: Double, line: UInt = #line) async throws {
        try await wait("the player stands at \(playback.player.currentTime().seconds), not \(time)", line: line) {
            abs(playback.player.currentTime().seconds - time) < 0.002
        }
    }

    // MARK: J, K and L

    func testAFastRunGoesThroughEverythingToTheEnd() async throws {
        _ = try await openEverything()
        playback.shuttle(at: 4)
        XCTAssertEqual(playback.rate, 4)
        try await wait("it ends by itself") { !playback.isPlaying }
        XCTAssertEqual(visited, visited.sorted(), "always forward")
        XCTAssertGreaterThan(visited.count, 5)
        XCTAssertEqual(playback.currentOutputTime, 3.9, accuracy: 0.001)
        XCTAssertEqual(playback.currentSourceTime, 3.5, accuracy: 0.001)
        XCTAssertEqual(playback.rate, 1, "the next run is a normal one")
        try await settle(at: 4.4 - 0.5 / 30)
    }

    func testARunBackwardsGoesThroughEverythingToTheStart() async throws {
        let inserts = try await openEverything()
        XCTAssertTrue(playback.shuttleAbilities.reverse)
        for rate in [-1, -4] as [Float] {
            visited = []
            playback.seekToEnd()
            try await settle(at: 4.4 - 0.5 / 30)
            playback.shuttle(at: rate)
            XCTAssertTrue(playback.isPlaying)
            XCTAssertEqual(playback.rate, rate)
            try await wait("it ends by itself") { !playback.isPlaying }
            XCTAssertEqual(visited, visited.sorted(by: >), "always backwards")
            XCTAssertGreaterThan(visited.count, 5)
            XCTAssertEqual(playback.currentCompositionTime, 0.5, accuracy: 0.001, "not into what is trimmed away")
            XCTAssertEqual(playback.currentOutputTime, 0, accuracy: 0.001)
            XCTAssertEqual(playback.currentInsert?.id, inserts[0].id, "on the intro's first picture")
            XCTAssertEqual(playback.rate, 1)
            try await settle(at: 0.5)
        }
        // There is nothing before it.
        playback.shuttle(at: -1)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.currentCompositionTime, 0.5, accuracy: 0.001)
    }

    func testAnUneditedRecordingPlaysBackwardsToItsVeryStart() async throws {
        try await open()
        playback.seek(toSource: 1)
        try await settle(at: 1)
        playback.shuttle(at: -2)
        try await wait("it ends by itself") { !playback.isPlaying }
        try await settle(at: 0)
        try await wait("the run is over") { playback.rate == 1 }
        XCTAssertEqual(playback.currentSourceTime, 0, accuracy: 0.001)
        playback.play()
        try await wait("forward again") { playback.currentSourceTime > 0.1 }
        playback.pause()
    }

    /// Nothing seeks in between, so the player has to turn around by itself:
    /// at once, and after a stop with a loop switched on.
    func testTheVideoTurnsAroundWhereItIs() async throws {
        _ = try await openEverything()
        playback.seek(toComposition: 3.8)
        try await settle(at: 3.8)
        for stops in [false, true] {
            playback.shuttle(at: -2)
            let from = playback.currentCompositionTime
            try await wait("backwards") { playback.currentCompositionTime < from - 0.4 }
            if stops {
                playback.pause()
                XCTAssertEqual(playback.rate, 1)
                playback.loops = true
                playback.play()
            } else {
                playback.shuttle(at: 1)
            }
            let turned = playback.currentCompositionTime
            try await wait("forwards again") { playback.currentCompositionTime > turned + 0.2 }
            XCTAssertEqual(playback.player.rate, 1)
        }
        playback.pause()
    }

    func testARunKeepsItsPaceWhileTheEditChanges() async throws {
        try await open()
        playback.shuttle(at: 2)
        try await wait("it plays") { playback.currentCompositionTime > 0.2 }
        document.edit([.timing, .segments, .render]) { $0.cuts = [VideoCutSegment(startTime: 3, endTime: 3.5)] }
        try await wait("a new item plays") { playback.itemGeneration == 2 && playback.player.rate != 0 }
        XCTAssertEqual(playback.player.rate, 2)
        playback.previewRate = 1.5
        XCTAssertEqual(playback.player.rate, 1.5, "a speed chosen from the menu takes over")
        XCTAssertEqual(playback.rate, 1.5)
        playback.pause()
        playback.play()
        XCTAssertEqual(playback.player.rate, 1.5)
    }

    // MARK: Looping

    func testTheWholeEditGoesRoundAndRound() async throws {
        _ = try await openEverything()
        playback.loops = true
        playback.seek(toComposition: 4)
        try await settle(at: 4)
        states = []
        playback.play()
        try await wait("three rounds, the short way") {
            if loopCount == 1, playback.currentCompositionTime < 1, playback.currentCompositionTime > 0.6 { playback.seek(toComposition: 4.2) }
            if loopCount == 2, playback.currentCompositionTime < 1, playback.currentCompositionTime > 0.6 { playback.seek(toComposition: 4.2) }
            return loopCount == 3
        }
        XCTAssertTrue(playback.isPlaying)
        XCTAssertFalse(states.contains(false), "the play button never flickers")
        XCTAssertEqual(try XCTUnwrap(visited.min()), 0.5, accuracy: 0.001)
        XCTAssertLessThan(try XCTUnwrap(visited.max()), 4.5, "nothing behind the outro")
        playback.loops = false
        playback.seek(toComposition: 4.2)
        try await wait("without looping it ends") { !playback.isPlaying }
        XCTAssertEqual(loopCount, 3)
    }

    /// The player itself would stop where the recording is over.
    func testAnUneditedRecordingLoopsPastItsEnd() async throws {
        try await open()
        playback.loops = true
        playback.seek(toSource: 3.7)
        try await settle(at: 3.7)
        playback.play()
        try await wait("it starts over") { loopCount == 1 && playback.currentSourceTime > 0.1 && playback.currentSourceTime < 1 }
        XCTAssertTrue(playback.isPlaying)
        playback.shuttle(at: -4)
        try await wait("backwards it goes round as well") { loopCount == 2 && playback.currentSourceTime > 1 }
        XCTAssertTrue(playback.isPlaying)
        XCTAssertEqual(playback.rate, -4)
    }

    func testASelectedItemLoopsByItself() async throws {
        let inserts = try await openEverything()
        let zoom = VideoZoomSegment(startTime: 1.5, endTime: 1.7), text = VideoTextSegment(startTime: 1.7, endTime: 2.6)
        document.edit([.segments, .render]) { $0.zooms = [zoom]; $0.texts = [text] }
        playback.loops = true
        /// What plays while an item is selected, after its first round.
        func range(_ selection: VideoSelection, rounds: Int = 2) async throws -> [Double] {
            document.select(selection)
            loopCount = 0
            playback.play()
            try await wait("a round of \(selection)") { loopCount == 1 }
            visited = []
            try await wait("another round of \(selection)") { loopCount == rounds }
            playback.pause()
            return [visited.min() ?? -1, visited.max() ?? -1]
        }
        func check(_ played: [Double], _ start: Double, _ end: Double, line: UInt = #line) {
            XCTAssertEqual(played[0], start, accuracy: 0.002, line: line)
            // A tick comes a little late.
            XCTAssertGreaterThan(played[1], end - 0.1, line: line)
            XCTAssertLessThan(played[1], end + 0.15, line: line)
        }
        check(try await range(.insert(inserts[1].id)), 2.65, 3.15)
        check(try await range(.text(text.id)), 1.8, 3.2)
        check(try await range(.speed(document.project.speeds[0].id)), 2.4, 3.4)
        // How the video gets into a cut and a freeze, and on from there.
        check(try await range(.cut(document.project.cuts[0].id)), 0.5, 2.5)
        check(try await range(.freeze(document.project.freezes[0].id)), 0.9, 3.2)
        // Too short to see anything in: the edit instead.
        document.select(.zoom(zoom.id))
        loopCount = 0
        playback.seek(toComposition: 4.2)
        playback.play()
        try await wait("the whole edit") { loopCount == 1 }
        XCTAssertEqual(playback.currentCompositionTime, 0.5, accuracy: 0.001)
    }

    func testAVoiceoverIsNeverLooped() async throws {
        try await open()
        playback.loops = true
        playback.keepsItem = true
        playback.seek(toSource: 3.8)
        try await settle(at: 3.8)
        playback.play()
        try await wait("it ends") { !playback.isPlaying }
        XCTAssertEqual(loopCount, 0)
    }
}
