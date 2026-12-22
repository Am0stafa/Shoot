import AVFoundation
import XCTest

/// The preview's sound follows an edit without starting its player over.
@MainActor
final class VideoAudioPlaybackTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Fixture = StudioAudioFixture

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    /// What the current item gives its n-th audio track at a moment.
    private func volume(_ playback: VideoEditorPlayback, track index: Int, at time: Double) throws -> Float {
        let item = try XCTUnwrap(playback.player.currentItem)
        let track = item.asset.tracks(withMediaType: .audio)[index]
        guard let parameters = item.audioMix?.inputParameters.first(where: { $0.trackID == track.trackID }) else { return 1 }
        var start: Float = 0, end: Float = 0, range = CMTimeRange.zero
        guard parameters.getVolumeRamp(for: CMTime(seconds: time, preferredTimescale: 48_000), startVolume: &start, endVolume: &end,
                                       timeRange: &range) else { return 1 }
        guard range.duration.isNumeric, range.duration.seconds > 0 else { return end }
        return start + (end - start) * Float((time - range.start.seconds) / range.duration.seconds)
    }

    func testVolumesFadesAndMutingKeepThePlayerItem() async throws {
        let url = try await Fixture.take(in: directory, seconds: 3, microphone: Fixture.tone(440), system: Fixture.tone(880))
        let document = try await Fixture.document(for: url, in: directory)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        // First the recording as it is, then an edited timeline.
        for isEdited in [false, true] {
            if isEdited {
                document.edit(.all) { project in
                    project.audio = VideoAudioSettings()
                    project.fadeIn = 0
                    project.muted = false
                    project.cuts = [VideoCutSegment(startTime: 1, endTime: 1.5)]
                }
                await drainMainQueue()
            }
            let generation = playback.itemGeneration
            document.edit([.render]) { $0.audio.microphoneVolume = 1.75 }
            await drainMainQueue()
            XCTAssertEqual(try volume(playback, track: 0, at: 0.5), 1.75, "edited: \(isEdited)")
            XCTAssertEqual(try volume(playback, track: 1, at: 0.5), 1)
            document.edit([.render]) { $0.fadeIn = 1 }
            await drainMainQueue()
            XCTAssertEqual(try volume(playback, track: 1, at: 0.5), 0.5, accuracy: 0.001)
            document.edit([.render]) { $0.trimStart = 0.25 }
            await drainMainQueue()
            XCTAssertEqual(try volume(playback, track: 1, at: 0.5), 0.25, accuracy: 0.001, "the fade starts where the edit does")
            document.edit([.render]) { $0.trimStart = 0; $0.muted = true }
            await drainMainQueue()
            XCTAssertEqual(try volume(playback, track: 0, at: 2), 0)
            XCTAssertEqual(try volume(playback, track: 1, at: 2), 0)
            XCTAssertFalse(playback.player.isMuted, "added sounds must still be heard")
            XCTAssertEqual(playback.itemGeneration, generation, "edited: \(isEdited)")
        }
    }

    func testDraggingASoundWaitsForTheEndOfTheGesture() async throws {
        let url = try await Fixture.take(in: directory, seconds: 3, microphone: Fixture.tone(440))
        let document = try await Fixture.document(for: url, in: directory)
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 1, to: document)
        let clip = VideoAudioClip(kind: .music, fileName: name, displayName: name, startTime: 0.5, duration: 1, mediaDuration: 1)
        document.edit(.all) { $0.audioClips = [clip] }
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        playback.gestureSwapInterval = 0
        func soundStart() throws -> Double? {
            let tracks = try XCTUnwrap(playback.player.currentItem?.asset as? AVComposition).tracks(withMediaType: .audio)
            return tracks.last?.segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds
        }
        XCTAssertEqual(try soundStart(), 0.5)
        let generation = playback.itemGeneration
        document.beginGesture()
        for step in 1...8 {
            document.edit(VideoTimelineView.dragChange(for: .audio(clip.id))) { $0.audioClips[0].startTime = 0.5 + Double(step) * 0.1 }
            await drainMainQueue()
        }
        XCTAssertEqual(playback.itemGeneration, generation, "no new item for every step")
        document.endGesture()
        await drainMainQueue()
        XCTAssertEqual(playback.itemGeneration, generation + 1)
        XCTAssertEqual(try XCTUnwrap(try soundStart()), 1.3, accuracy: 0.000_1)

        // The trim end only stops playback; the trim start moves a sound only
        // once it takes the sound's own start away.
        document.edit([.render]) { $0.trimEnd = 2 }
        document.edit([.render]) { $0.trimStart = 1 }
        await drainMainQueue()
        XCTAssertEqual(playback.itemGeneration, generation + 1)
        document.edit([.render]) { $0.trimStart = 1.6 }
        await drainMainQueue()
        XCTAssertEqual(playback.itemGeneration, generation + 2)
        XCTAssertEqual(try XCTUnwrap(try soundStart()), 1.6, accuracy: 0.000_1, "from its beginning, with the edit")
    }
}
