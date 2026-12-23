import AVFoundation
import Darwin
import XCTest

/// Levels read from files, and music that makes way in finished ones.
@MainActor
final class VideoAudioDuckingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Fixture = StudioAudioFixture

    /// A quiet room with someone saying something at these times.
    nonisolated private static func speaking(_ times: [ClosedRange<Double>]) -> Fixture.Sound {
        let voice = Fixture.tone(440, 0.4), room = Fixture.tone(300, 0.001)
        return { time in times.contains { $0.contains(time) } ? voice(time) : room(time) }
    }

    func testLevelsKeepTheirPlace() async throws {
        let url = directory.appendingPathComponent("levels.wav")
        try Fixture.write({ $0 >= 1.5 && $0 < 2 ? StudioAudioFixture.tone(500, 0.5)($0) : 0 }, seconds: 3, rate: 44_100, channels: 2, to: url)
        let asset = AVURLAsset(url: url)
        let levels = try SoundLevels.read(asset.tracks(withMediaType: .audio), of: asset)
        XCTAssertEqual(levels.duration, 3, accuracy: 0.03)
        XCTAssertEqual(levels.peak(from: 1.6, to: 1.9), 0.5, accuracy: 0.02)
        XCTAssertLessThan(levels.peak(from: 0, to: 1.46), 0.01)
        XCTAssertLessThan(levels.peak(from: 2.04, to: 3), 0.01)
        XCTAssertEqual(levels.voice[85], 0.5 / Float(2).squareRoot(), accuracy: 0.03)
        // Beyond both ends there is nothing, and it is safe to ask.
        XCTAssertEqual(levels.peak(from: 9, to: 12), 0)
        XCTAssertLessThan(levels.peak(from: -2, to: -1), 0.01)
    }

    /// Rumble is no voice.
    func testOnlyTheVoiceBandCounts() throws {
        var rumble = SoundLevels.Meter(sampleRate: 16_000), voice = rumble
        rumble.add((0..<16_000).map { 0.5 * Float(sin(2 * .pi * 40 * Double($0) / 16_000)) }, at: 0)
        voice.add((0..<16_000).map { 0.5 * Float(sin(2 * .pi * 700 * Double($0) / 16_000)) }, at: 0)
        XCTAssertLessThan(rumble.finish().voice[40], 0.03)
        XCTAssertEqual(voice.finish().voice[40], 0.354, accuracy: 0.02)
    }

    /// Music, a sound that stays as it is, and a voice-over that is speech
    /// itself, in an edit with a cut and a speed change before the words.
    func testMusicMakesWayInTheFile() async throws {
        let url = try await Fixture.take(in: directory, seconds: 8, microphone: Self.speaking([3...4]))
        let document = try await Fixture.document(for: url, in: directory)
        let music = try Fixture.write(Fixture.tone(2_000, 0.2), seconds: 8, to: document)
        let effect = try Fixture.write(Fixture.tone(3_000, 0.1), seconds: 8, to: document)
        let voice = try Fixture.write(Fixture.tone(700, 0.2), seconds: 0.5, to: document)
        func clip(_ kind: VideoAudioClip.Kind, _ name: String, at start: Double, _ duration: Double, ducks: Bool) -> VideoAudioClip {
            VideoAudioClip(kind: kind, fileName: name, displayName: name, startTime: start, duration: duration,
                           mediaDuration: duration, ducks: ducks)
        }
        document.edit(.all) { project in
            project.audio.duckAmount = 0.75
            project.cuts = [VideoCutSegment(startTime: 0.5, endTime: 1)]
            project.speeds = [VideoSpeedSegment(startTime: 1, endTime: 2, speedFactor: 2)]
            // Spoken at 3...4 in the recording: at 2...3 in the edit.
            project.audioClips = [clip(.music, music, at: 0, 8, ducks: true), clip(.music, effect, at: 0, 8, ducks: false),
                                  clip(.voiceover, voice, at: 6.5, 0.5, ducks: true)]
        }
        for quality in [VideoQuality.medium, .high] {
            // The file is asked for before anyone knows where the words are.
            let samples = try Fixture.samples(of: try await Fixture.export(document, quality: quality, in: directory))
            func level(_ time: Double) -> Double { Fixture.level(of: 2_000, in: samples, at: time) }
            XCTAssertEqual(level(1.5), 0.2, accuracy: 0.01, "before, \(quality)")
            XCTAssertEqual(level(1.9), 0.125, accuracy: 0.03, "on its way down, \(quality)")
            for time in [2.02, 2.5, 2.98] { XCTAssertEqual(level(time), 0.05, accuracy: 0.01, "at \(time), \(quality)") }
            XCTAssertEqual(level(3.3), 0.125, accuracy: 0.03, "on its way back, \(quality)")
            XCTAssertEqual(level(4), 0.2, accuracy: 0.01, "after, \(quality)")
            XCTAssertEqual(level(5.75), 0.05, accuracy: 0.01, "under the voice-over, \(quality)")
            XCTAssertEqual(Fixture.level(of: 3_000, in: samples, at: 2.5), 0.1, accuracy: 0.01, "asked to stay, \(quality)")
            XCTAssertEqual(Fixture.level(of: 700, in: samples, at: 5.75), 0.2, accuracy: 0.01, "never makes way for itself, \(quality)")
            // For the second round, everything is known.
            XCTAssertTrue(document.sounds.isReady(for: document.project))
        }

        // Nobody is heard: nothing to make way for but the voice-over.
        document.edit(.all) { $0.muted = true }
        let quiet = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(Fixture.level(of: 2_000, in: quiet, at: 2.5), 0.2, accuracy: 0.01)
    }

    /// Clips joined to the recording are takes too: music makes way for what is
    /// said in them, at the second it is said, and only while they are heard.
    func testMusicMakesWayForAJoinedClip() async throws {
        let url = try await Fixture.take(in: directory, seconds: 4, microphone: nil)
        let document = try await Fixture.document(for: url, in: directory)
        let music = try Fixture.write(Fixture.tone(2_000, 0.2), seconds: 8, to: document)
        let joined = try await Fixture.joined(Self.speaking([1.5...2.5]), seconds: 4, to: document)
        document.edit(.all) { project in
            project.audio.duckAmount = 0.75
            // From its second on, between the recording's first and second half:
            // spoken at 2.5...3.5 in the edit.
            let clip = joined(2, 3)
            clip.mediaStart = 1
            project.inserts = [clip]
            project.audioClips = [VideoAudioClip(kind: .music, fileName: music, displayName: music, startTime: 0, duration: 8,
                                                 mediaDuration: 8, ducks: true)]
        }
        XCTAssertFalse(document.sounds.isReady(for: document.project), "nobody has listened yet")
        let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        func level(_ time: Double) -> Double { Fixture.level(of: 2_000, in: samples, at: time) }
        for time in [1, 2.1, 4.1, 6] { XCTAssertEqual(level(time), 0.2, accuracy: 0.012, "at \(time)") }
        for time in [2.52, 3, 3.48] { XCTAssertEqual(level(time), 0.05, accuracy: 0.012, "at \(time)") }
        XCTAssertEqual(Fixture.level(of: 440, in: samples, at: 3), 0.4, accuracy: 0.05, "the clip itself")

        // Nobody hears it: nothing to make way for, and nothing to wait for.
        document.edit(.all) { $0.inserts[0].volume = 0 }
        XCTAssertTrue(document.sounds.isReady(for: document.project))
        let quiet = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(Fixture.level(of: 2_000, in: quiet, at: 3), 0.2, accuracy: 0.012)

        // A file that went missing never holds up an export.
        document.edit(.all) { $0.inserts[0].volume = 1; $0.inserts[0].fileName = "gone.mp4" }
        XCTAssertTrue(document.sounds.isReady(for: document.project))
    }

    /// An export waits with the edit as it was, whatever happens meanwhile.
    func testAnExportThatWaitsKeepsItsOwnEdit() async throws {
        let url = try await Fixture.take(in: directory, seconds: 4, microphone: Self.speaking([1...2]))
        let document = try await Fixture.document(for: url, in: directory)
        let music = try Fixture.write(Fixture.tone(2_000, 0.2), seconds: 4, to: document)
        document.edit(.all) { project in
            project.trimEnd = 3
            project.audioClips = [VideoAudioClip(kind: .music, fileName: music, displayName: music, startTime: 0, duration: 4, mediaDuration: 4,
                                                   ducks: true)]
        }
        XCTAssertFalse(document.sounds.isReady(for: document.project))
        var settings = VideoExportSettings()
        settings.quality = .medium
        let output = directory.appendingPathComponent("waited.mp4")
        let job = try VideoEditorExporter(document: document).mp4Job(settings, outputURL: output)
        document.edit(.all) { $0.trimEnd = 1; $0.audioClips = [] }
        XCTAssertEqual(job.waitsFor, L("Getting the sound ready..."))
        XCTAssertNil(job.frames, "nobody knows yet what it writes")
        var waited: [Double] = [], reported: [Double] = [], frames: Int?
        try await job.export(to: output, progress: { reported.append($0) }, onStart: {
            (frames, waited, reported) = ($0, reported, [])
        })
        XCTAssertEqual(frames, 90, "the edit it was asked for")
        XCTAssertEqual(waited, waited.sorted())
        XCTAssertLessThan(waited.last ?? 0, 1, "only a file is ever done")
        XCTAssertEqual(reported.last, 1)
        XCTAssertEqual(reported, reported.sorted(), "progress never goes back")
        let asset = AVURLAsset(url: output)
        XCTAssertEqual(asset.duration.seconds, 3, accuracy: 0.001)
        XCTAssertEqual(Fixture.level(of: 2_000, in: try Fixture.samples(of: asset), at: 1.5), 0.2 * 0.3, accuracy: 0.01)
    }

    func testAnExportThatWaitsCanBeCancelled() async throws {
        let url = try await Fixture.take(in: directory, seconds: 2, microphone: Self.speaking([1...1.5]))
        let document = try await Fixture.document(for: url, in: directory)
        let music = try Fixture.write(Fixture.tone(2_000), seconds: 1, to: document)
        document.edit(.all) {
            $0.audioClips = [VideoAudioClip(kind: .music, fileName: music, displayName: music, startTime: 0, duration: 1, mediaDuration: 1,
                                               ducks: true)]
        }
        let output = directory.appendingPathComponent("cancelled.mp4")
        let job = try VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: output)
        let export = Task { try await job.export(to: output) }
        export.cancel()
        do {
            try await export.value
            XCTFail("it was cancelled")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    /// The preview starts at once and lowers the music when it knows where.
    func testThePreviewCatchesUp() async throws {
        let url = try await Fixture.take(in: directory, seconds: 4, microphone: Self.speaking([2...3]))
        let document = try await Fixture.document(for: url, in: directory)
        let music = try Fixture.write(Fixture.tone(2_000), seconds: 4, to: document)
        document.edit(.all) {
            $0.audioClips = [VideoAudioClip(kind: .music, fileName: music, displayName: music, startTime: 0, duration: 4, mediaDuration: 4,
                                                   ducks: true)]
        }
        let known = expectation(forNotification: VideoSoundLibrary.didChange, object: document.sounds)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        let generation = playback.itemGeneration
        await fulfillment(of: [known], timeout: 20)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { DispatchQueue.main.async { continuation.resume() } } }
        let item = try XCTUnwrap(playback.player.currentItem)
        let track = try XCTUnwrap(item.asset.tracks(withMediaType: .audio).last)
        let parameters = try XCTUnwrap(item.audioMix?.inputParameters.first { $0.trackID == track.trackID })
        var start: Float = 0, end: Float = 0, range = CMTimeRange.zero
        XCTAssertTrue(parameters.getVolumeRamp(for: CMTime(value: 5, timescale: 2), startVolume: &start, endVolume: &end, timeRange: &range))
        XCTAssertEqual(start, 0.3, accuracy: 0.001)
        XCTAssertEqual(playback.itemGeneration, generation, "without starting the player over")
    }

    // MARK: Long takes

    /// Memory the process holds that isn't backed by files.
    nonisolated private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// Five minutes of stereo sound are 115 MB decoded. Neither reading its
    /// levels nor mixing it may hold more than a part of that.
    func testLongSoundsAreStreamed() async throws {
        let url = directory.appendingPathComponent("long.wav")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                                                                   AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
            let second = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
            second.frameLength = 48_000
            for channel in 0..<2 {
                for index in 0..<48_000 { second.floatChannelData![channel][index] = Fixture.tone(500)(Double(index) / 48_000) }
            }
            for _ in 0..<300 { try file.write(from: second) }
        }
        let asset = AVURLAsset(url: url), before = Self.footprint()
        var most = 0
        let levels = try SoundLevels.read(asset.tracks(withMediaType: .audio), of: asset, isCancelled: {
            most = max(most, Self.footprint() - before)
            return false
        })
        XCTAssertEqual(levels.duration, 300, accuracy: 0.05)
        XCTAssertLessThan(most, 50_000_000, "reading levels")

        // Looped under a take, as a composition of 300 pieces.
        let composition = AVMutableComposition()
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        track.naturalTimeScale = 48_000
        let source = asset.tracks(withMediaType: .audio)[0]
        for second in 0..<300 {
            try track.insertTimeRange(CMTimeRange(start: CMTime(value: 7, timescale: 1), duration: CMTime(value: 1, timescale: 1)),
                                      of: source, at: CMTime(value: CMTimeValue(second), timescale: 1))
        }
        most = 0
        let beforeMix = Self.footprint()
        let output = directory.appendingPathComponent("mix.m4a")
        var request = VideoTranscoder.Request(asset: composition, videoTrack: nil, audioTracks: [track], composition: nil,
                                              timeRange: CMTimeRange(start: .zero, duration: composition.duration), outputURL: output,
                                              videoSettings: [:], decodedSize: nil, outputTransform: .identity)
        request.fileType = .m4a
        try await VideoTranscoder.export(request) { _ in
            let held = Self.footprint() - beforeMix
            DispatchQueue.main.async { most = max(most, held) }
        }
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertLessThan(most, 50_000_000, "mixing")
    }
}
