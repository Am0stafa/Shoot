import AVFoundation
import XCTest

/// A take with microphone and system audio has a track for each, and most
/// players play only the first. Unless the user says otherwise, or the take
/// opens in the editor, it is merged into one before it is delivered.
@MainActor
final class RecordingAudioMergeTests: XCTestCase {

    // MARK: - The choice

    func testMergingIsTheDefaultAndWhatAnUnknownValueMeans() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "audio-merge")
        defer { ScratchDefaults.discard(name) }
        XCTAssertEqual(RecordingAudioMergeMode.stored(in: defaults), .merge)
        for mode in RecordingAudioMergeMode.allCases {
            defaults.set(mode.rawValue, forKey: RecordingAudioMergeMode.defaultsKey)
            XCTAssertEqual(RecordingAudioMergeMode.stored(in: defaults), mode)
        }
        for value: Any in ["stems", "", 2, true] {
            defaults.set(value, forKey: RecordingAudioMergeMode.defaultsKey)
            XCTAssertEqual(RecordingAudioMergeMode.stored(in: defaults), .merge, "\(value)")
        }
    }

    private func step(_ mode: RecordingAudioMergeMode, microphone: Bool = true, systemAudio: Bool = true,
                      isGIF: Bool = false, opensInEditor: Bool = false) -> RecordingAudioMergeMode.Step {
        mode.step(microphone: microphone, systemAudio: systemAudio, isGIF: isGIF, opensInEditor: opensInEditor)
    }

    func testOnlyATakeWithBothSourcesAndSoundIsMergedOrAskedAbout() {
        XCTAssertEqual(step(.merge), .merge)
        XCTAssertEqual(step(.ask), .ask)
        XCTAssertEqual(step(.separate), .deliver)
        for mode in RecordingAudioMergeMode.allCases {
            XCTAssertEqual(step(mode, systemAudio: false), .deliver)
            XCTAssertEqual(step(mode, microphone: false), .deliver)
            XCTAssertEqual(step(mode, isGIF: true), .deliver, "a GIF has no sound")
        }
    }

    /// The editor changes the microphone and the system audio on their own,
    /// and mixes them into one track in every export.
    func testATakeThatOpensInTheEditorKeepsBothTracksInEveryMode() {
        for mode in RecordingAudioMergeMode.allCases {
            XCTAssertEqual(step(mode, opensInEditor: true), .deliver, mode.rawValue)
        }
    }

    /// The last volumes used are kept. AudioTrackMixer refuses any outside
    /// 0...1, which would fail every later merge.
    func testStoredVolumesAreAlwaysOnesTheMixerAccepts() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "audio-merge")
        defer { ScratchDefaults.discard(name) }
        XCTAssertEqual(RecordingAudioVolumes.stored(in: defaults).byTrack, [1, 1])

        RecordingAudioVolumes(microphone: 0.75, systemAudio: 0.25).store(in: defaults)
        XCTAssertEqual(RecordingAudioVolumes.stored(in: defaults).byTrack, [0.75, 0.25], "the microphone is the first track")

        defaults.set(7.0, forKey: RecordingAudioVolumes.microphoneKey)
        defaults.set(-1.0, forKey: RecordingAudioVolumes.systemAudioKey)
        XCTAssertEqual(RecordingAudioVolumes.stored(in: defaults).byTrack, [1, 0])
        defaults.set(Double.nan, forKey: RecordingAudioVolumes.microphoneKey)
        defaults.set("loud", forKey: RecordingAudioVolumes.systemAudioKey)
        XCTAssertEqual(RecordingAudioVolumes.stored(in: defaults).byTrack, [1, 1])
    }

    // MARK: - The merge

    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func take() async throws -> URL {
        let movie = try await RecordingMediaFixture.mixedMovie(in: directory, frameCount: 15)
        let take = directory.appendingPathComponent("Demo.mp4")
        try FileManager.default.moveItem(at: movie, to: take)
        return take
    }

    private func merge(_ source: URL, cancelling: Bool = false) async -> Result<URL, Error> {
        await withCheckedContinuation { continuation in
            let job = RecordingAudioMerge.start(source: source, volumes: RecordingAudioVolumes()) {
                continuation.resume(returning: $0)
            }
            if cancelling { job.cancel() }
        }
    }

    private func audioTrackCount(_ url: URL) async throws -> Int {
        try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count
    }

    func testTheMergedTakeHasOneAudioTrackAndTheOriginalKeepsBoth() async throws {
        let take = try await take()
        let original = try Data(contentsOf: take)
        let before = try await audioTrackCount(take)
        XCTAssertEqual(before, 2)

        let merged = try await merge(take).get()
        XCTAssertEqual(merged.lastPathComponent, "Demo (mixed).mp4")
        XCTAssertEqual(merged.deletingLastPathComponent().path, directory.path, "the editor finds the take's data beside it")
        let after = try await audioTrackCount(merged)
        XCTAssertEqual(after, 1)
        XCTAssertEqual(try Data(contentsOf: take), original)

        let again = try await merge(take).get()
        XCTAssertEqual(again.lastPathComponent, "Demo (mixed 2).mp4", "an earlier mix is never replaced")
    }

    /// One source can record nothing: no permission, or a machine that stayed
    /// silent. The take is delivered as it is, not reported as a failure.
    func testATakeWithOneAudioTrackIsDeliveredAsItIs() async throws {
        let single = try await merge(take()).get()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let result = try await merge(single).get()
        XCTAssertEqual(result, single)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), files)
    }

    func testCancellingLeavesOnlyTheOriginal() async throws {
        let take = try await take()
        do {
            _ = try await merge(take, cancelling: true).get()
            XCTFail("A cancelled merge has no result")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Demo.mp4"])
    }
}
