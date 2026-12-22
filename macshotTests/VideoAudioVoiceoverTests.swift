import AVFoundation
import XCTest

/// Recording a voice-over against the playing preview, with a microphone made
/// of numbers: nothing here listens to a real one.
@MainActor
final class VideoAudioVoiceoverTests: XCTestCase {
    private var directory: URL!
    private var playback: VideoEditorPlayback!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        playback?.tearDown()
        playback = nil
        try FileManager.default.removeItem(at: directory)
    }

    private typealias Fixture = StudioAudioFixture

    /// Makes samples for the time that passes, stamped with the host's clock,
    /// as a real one does.
    private final class FakeMicrophone: @unchecked Sendable {
        /// Amplitude at a host time; nil: it sends nothing.
        private let sound: @Sendable (Double) -> Float?
        private let lock = NSLock()
        private var stops = 0
        private var lose: (@Sendable () -> Void)?

        init(_ sound: @escaping @Sendable (Double) -> Float?) { self.sound = sound }

        static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
        var isStopped: Bool { lock.withLock { stops > 0 } }
        func disconnect() { lock.withLock { lose }?() }

        var microphone: VoiceoverSession.Microphone {
            { [self] queue, onSample, onLoss in
                lock.withLock { lose = onLoss }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                let format = try XCTUnwrap(AudioMixdown.format(channels: 1))
                var reached = Self.now
                timer.schedule(deadline: .now(), repeating: .milliseconds(10))
                timer.setEventHandler { [sound] in
                    let count = Int((Self.now - reached) * 48_000)
                    guard count > 0 else { return }
                    let samples = (0..<count).compactMap { sound(reached + Double($0) / 48_000) }
                    if samples.count == count, let buffer = AudioMixdown.buffer(of: samples, channels: 1, format: format,
                                                                                at: CMTime(seconds: reached, preferredTimescale: 1_000_000_000)) {
                        onSample(buffer)
                    }
                    reached += Double(count) / 48_000
                }
                timer.resume()
                return { [self] in
                    timer.cancel()
                    lock.withLock { stops += 1 }
                }
            }
        }
    }

    private func open(seconds: Double = 8, _ edit: (VideoProject) -> Void = { _ in }) async throws -> VideoEditorDocument {
        let take = try await Fixture.take(in: directory, seconds: seconds, microphone: Fixture.tone(440, 0.02))
        let document = try await Fixture.document(for: take, in: directory)
        document.edit(.all) { edit($0) }
        playback = VideoEditorPlayback(document: document)
        playback.player.volume = 0
        return document
    }

    /// What a session ended with.
    private final class Result { var ending: VoiceoverSession.Ending?; var clip: VideoAudioClip? }

    private func session(_ document: VideoEditorDocument, from time: Double, _ microphone: FakeMicrophone) throws -> (VoiceoverSession, Result) {
        let url = try XCTUnwrap(document.mediaImportDestination(prefix: "voiceover", extension: "caf", fallback: "caf"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let place = try XCTUnwrap(document.sounds.clock.place(from: time))
        let session = try VoiceoverSession(playback: playback, place: place, url: url, name: "Voiceover 1", microphone: microphone.microphone)
        // Otherwise as patient as the app: a busy Mac takes its time too.
        session.pace.beat = 0.05
        let result = Result()
        session.onEnd = { result.ending = $0; result.clip = $1 }
        return (session, result)
    }

    private func wait(_ seconds: Double = 8, _ what: String = "", until condition: () -> Bool) async throws {
        let limit = Date(timeIntervalSinceNow: seconds)
        while !condition(), Date() < limit { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// The preview's clock, for the microphone's queue, looked at once every few
    /// milliseconds of sound. With headphones over Bluetooth, two tests failed
    /// every time while it was looked at for each sample.
    private func previewClock() throws -> @Sendable (Double) -> Double? {
        let timebase = try XCTUnwrap(playback.player.currentItem?.timebase)
        final class Reading: @unchecked Sendable { var host = -Double.infinity; var time: Double? }
        let last = Reading()
        return { host in
            if !(0..<0.005).contains(host - last.host) {
                last.host = host
                last.time = CMTimebaseGetRate(timebase) > 0
                    ? CMSyncConvertTime(CMTime(seconds: host, preferredTimescale: 1_000_000_000), from: CMClockGetHostTimeClock(), to: timebase).seconds : nil
            }
            return last.time.map { $0 + host - last.host }
        }
    }

    private func files(_ document: VideoEditorDocument) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: document.projectDirectory?.path ?? "")) ?? []).filter { $0.hasPrefix("voiceover-") }
    }

    // MARK: Where it lands

    func testItLandsWhereItWasSpoken() async throws {
        // Trimmed, cut before it, sped up under it.
        let document = try await open { project in
            project.trimStart = 0.4
            project.cuts = [VideoCutSegment(startTime: 1, endTime: 1.7)]
            project.speeds = [VideoSpeedSegment(startTime: 3, endTime: 5, speedFactor: 2)]
        }
        let clock = try previewClock()
        // Someone who says "beep" the moment the preview shows 2.0 s of the
        // edit, for a third of a second.
        let microphone = FakeMicrophone { host in
            guard let time = clock(host), (2.4..<2.73).contains(time) else { return Float(0.001 * sin(host * 700)) }
            return Fixture.tone(880, 0.5)(time)
        }
        let (session, result) = try session(document, from: 2.2, microphone)
        session.start()
        try await wait(8, "it starts") { session.state == .recording }
        try await wait(8, "it runs") { session.elapsed > 1.6 }
        let elapsed = session.elapsed
        session.stop()
        try await wait(3, "it ends") { result.ending != nil }
        XCTAssertEqual(result.ending, .finished)
        let clip = try XCTUnwrap(result.clip)
        XCTAssertEqual(clip.startTime, 2.2, accuracy: 0.001)
        XCTAssertEqual(clip.duration, elapsed - VoiceoverTiming.stopNoise, accuracy: 0.15)

        document.edit(.all) { $0.muted = true; $0.audioClips = [clip] }
        let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        let start = try XCTUnwrap(Fixture.start(of: 880, amplitude: 0.5, in: samples))
        XCTAssertEqual(start, 2.0, accuracy: 0.01)
        XCTAssertEqual(Fixture.level(of: 880, in: samples, at: 2.15), 0.5, accuracy: 0.05)
        XCTAssertEqual(Fixture.level(of: 880, in: samples, at: 2.4), 0, accuracy: 0.02)
    }

    func testItStopsWithTheEdit() async throws {
        let document = try await open { $0.trimEnd = 2.5 }
        let microphone = FakeMicrophone { Float(0.2 * sin($0 * 3_000)) }
        let (session, result) = try session(document, from: 1.5, microphone)
        session.start()
        try await wait(8, "it ends by itself") { result.ending != nil }
        XCTAssertEqual(result.ending, .finished)
        XCTAssertEqual(try XCTUnwrap(result.clip).duration, 1, accuracy: 0.02)
        XCTAssertTrue(microphone.isStopped || session.state == .ended)
    }

    // MARK: While it runs

    func testThePreviewIsQuietAndKeepsItsItem() async throws {
        let document = try await open()
        playback.previewRate = 2
        let (session, result) = try session(document, from: 0.5, FakeMicrophone { _ in 0.1 })
        let generation = playback.itemGeneration
        session.start()
        try await wait(8, "it starts") { session.state == .recording }
        XCTAssertTrue(playback.player.isMuted, "a loudspeaker would be recorded")
        XCTAssertEqual(playback.player.rate, 1)
        XCTAssertGreaterThan(session.level, 0.05)
        // Something the preview plays changes: a sound that has been read, say.
        document.edit(.all) { $0.cuts = [VideoCutSegment(startTime: 5, endTime: 6)] }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(playback.itemGeneration, generation, "a new item would start its clock anew")
        session.discard()
        try await wait { result.ending != nil }
        try await wait(2, "it catches up") { self.playback.itemGeneration > generation }
        XCTAssertFalse(playback.player.isMuted)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.previewRate, 2)
    }

    func testThrownAwayMeansGone() async throws {
        let document = try await open()
        let microphone = FakeMicrophone { _ in 0.1 }
        let (session, result) = try session(document, from: 0.5, microphone)
        session.start()
        try await wait(8, "it runs") { session.elapsed > 0.5 }
        XCTAssertEqual(files(document).count, 2, "the sound and where it belongs")
        session.discard()
        try await wait { result.ending != nil && microphone.isStopped }
        XCTAssertEqual(result.ending, .discarded)
        XCTAssertNil(result.clip)
        XCTAssertEqual(files(document), [])
        XCTAssertEqual(playback.currentSourceTime, 0.5, accuracy: 0.001, "the next try starts where this one did")
    }

    func testCallingItOffDuringTheCountdown() async throws {
        let document = try await open()
        let microphone = FakeMicrophone { _ in 0.1 }
        let (session, result) = try session(document, from: 0.5, microphone)
        session.pace.beat = 5
        session.start()
        try await wait { session.state == .countdown(3) }
        session.stop()
        XCTAssertEqual(session.state, .countdown(3), "Space doesn't start it early or end it")
        session.discard()
        XCTAssertEqual(result.ending, .discarded)
        XCTAssertFalse(playback.isPlaying)
        try await wait { microphone.isStopped }
        XCTAssertEqual(files(document), [])
    }

    // MARK: When something goes wrong

    func testADisconnectedMicrophoneKeepsWhatWasSaid() async throws {
        let document = try await open()
        let microphone = FakeMicrophone { _ in 0.1 }
        let (session, result) = try session(document, from: 0.5, microphone)
        session.start()
        try await wait(8, "it runs") { session.elapsed > 1 }
        let elapsed = session.elapsed
        microphone.disconnect()
        try await wait { result.ending != nil }
        XCTAssertEqual(result.ending, .microphoneLost)
        XCTAssertEqual(try XCTUnwrap(result.clip).duration, elapsed, accuracy: 0.15)
        XCTAssertFalse(playback.isPlaying)
    }

    func testAMicrophoneThatJustStopsIsNoticed() async throws {
        let document = try await open()
        // It works until a second after the recording began.
        let clock = try previewClock()
        let (session, result) = try session(document, from: 0.5, FakeMicrophone { (host: Double) -> Float? in
            if let time = clock(host), time > 1.5 { return nil }
            return 0.1
        })
        // It sends again once the preview is paused, before the recording is put
        // away. Too late: that would only add the pause.
        session.onChange = { if session.state == .finishing { Thread.sleep(forTimeInterval: 0.05) } }
        session.pace.longestPause = 0.8
        session.start()
        try await wait(8) { result.ending != nil }
        XCTAssertEqual(result.ending, .microphoneLost)
        XCTAssertEqual(try XCTUnwrap(result.clip).duration, 1, accuracy: 0.1, "without the time nothing was recorded")
    }

    func testAMutedMicrophoneRecordsNothing() async throws {
        let document = try await open()
        let (session, result) = try session(document, from: 0.5, FakeMicrophone { _ in 0 })
        session.pace.longestSilence = 0.5
        session.start()
        try await wait { session.state == .recording }
        XCTAssertTrue(session.isSilent, "the window says so")
        try await wait { result.ending != nil }
        XCTAssertEqual(result.ending, .silent)
        XCTAssertNil(result.clip)
        XCTAssertEqual(files(document), [])
    }

    func testAMicrophoneThatNeverStarts() async throws {
        let document = try await open()
        let (dead, deadResult) = try session(document, from: 0.5, FakeMicrophone { _ in nil })
        dead.pace.patience = 0.5
        dead.start()
        try await wait { deadResult.ending != nil }
        XCTAssertEqual(deadResult.ending, .noMicrophone)
        let url = try XCTUnwrap(document.mediaImportDestination(prefix: "voiceover", extension: "caf", fallback: "caf"))
        let missing = try VoiceoverSession(playback: playback, place: try XCTUnwrap(document.sounds.clock.place(from: 0)), url: url, name: "",
                                           microphone: { _, _, _ in throw MicrophoneCapture.CaptureError.unavailable })
        let result = Result()
        missing.onEnd = { result.ending = $0; result.clip = $1 }
        missing.start()
        try await wait { result.ending != nil }
        XCTAssertEqual(result.ending, .noMicrophone)
        XCTAssertEqual(files(document), [])
    }

    func testClosingTheWindowKeepsIt() async throws {
        let document = try await open()
        let (session, result) = try session(document, from: 0.5, FakeMicrophone { _ in 0.1 })
        session.start()
        try await wait(8, "it runs") { session.elapsed > 0.8 }
        let elapsed = session.elapsed
        session.finishNow()
        XCTAssertEqual(result.ending, .finished, "at once: the window is about to be gone")
        XCTAssertEqual(try XCTUnwrap(result.clip).duration, elapsed - VoiceoverTiming.stopNoise, accuracy: 0.15)
    }

    /// Its note stays beside it then, so that opening the project again brings
    /// it back.
    func testAProjectThatCannotBeSavedKeepsTheNote() async throws {
        let document = try await open()
        let (session, result) = try session(document, from: 0.5, FakeMicrophone { _ in 0.1 })
        session.start()
        try await wait(8, "it runs") { session.elapsed > 0.5 }
        session.stop()
        try await wait { result.ending != nil }
        let clip = try XCTUnwrap(result.clip), folder = try XCTUnwrap(document.projectDirectory)
        document.edit(.all) { $0.audioClips = [clip] }

        // As with a full disk.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let isSaved = document.saveNow(synchronously: true)
        session.handedOver(isSaved: isSaved)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertFalse(isSaved)
        let restored = VoiceoverNote.unfinished(in: folder, known: [])
        XCTAssertEqual(restored.map(\.clip.fileName), [clip.fileName])

        XCTAssertTrue(document.saveNow(synchronously: true))
        session.handedOver(isSaved: true)
        XCTAssertTrue(VoiceoverNote.unfinished(in: folder, known: []).isEmpty)
        XCTAssertEqual(files(document), [clip.fileName])
    }

    func testACrashKeepsWhatWasSaid() async throws {
        let document = try await open()
        let (session, result) = try session(document, from: 1.5, FakeMicrophone { _ in 0.1 })
        session.start()
        try await wait(8, "it runs") { session.elapsed > 2 }
        XCTAssertTrue(VoiceoverNote.unfinished(in: try XCTUnwrap(document.projectDirectory), known: []).isEmpty, "it is still running")
        // The folder as a crash leaves it behind.
        let crashed = directory.appendingPathComponent("crashed")
        let elapsed = session.elapsed
        try FileManager.default.copyItem(at: try XCTUnwrap(document.projectDirectory), to: crashed)
        session.discard()
        try await wait { result.ending != nil }

        let restored = VoiceoverNote.unfinished(in: crashed, known: [])
        XCTAssertEqual(restored.count, 1)
        let clip = try XCTUnwrap(restored.first?.clip)
        XCTAssertEqual(clip.kind, .voiceover)
        XCTAssertEqual(clip.displayName, "Voiceover 1")
        XCTAssertEqual(clip.startTime, 1.5, accuracy: 0.001)
        XCTAssertEqual(clip.duration, elapsed, accuracy: 0.2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: crashed.appendingPathComponent(clip.fileName).path))
        XCTAssertTrue(VoiceoverNote.unfinished(in: crashed, known: [clip.fileName]).isEmpty, "the project has it already")
        XCTAssertTrue(VoiceoverNote.unfinished(in: crashed, known: []).isEmpty, "and only once")
    }
}
