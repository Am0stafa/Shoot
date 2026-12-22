import AVFoundation
import XCTest

/// The preview's playhead around inserts. The recording's clock stands still
/// while one plays, so every check asks the player itself what it shows.
@MainActor
final class VideoInsertPlaybackTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func nextRunLoop() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    private func wait(_ what: String, line: UInt = #line, until isDone: () -> Bool) async throws {
        for _ in 0..<1500 {
            if isDone() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out: \(what)", line: line)
    }

    /// Waits for the player to stand at `time` of its own item and reads the
    /// picture it has there.
    private func shot(_ playback: VideoEditorPlayback, at time: Double, line: UInt = #line) async throws -> InsertFixture.Shot {
        try await wait("the player stands at \(playback.player.currentTime().seconds), not \(time)", line: line) {
            abs(playback.player.currentTime().seconds - time) < 0.001
        }
        let item = try XCTUnwrap(playback.player.currentItem)
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = item.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try InsertFixture.Shot(try generator.copyCGImage(at: playback.player.currentTime(), actualTime: nil), at: time)
    }

    func testAnyMomentOfAnInsertCanBeShown() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 30), in: document, at: 1)
        document.edit([.timing, .segments, .render]) { $0.inserts = [clip] }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }

        playback.seek(toComposition: 1.5)
        XCTAssertEqual(playback.currentSourceTime, 1, accuracy: 0.001, "the recording waits")
        XCTAssertEqual(playback.currentInsert?.id, clip.id)
        XCTAssertEqual(try XCTUnwrap(playback.currentInsert).offset, 0.5, accuracy: 0.001)
        XCTAssertEqual(playback.currentOutputTime, 1.5, accuracy: 0.001)
        var shown = try await shot(playback, at: 1.5)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["blue", "15"])

        playback.seek(toSource: 1)
        XCTAssertEqual(playback.currentOutputTime, 1, accuracy: 0.001)
        shown = try await shot(playback, at: 1)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["blue", "0"], "its moment starts with the insert")

        playback.seek(toRecordingAt: 1)
        XCTAssertNil(playback.currentInsert)
        XCTAssertEqual(playback.currentOutputTime, 2, accuracy: 0.001)
        shown = try await shot(playback, at: 2)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["recording", "30"])
        // An overlay at the insert's moment starts behind it, and its
        // keyframes are read on that clock.
        XCTAssertEqual(playback.compositionTime(forSource: 1), 2, accuracy: 0.001)
        // "Next edit" stops where it starts and where it ends.
        XCTAssertEqual(playback.editTimes([2, 0]).map { ($0 * 1000).rounded() / 1000 }, [0, 1, 2, 3])
    }

    /// Music added where an intro starts plays with it; added when the intro is
    /// over, it leaves the intro silent.
    func testASoundStartsWhereThePlayheadIs() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        document.edit([.timing, .segments, .render]) { project in
            project.inserts = [InsertFixture.card(.blue, at: 0, for: 1), InsertFixture.card(.blue, at: 2, for: 0.5)]
            project.freezes = [VideoFreezeSegment(atTime: 1, holdDuration: 0.5)]
        }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        for (playhead, start) in [(0, 0), (0.5, 0), (1, 1), (1.5, 1.5), (2, 2), (2.3, 2), (2.5, 2.5), (3, 3), (3.5, 3.5), (3.8, 3.5)] {
            playback.seek(toComposition: playhead)
            let place = try XCTUnwrap(document.sounds.clock.place(from: playback.soundStartTime), "at \(playhead)")
            XCTAssertEqual(place.preview, start, accuracy: 0.0015, "at \(playhead)")
            playback.seek(toSource: place.source)
            XCTAssertEqual(playback.currentCompositionTime, place.preview, accuracy: 0.001, "a voice-over from \(playhead) plays the video from there")
        }
        playback.seekToEnd()
        XCTAssertNil(document.sounds.clock.place(from: playback.soundStartTime), "nothing left behind the outro")
    }

    func testStepsGoThroughAnInsertFrameByFrame() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 8), in: document, at: 1)
        document.edit([.timing, .segments, .render]) { $0.inserts = [clip] }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        playback.seek(toSource: 27.0 / 30)
        var insertFrames = 0
        for frame in 28...45 {
            playback.step(frames: 1)
            XCTAssertEqual(playback.currentOutputTime, Double(frame) / 30, accuracy: 0.0015, "one frame forward")
            if playback.currentInsert != nil { insertFrames += 1 }
        }
        XCTAssertEqual(insertFrames, 8)
        for frame in (20...44).reversed() {
            playback.step(frames: -1)
            XCTAssertEqual(playback.currentOutputTime, Double(frame) / 30, accuracy: 0.0015, "one frame back")
        }
        // A jump lands inside, or behind it.
        playback.seek(toSource: 0.5)
        playback.move(by: 0.6)
        XCTAssertEqual(try XCTUnwrap(playback.currentInsert).offset, 0.1, accuracy: 0.001)
        playback.move(by: 1)
        XCTAssertNil(playback.currentInsert)
        XCTAssertEqual(playback.currentOutputTime, 2.1, accuracy: 0.001)
        playback.move(by: 10)
        XCTAssertEqual(playback.currentOutputTime, 2 + 8.0 / 30, accuracy: 0.001, "no further than the end")
        XCTAssertEqual(playback.currentSourceTime, 2, accuracy: 0.001)
    }

    /// The preview also holds the footage behind the trim, which must never
    /// flash up after an outro.
    func testPlaybackEndsOnTheOutrosLastPicture() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let intro = try await InsertFixture.clip(.init(mark: .red, frames: 15), in: document, at: 0.5)
        let outro = try await InsertFixture.clip(.init(mark: .yellow, frames: 15), in: document, at: 1.5)
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.5
            project.trimEnd = 1.5
            project.inserts = [intro, outro]
        }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        XCTAssertEqual(playback.editRange.lowerBound, 0.5, accuracy: 0.001)
        XCTAssertEqual(playback.editRange.upperBound, 2.5, accuracy: 0.001)

        playback.seekToEnd()
        let end = 2.5 - 0.5 / 30
        var shown = try await shot(playback, at: end)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["yellow", "14"])
        XCTAssertEqual(playback.currentOutputTime, 2, accuracy: 0.001)
        XCTAssertEqual(playback.currentInsert?.id, outro.id, "still its picture")

        playback.seek(toComposition: 2.2)
        _ = try await shot(playback, at: 2.2)
        playback.play()
        XCTAssertTrue(playback.isPlaying)
        try await wait("playback ends by itself") { !playback.isPlaying }
        shown = try await shot(playback, at: end)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["yellow", "14"])
        XCTAssertEqual(playback.currentOutputTime, 2, accuracy: 0.001)
        XCTAssertEqual(playback.currentSourceTime, 1.5, accuracy: 0.001)

        // Playing again starts over, with the intro.
        playback.play()
        XCTAssertEqual(playback.currentOutputTime, 0, accuracy: 0.001)
        XCTAssertEqual(playback.currentInsert?.id, intro.id)
        playback.pause()

        // While an edge is trimmed the recording shows, not what sits on it.
        playback.seek(toRecordingAt: 0.5)
        shown = try await shot(playback, at: 1)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["recording", "15"])
        playback.seek(toRecordingAt: 1.5)
        shown = try await shot(playback, at: 2.5)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["recording", "45"])
        XCTAssertNil(playback.currentInsert)
    }

    func testThePlayheadStaysPutInAnInsertWhenTheEditChanges() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 30), in: document, at: 1)
        document.edit([.timing, .segments, .render]) { $0.inserts = [clip] }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        playback.seek(toComposition: 1.3)
        document.edit([.timing, .segments, .render]) { $0.freezes = [VideoFreezeSegment(atTime: 0.5, holdDuration: 0.5)] }
        await nextRunLoop()
        XCTAssertEqual(try XCTUnwrap(playback.currentInsert).offset, 0.3, accuracy: 0.001)
        var shown = try await shot(playback, at: 1.8)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["blue", "9"])
        // Shorter than where the playhead was: its last picture.
        document.edit([.timing, .segments, .render]) { $0.inserts[0].duration = 0.2 }
        await nextRunLoop()
        shown = try await shot(playback, at: 1.5 + 0.2 - 0.5 / 30)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["blue", "5"])
        // Behind an insert the playhead stays behind it.
        playback.seek(toRecordingAt: 1)
        document.edit([.timing, .segments, .render]) { $0.freezes = [] }
        await nextRunLoop()
        XCTAssertNil(playback.currentInsert)
        shown = try await shot(playback, at: 1.2)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["recording", "30"])
        playback.seek(toComposition: 1.1)
        document.edit([.timing, .segments, .render]) { $0.inserts = [] }
        await nextRunLoop()
        XCTAssertNil(playback.currentInsert)
        shown = try await shot(playback, at: 1)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["recording", "30"])
    }

    func testANewInsertIsShownOnceThePreviewHasIt() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 30), in: document, at: 1)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        playback.seek(toSource: 1)
        document.edit([.timing, .segments, .render]) { $0.inserts = [clip] }
        playback.reveal(insert: clip.id, offset: 0.4)
        XCTAssertNil(playback.currentInsert)
        await nextRunLoop()
        XCTAssertEqual(try XCTUnwrap(playback.currentInsert).offset, 0.4, accuracy: 0.001)
        let shown = try await shot(playback, at: 1.4)
        XCTAssertEqual([shown.mark()?.rawValue, "\(shown.number())"], ["blue", "12"])
    }

    /// Trimming stays as smooth as it was: only what an insert's place really
    /// changes swaps in a new player item.
    func testTrimmingSwapsTheItemOnlyWhenAnInsertMovesOrGoes() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        let card = InsertFixture.card(.gray, at: 1, for: 0.5)
        document.edit([.timing, .segments, .render]) { $0.inserts = [card] }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown(); document.saveNow(synchronously: true) }
        XCTAssertEqual(playback.itemGeneration, 1)
        for start in [0.1, 0.2, 0.3] {
            document.edit([.timing, .render]) { $0.trimStart = start }
            await nextRunLoop()
        }
        for change in [{ $0.inserts[0].transition = 0.5 }, { $0.inserts[0].card.title = "Hello" }, { $0.inserts[0].fit = .fill }] as [(VideoProject) -> Void] {
            document.edit([.render], change)
            await nextRunLoop()
        }
        XCTAssertEqual(playback.itemGeneration, 1)
        document.edit([.timing, .render]) { $0.trimEnd = 0.9 }
        await nextRunLoop()
        XCTAssertEqual(playback.itemGeneration, 2, "no longer played")
        XCTAssertEqual(playback.editRange.upperBound, 0.9, accuracy: 0.001)
        document.edit([.timing, .render]) { $0.trimEnd = 1 }
        await nextRunLoop()
        XCTAssertEqual(playback.itemGeneration, 3, "an outro now")
        XCTAssertEqual(playback.editRange.upperBound, 1.5, accuracy: 0.001)
    }
}
