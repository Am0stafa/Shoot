import AVFoundation
import XCTest

/// Added sounds in finished files: where they start, how loud they are, how
/// they loop, and what muting the recording leaves.
@MainActor
final class VideoAudioSoundsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Fixture = StudioAudioFixture

    private func document(seconds: Double = 4, fps: Int = 30, microphone: Fixture.Sound? = StudioAudioFixture.tone(440),
                          system: Fixture.Sound? = nil) async throws -> VideoEditorDocument {
        try await Fixture.document(for: try await Fixture.take(in: directory, seconds: seconds, fps: fps, microphone: microphone, system: system),
                                   in: directory)
    }

    private func clip(_ fileName: String, at start: Double, duration: Double, media: Double, volume: Double = 1,
                      fadeIn: Double = 0, fadeOut: Double = 0, loops: Bool = false) -> VideoAudioClip {
        VideoAudioClip(kind: .music, fileName: fileName, displayName: fileName, startTime: start, duration: duration,
                       mediaDuration: media, volume: volume, fadeIn: fadeIn, fadeOut: fadeOut, loops: loops)
    }

    // MARK: Where

    /// One sound before, inside and after everything that moves time. Each
    /// must be heard when the picture reaches its place.
    func testSoundsStartWhereThePictureIs() async throws {
        let document = try await document()
        // Each sound is a tone of its own, 0.2 s long.
        let places: [(tone: Double, source: Double, shownFrom: Double)] = [
            (1_000, 0.10, 0.20),   // trimmed away: starts with the edit
            (2_000, 0.60, 0.75),   // cut out: starts at the seam
            (3_000, 1.10, 1.10),   // in the double-speed part
            (5_000, 1.25, 1.25),   // at the held frame: with the hold
            (7_000, 2.00, 2.00),   // after all of it
            (9_000, 2.95, 2.95),   // before the end, which cuts it off
        ]
        let clips = try places.map { place in
            clip(try Fixture.write(Fixture.tone(place.tone, 0.5), seconds: 0.2, to: document), at: place.source,
                 duration: 0.2, media: 0.2)
        }
        document.edit(.all) { project in
            project.muted = true
            project.trimStart = 0.2
            project.trimEnd = 3
            project.cuts = [VideoCutSegment(startTime: 0.5, endTime: 0.75)]
            project.speeds = [VideoSpeedSegment(startTime: 1, endTime: 1.5, speedFactor: 2)]
            project.freezes = [VideoFreezeSegment(atTime: 1.25, holdDuration: 0.5)]
            project.audioClips = clips
        }
        // By hand: 0.3 s to the cut, 0.25 to the speed-up, twice 0.125 around
        // half a second of hold, then 1.5.
        let starts = [0, 0.3, 0.55 + 0.05, 0.55 + 0.125, 0.55 + 0.25 + 0.5 + 0.5, 0.55 + 0.25 + 0.5 + 1.45]
        for quality in [VideoQuality.medium, .high] {
            let asset = try await Fixture.export(document, quality: quality, in: directory)
            XCTAssertEqual(asset.duration.seconds, 2.8, accuracy: 0.001, "\(quality)")
            let samples = try Fixture.samples(of: asset)
            let frames = try Fixture.frameNumbers(of: asset)
            for (place, expected) in zip(places, starts) {
                let start = try XCTUnwrap(Fixture.start(of: place.tone, amplitude: 0.5, in: samples), "\(place.tone) Hz, \(quality)")
                XCTAssertEqual(start, expected, accuracy: 0.01, "\(place.tone) Hz, \(quality)")
                // The frame on screen at that moment is the sound's own place.
                let shown = try XCTUnwrap(frames.last { $0.time <= max(0, expected) + 0.001 })
                XCTAssertEqual(Double(shown.number) / 30, place.shownFrom, accuracy: 0.035, "\(place.tone) Hz, \(quality)")
            }
            XCTAssertLessThan(Fixture.level(of: 440, in: samples, at: 1.5, over: 0.2), 0.005, "the recording is muted, \(quality)")
        }
    }

    /// Left to itself, AVFoundation would play this one 12 ms early: it
    /// miscounts the silence before it (see `SoundReader`).
    func testASoundAtAnotherSampleRateStartsWhereThePictureIs() async throws {
        let document = try await document(seconds: 10.5, fps: 10)
        let name = try Fixture.write(Fixture.tone(1_000, 0.5), seconds: 0.5, rate: 44_100, as: "m4a", to: document)
        let sound = clip(name, at: 9.5, duration: 0.5, media: 0.5)
        // On its own, and beside the recording.
        for isMuted in [true, false] {
            document.edit(.all) { $0.audioClips = [sound]; $0.muted = isMuted }
            for quality in [VideoQuality.medium, .high] {
                let samples = try Fixture.samples(of: try await Fixture.export(document, quality: quality, in: directory))
                let start = try XCTUnwrap(Fixture.start(of: 1_000, amplitude: 0.5, in: samples), "muted: \(isMuted), \(quality)")
                XCTAssertEqual(start, 9.5, accuracy: 0.003, "muted: \(isMuted), \(quality)")
            }
        }
    }

    /// The preview plays the whole recording and stops at the trim end; its
    /// sounds must sit where the export has them, whatever is cut, held or
    /// joined.
    func testThePreviewPlacesSoundsLikeTheExport() async throws {
        let document = try await document()
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 0.4, to: document)
        let joined = try await Fixture.joined(Fixture.tone(600), seconds: 1.5, to: document)
        var random = SeededGenerator(seed: 21)
        let planner = VideoRenderPlanner(document: document)
        for round in 0..<60 {
            document.edit(.all) { project in
                project.trimStart = Double.random(in: 0...1, using: &random)
                project.trimEnd = Double.random(in: 2...4, using: &random)
                project.cuts = (0..<Int.random(in: 0...2, using: &random)).map { _ in
                    let start = Double.random(in: 0...3.4, using: &random)
                    return VideoCutSegment(startTime: start, endTime: start + Double.random(in: 0.1...0.6, using: &random))
                }
                project.speeds = Bool.random(using: &random) ? [VideoSpeedSegment(startTime: 1.2, endTime: 1.9, speedFactor: 2.5)] : []
                project.freezes = Bool.random(using: &random)
                    ? [VideoFreezeSegment(atTime: Double.random(in: 0...3.9, using: &random), holdDuration: 0.7)] : []
                let moments = [project.trimStart, project.trimEnd, project.cuts.first?.startTime ?? 2, Double.random(in: 0...4, using: &random)]
                project.inserts = moments.filter { _ in Bool.random(using: &random) }.map { joined($0, Double.random(in: 0.2...1.5, using: &random)) }
                project.fadeOut = 0.5
                project.audioClips = (0..<3).map { _ in
                    clip(name, at: Double.random(in: 0...3.9, using: &random), duration: Double.random(in: 0.2...6, using: &random),
                         media: 0.4, loops: true)
                }
            }
            let project = document.project
            let export = try planner.processed(project: project, from: project.trimStart, to: project.trimEnd, includeAudio: true)
            let preview = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true, isPreview: true)
            let edit = VideoTimelineMapping(entries: preview.timeMap).editRange(trimStart: project.trimStart, trimEnd: project.trimEnd)
            XCTAssertEqual(edit.upperBound - edit.lowerBound, export.duration, accuracy: 0.000_01, "round \(round)")
            for clip in project.audioClips {
                func heard(_ result: VideoCompositionBuilder.Result, from offset: Double) -> Double? {
                    result.sounds.first { $0.source == .clip(clip.id) }?.track.segments.first { !$0.isEmpty }
                        .map { $0.timeMapping.target.start.seconds - offset }
                }
                let exported = heard(export, from: 0)
                let previewed = heard(preview, from: edit.lowerBound).flatMap { $0 < edit.upperBound - edit.lowerBound - 0.000_1 ? $0 : nil }
                XCTAssertEqual(exported ?? -1, previewed ?? -1, accuracy: 0.000_1, "round \(round)")
            }
            // The same fades at the same moments of the edit.
            let last = Double(export.duration)
            for (sound, twin) in zip(export.sounds.prefix(1), preview.sounds.prefix(1)) {
                for time in [last - 0.45, last - 0.25, last - 0.05] where time > 0 {
                    XCTAssertEqual(try XCTUnwrap(volume(of: sound.track, in: export.audioMix, at: time)),
                                   try XCTUnwrap(volume(of: twin.track, in: preview.audioMix, at: time + edit.lowerBound)),
                                   accuracy: 0.001, "round \(round)")
                }
            }
        }
    }

    /// The volume a mix gives a track at a moment.
    private func volume(of track: AVAssetTrack, in mix: AVAudioMix?, at time: Double) -> Float? {
        guard let parameters = mix?.inputParameters.first(where: { $0.trackID == track.trackID }) else { return nil }
        var start: Float = 0, end: Float = 0, range = CMTimeRange.zero
        guard parameters.getVolumeRamp(for: CMTime(seconds: time, preferredTimescale: 48_000), startVolume: &start, endVolume: &end,
                                       timeRange: &range) else { return nil }
        guard range.duration.isNumeric, range.duration.seconds > 0 else { return end }
        return start + (end - start) * Float((time - range.start.seconds) / range.duration.seconds)
    }

    func testASoundThatIsOverBeforeTheEditStartsIsLeftOut() {
        let kept = VideoSoundPlacement.timeMap(of: [.init(kind: .normal, srcStart: 3, srcEnd: 5, compositionDuration: 2),
                                                    .init(kind: .normal, srcStart: 7, srcEnd: 9, compositionDuration: 2)])
        func start(_ time: Double, _ duration: Double) -> Double? {
            VideoSoundPlacement.start(ofSoundAt: time, lasting: duration, trimStart: 3, timeMap: kept)
        }
        XCTAssertNil(start(1, 1.5), "over at 2.5, before anything is kept")
        XCTAssertEqual(start(1, 2.5), 0, "still going at 3: from its beginning")
        XCTAssertNil(start(5.5, 1), "over inside the cut")
        XCTAssertEqual(start(5.5, 2), 2, "moved to the seam")
        XCTAssertNil(start(9, 10), "nothing is kept from there on")
    }

    // MARK: Length

    func testALoopHasNoSeams() async throws {
        let document = try await document(seconds: 3, microphone: nil)
        // A whole number of waves per file, in the file's own rate.
        for (rate, ext) in [(48_000.0, "caf"), (44_100, "wav"), (44_100, "m4a")] {
            let name = try Fixture.write(Fixture.tone(400, 0.5), seconds: 0.35, rate: rate, as: ext, to: document)
            document.edit(.all) { $0.audioClips = [clip(name, at: 0.25, duration: 2.5, media: 0.35, loops: true)] }
            let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
            // Clear of both ends, every stretch is the same tone at the same level.
            for time in stride(from: 0.3, to: 2.7, by: 0.005) {
                XCTAssertEqual(Fixture.level(of: 400, in: samples, at: time), 0.5, accuracy: ext == "m4a" ? 0.05 : 0.02,
                               "\(ext) at \(time)")
            }
            XCTAssertLessThan(Fixture.peak(samples, 2.8, 3), 0.01, "it stops after its duration")
        }
    }

    /// Another recording as a sound: its tracks don't start together.
    func testTracksOfAFileKeepTheirPlacesWhenItLoops() async throws {
        let document = try await document(seconds: 4, microphone: nil)
        let folder = try XCTUnwrap(document.projectDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 1 s of 1 kHz, and 3 kHz over its second half.
        try await Fixture.write([(sound: Fixture.tone(1_000), start: 0, seconds: 1), (sound: Fixture.tone(3_000), start: 0.5, seconds: 0.5)],
                                to: folder.appendingPathComponent("two.mov"))

        document.edit(.all) { $0.audioClips = [clip("two.mov", at: 1, duration: 2.8, media: 1, loops: true)] }
        let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        for (time, second) in [(1.25, false), (1.75, true), (2.25, false), (2.75, true), (3.25, false), (3.7, true)] {
            XCTAssertEqual(Fixture.level(of: 1_000, in: samples, at: time), 0.3, accuracy: 0.02, "\(time)")
            XCTAssertEqual(Fixture.level(of: 3_000, in: samples, at: time), second ? 0.3 : 0, accuracy: 0.02, "\(time)")
        }
        XCTAssertEqual(try XCTUnwrap(Fixture.start(of: 3_000, amplitude: 0.3, in: samples)), 1.5, accuracy: 0.005)
        XCTAssertLessThan(Fixture.peak(samples, 3.85, 4), 0.01)
        // Skipping into the file skips both tracks alike.
        document.edit(.all) { $0.audioClips = [clip("two.mov", at: 1, duration: 0.8, media: 1)]; $0.audioClips[0].mediaStart = 0.2 }
        let skipped = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(try XCTUnwrap(Fixture.start(of: 1_000, amplitude: 0.3, in: skipped)), 1, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(Fixture.start(of: 3_000, amplitude: 0.3, in: skipped)), 1.3, accuracy: 0.005)
    }

    func testTheEditEndsASoundAndNotTheOtherWayRound() async throws {
        let document = try await document(seconds: 2, microphone: nil)
        let name = try Fixture.write(Fixture.tone(1_000, 0.5), seconds: 5, to: document)
        document.edit(.all) { project in
            project.trimEnd = 1.5
            project.audioClips = [clip(name, at: 0.5, duration: 5, media: 5, fadeOut: 0.5)]
        }
        for quality in [VideoQuality.medium, .high] {
            let asset = try await Fixture.export(document, quality: quality, in: directory)
            XCTAssertEqual(asset.duration.seconds, 1.5, accuracy: 0.001)
            XCTAssertEqual(try Fixture.frameNumbers(of: asset).count, 45)
            let samples = try Fixture.samples(of: asset)
            XCTAssertEqual(Fixture.level(of: 1_000, in: samples, at: 0.9), 0.5, accuracy: 0.02)
            // Its fade-out leads up to where it really ends.
            XCTAssertEqual(Fixture.level(of: 1_000, in: samples, at: 1.25), 0.25, accuracy: 0.03)
            XCTAssertLessThan(Fixture.level(of: 1_000, in: samples, at: 1.48), 0.04)
        }
    }

    // MARK: How loud

    func testVolumesAndFadesInTheFile() async throws {
        let document = try await document(microphone: Fixture.tone(440, 0.2), system: Fixture.tone(1_500, 0.2))
        let name = try Fixture.write(Fixture.tone(3_000, 0.2), seconds: 2, to: document)
        document.edit(.all) { project in
            project.audio.microphoneVolume = 2
            project.audio.systemVolume = 0.5
            project.fadeIn = 1
            project.fadeOut = 0.5
            project.audioClips = [clip(name, at: 1, duration: 2, media: 2, volume: 1.5, fadeIn: 0.5, fadeOut: 1)]
        }
        for quality in [VideoQuality.medium, .high] {
            let samples = try Fixture.samples(of: try await Fixture.export(document, quality: quality, in: directory))
            func expect(_ frequency: Double, _ time: Double, _ level: Double, line: UInt = #line) {
                XCTAssertEqual(Fixture.level(of: frequency, in: samples, at: time), level, accuracy: 0.02, "\(quality)", line: line)
            }
            expect(440, 1.5, 0.4)        // 200 %
            expect(1_500, 1.5, 0.1)      // 50 %
            expect(440, 0.5, 0.2)        // halfway into the edit's fade-in
            expect(440, 3.75, 0.2)       // halfway into its fade-out
            expect(1_500, 3.75, 0.05)
            expect(3_000, 1.25, 0.15)    // halfway into the sound's own fade-in
            expect(3_000, 1.75, 0.3)     // 150 %
            expect(3_000, 2.5, 0.15)     // halfway into its fade-out
        }
    }

    func testTooLoudAMixIsTurnedDownInsteadOfCutOff() async throws {
        let document = try await document(microphone: Fixture.tone(440, 0.6), system: Fixture.tone(1_500, 0.6))
        document.edit(.all) { $0.audio.microphoneVolume = 2; $0.audio.systemVolume = 2 }
        for quality in [VideoQuality.medium, .high] {
            let samples = try Fixture.samples(of: try await Fixture.export(document, quality: quality, in: directory))
            // AAC itself overshoots a little.
            XCTAssertLessThan(Fixture.peak(samples, 0.5, 3.5), 1.05)
            // Two equal tones stay equal, with next to nothing where cutting
            // off their tops would put a third one.
            let microphone = Fixture.level(of: 440, in: samples, at: 2, over: 0.5), system = Fixture.level(of: 1_500, in: samples, at: 2, over: 0.5)
            XCTAssertEqual(microphone, system, accuracy: 0.02)
            XCTAssertGreaterThan(microphone, 0.4)
            XCTAssertLessThan(Fixture.level(of: 2 * 1_500 - 440, in: samples, at: 2, over: 0.5), 0.02)
        }
    }

    // MARK: Muting

    func testAMutedRecordingKeepsTheAddedSounds() async throws {
        let document = try await document(seconds: 2)
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 1, to: document)
        for quality in [VideoQuality.medium, .high] {
            document.edit(.all) { project in
                project.muted = true
                project.audioClips = [clip(name, at: 0.5, duration: 1, media: 1)]
            }
            let samples = try Fixture.samples(of: try await Fixture.export(document, quality: quality, in: directory))
            XCTAssertEqual(Fixture.level(of: 1_000, in: samples, at: 1), 0.3, accuracy: 0.02)
            XCTAssertLessThan(Fixture.level(of: 440, in: samples, at: 1), 0.005)
            document.edit(.all) { $0.audioClips = [] }
            let silent = try await Fixture.export(document, quality: quality, in: directory)
            XCTAssertTrue(silent.tracks(withMediaType: .audio).isEmpty, "nothing sounds: no audio track")
        }
    }

    func testAMissingSoundIsSkipped() async throws {
        let document = try await document(seconds: 2)
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 1, to: document)
        let garbage = "broken.m4a"
        try Data(repeating: 7, count: 4_000).write(to: try XCTUnwrap(document.projectMediaURL(garbage)))
        document.edit(.all) { project in
            project.audioClips = [clip("gone.m4a", at: 0, duration: 1, media: 1), clip(garbage, at: 0, duration: 1, media: 1),
                                  clip(name, at: 0.5, duration: 1, media: 1)]
        }
        let samples = try Fixture.samples(of: try await Fixture.export(document, in: directory))
        XCTAssertEqual(Fixture.level(of: 1_000, in: samples, at: 1), 0.3, accuracy: 0.02)
        XCTAssertEqual(Fixture.level(of: 440, in: samples, at: 1), 0.3, accuracy: 0.02)
    }

    /// GIFs have no sound; added sounds must not get in their way.
    func testAGIFWithSounds() async throws {
        let document = try await document(seconds: 2)
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 1, to: document)
        document.edit(.all) { project in
            project.cuts = [VideoCutSegment(startTime: 0.5, endTime: 1)]
            project.audioClips = [clip(name, at: 0.25, duration: 8, media: 1, loops: true)]
        }
        var settings = VideoExportSettings()
        settings.format = .gif
        settings.gifFPS = 10
        let url = directory.appendingPathComponent("sounds.gif")
        try await GIFExporter.export(try VideoEditorExporter(document: document).gifRequest(settings, outputURL: url)) { _ in }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let seconds = (0..<CGImageSourceGetCount(source)).reduce(0.0) { sum, index in
            let gif = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            return sum + ((gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? 0)
        }
        XCTAssertEqual(seconds, 1.5, accuracy: 0.05)
    }

    // MARK: Size and copying

    func testTheSizeEstimateCountsWhatSounds() async throws {
        let document = try await document(seconds: 2)
        let name = try Fixture.write(Fixture.tone(1_000), seconds: 1, to: document)
        var settings = VideoExportSettings()
        settings.quality = .medium
        let exporter = VideoEditorExporter(document: document)
        document.edit(.all) { $0.muted = true }
        let silent = try XCTUnwrap(exporter.estimatedBytes(settings))
        document.edit(.all) { $0.audioClips = [clip(name, at: 0.5, duration: 1, media: 1)] }
        let oneSound = try XCTUnwrap(exporter.estimatedBytes(settings))
        // The estimate adds 3 % for the container.
        XCTAssertEqual(Double(oneSound - silent), 128_000 / 8 * 2 * 1.03, accuracy: 2)
        document.edit(.all) { $0.muted = false }
        XCTAssertEqual(Double(try XCTUnwrap(exporter.estimatedBytes(settings)) - silent), 192_000 / 8 * 2 * 1.03, accuracy: 2,
                       "two sounds become one stereo track")
        document.edit(.all) { $0.trimEnd = 0.4 }
        let trimmed = try XCTUnwrap(exporter.estimatedBytes(settings))
        document.edit(.all) { $0.muted = true }
        XCTAssertEqual(Double(trimmed - (try XCTUnwrap(exporter.estimatedBytes(settings)))), 128_000 / 8 * 0.4 * 1.03, accuracy: 2,
                       "the sound starts after the end")
    }
}
