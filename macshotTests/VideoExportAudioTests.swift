import AVFoundation
import XCTest

/// Browsers, Slack, Discord and most web players decode only one audio track,
/// so every MP4 export of a take with microphone and system audio must carry
/// both sources in one track, at every quality and on the copy path.
@MainActor
final class VideoExportAudioTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// The editor's whole timeline over a fixture, as `VideoEditorExporter` prepares it.
    private func prepared(_ source: URL, includeAudio: Bool = true)
        throws -> (VideoCompositionBuilder.Result, AVMutableVideoComposition) {
        let asset = AVURLAsset(url: source)
        // The editor's source duration is the video track's.
        let duration = try XCTUnwrap(asset.tracks(withMediaType: .video).first).timeRange.duration.seconds
        let processed = try VideoCompositionBuilder.build(asset: asset,
            pieces: [.init(kind: .normal, srcStart: 0, srcEnd: duration, compositionDuration: duration)],
            includeAudio: includeAudio)
        let composition = try VideoCompositionRendering.scaleComposition(track: processed.videoTrack,
            renderSize: CGSize(width: 64, height: 64), duration: processed.composition.duration,
            frameDuration: processed.frameDuration)
        return (processed, composition)
    }

    private func export(_ source: URL, quality: VideoQuality, includeAudio: Bool = true) async throws -> AVURLAsset {
        let (processed, composition) = try prepared(source, includeAudio: includeAudio)
        let job = VideoEditorExporter.mp4Job(processed: processed, composition: composition,
            plan: try ExportFixture.plan(quality), frameDuration: processed.frameDuration, sourceLease: nil,
            outputURL: directory.appendingPathComponent("unused.mp4"))
        let output = directory.appendingPathComponent("\(quality.rawValue)-\(UUID().uuidString).mp4")
        try await job.export(to: output)
        return AVURLAsset(url: output)
    }

    func testEveryQualityWritesOneTrackCarryingBothSources() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        XCTAssertEqual(AVURLAsset(url: source).tracks(withMediaType: .audio).count, 2)
        for quality: VideoQuality in [.high, .medium, .low] {
            let output = try await export(source, quality: quality)
            let tracks = output.tracks(withMediaType: .audio)
            XCTAssertEqual(tracks.count, 1, "\(quality) wrote \(tracks.count) audio tracks")
            let track = try XCTUnwrap(tracks.first)
            XCTAssertEqual(try AudioTones.channels(of: track), 2, "\(quality)")
            // A sample-rate clock, not the ~1 GHz editing clock (silent in ffmpeg players).
            XCTAssertEqual(track.naturalTimeScale, 48_000, "\(quality)")
            XCTAssertEqual(output.duration.seconds, 2, accuracy: 0.05, "\(quality)")
            // The fixture's microphone is 440 Hz; system audio is 880 Hz left
            // and 1320 Hz right, all at 0.3. Both sources are in the one track,
            // at unity like the preview, and the narration is in both ears.
            let levels = try AudioTones.levels(in: output, frequencies: [440, 880, 1320])
            let (left, right) = (levels[0], levels[1])
            for (channel, name) in [(left, "left"), (right, "right")] {
                XCTAssertGreaterThan(channel[0], 0.15, "\(quality): microphone missing on the \(name)")
                XCTAssertLessThan(channel[0], 0.45, "\(quality): microphone boosted on the \(name)")
            }
            XCTAssertEqual(left[1], 0.3, accuracy: 0.06, "\(quality): system audio missing on the left")
            XCTAssertEqual(right[2], 0.3, accuracy: 0.06, "\(quality): system audio missing on the right")
            XCTAssertLessThan(left[2], 0.03, "\(quality): channels swapped or bled")
            XCTAssertLessThan(right[1], 0.03, "\(quality): channels swapped or bled")
        }
    }

    /// The writer resamples a recording's only sound. What comes after an
    /// empty stretch, and after a long freeze, has to stay with its picture.
    func testAnOnlySoundKeepsItsPlaceAtAnyRate() async throws {
        let picture = AVURLAsset(url: try await StudioAudioFixture.take(in: directory, seconds: 12, microphone: nil))
        let all = CMTimeRange(start: .zero, duration: picture.duration)
        for rate in [48_000.0, 44_100, 16_000] {
            let sound = directory.appendingPathComponent("\(Int(rate)).mov")
            try await StudioAudioFixture.write([(sound: StudioAudioFixture.tone(440, 0.3), start: 8, seconds: 1)], rate: rate, to: sound)
            let both = AVMutableComposition(), late = AVURLAsset(url: sound)
            for (asset, type) in [(picture, AVMediaType.video), (late, .audio)] {
                try both.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)?
                    .insertTimeRange(all, of: try XCTUnwrap(asset.tracks(withMediaType: type).first), at: .zero)
            }
            // A file, because a composition's frames can't be frozen.
            let movie = directory.appendingPathComponent("\(Int(rate))-take.mov")
            let writer = try XCTUnwrap(AVAssetExportSession(asset: both, presetName: AVAssetExportPresetPassthrough))
            writer.outputURL = movie
            writer.outputFileType = .mov
            await writer.export()
            XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
            let source = AVURLAsset(url: movie)
            XCTAssertEqual(SoundReader.rate(of: try XCTUnwrap(source.tracks(withMediaType: .audio).first)), rate)
            let processed = try VideoCompositionBuilder.build(asset: source, pieces: [
                .init(kind: .normal, srcStart: 0, srcEnd: 4, compositionDuration: 4),
                .init(kind: .freeze, srcStart: 4, srcEnd: 4, compositionDuration: 20),
                .init(kind: .normal, srcStart: 4, srcEnd: 12, compositionDuration: 8),
            ], includeAudio: true)
            let composition = try VideoCompositionRendering.scaleComposition(track: processed.videoTrack,
                renderSize: CGSize(width: 64, height: 64), duration: processed.composition.duration, frameDuration: processed.frameDuration)
            for quality: VideoQuality in [.high, .medium] {
                let output = directory.appendingPathComponent("\(UUID().uuidString).mp4")
                try await VideoEditorExporter.mp4Job(processed: processed, composition: composition, plan: try ExportFixture.plan(quality),
                                                     frameDuration: processed.frameDuration, sourceLease: nil, outputURL: output).export(to: output)
                let samples = try StudioAudioFixture.samples(of: AVURLAsset(url: output))
                XCTAssertEqual(try XCTUnwrap(StudioAudioFixture.start(of: 440, amplitude: 0.3, in: samples)), 28, accuracy: 0.004,
                               "\(Int(rate)) Hz, \(quality)")
            }
        }
    }

    func testAMutedExportHasNoAudio() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        for quality: VideoQuality in [.high, .medium] {
            let output = try await export(source, quality: quality, includeAudio: false)
            XCTAssertTrue(output.tracks(withMediaType: .audio).isEmpty, "\(quality)")
            XCTAssertEqual(output.tracks(withMediaType: .video).count, 1)
        }
    }

    func testASingleMicrophoneStaysOneMonoTrack() async throws {
        let source = try await AudioTones.microphoneOnlyMovie(in: directory)
        let output = try await export(source, quality: .medium)
        let track = try XCTUnwrap(output.tracks(withMediaType: .audio).first)
        XCTAssertEqual(output.tracks(withMediaType: .audio).count, 1)
        XCTAssertEqual(try AudioTones.channels(of: track), 1)
        XCTAssertGreaterThan(try AudioTones.levels(in: output, frequencies: [440])[0][0], 0.2)
    }

    /// Saving High without edits copies the source file, which would ship
    /// both tracks; a two-track take renders instead. This goes through the
    /// decision the editor makes (`needsRender`), with the fixture's own
    /// metadata as the editor loads it.
    func testTheCopyPathNeverShipsSeparateTracks() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        let metadata = try await PreparedVideoSource.loadMetadata(for: AVURLAsset(url: source))
        XCTAssertEqual(metadata.audioTrackCount, 2)
        func needsRender(audioTracks: Int, muted: Bool = false) -> Bool {
            let project = VideoProject(sourceDuration: metadata.duration, look: VideoLook())
            project.muted = muted
            let original = VideoSceneGeometry.layout(contentSize: metadata.size, crop: project.crop,
                                                     frame: project.look.frame)?.canvasSize
            return VideoEditorExporter.needsRender(format: .mp4, quality: .high, scale: 1, sourceSize: metadata.size,
                                                   originalSize: original, sourceFileExtension: source.pathExtension,
                                                   sourceCodec: metadata.encodingSource.codec, project: project,
                                                   drawsOverSource: false, audioTrackCount: audioTracks)
        }
        XCTAssertTrue(needsRender(audioTracks: metadata.audioTrackCount), "an untouched two-track take was copied")
        XCTAssertFalse(needsRender(audioTracks: 1), "the same take with one track is copied as is")
        XCTAssertFalse(needsRender(audioTracks: 0))
        XCTAssertTrue(needsRender(audioTracks: 2, muted: true), "muting renders, to drop the audio")

        XCTAssertTrue(VideoEditorExporter.mixesAudio(sourceTrackCount: 2, muted: false))
        XCTAssertTrue(VideoEditorExporter.mixesAudio(sourceTrackCount: 3, muted: false))
        XCTAssertFalse(VideoEditorExporter.mixesAudio(sourceTrackCount: 2, muted: true))
        XCTAssertFalse(VideoEditorExporter.mixesAudio(sourceTrackCount: 1, muted: false))
        XCTAssertFalse(VideoEditorExporter.mixesAudio(sourceTrackCount: 0, muted: false))
    }

    func testSizeEstimatesCountTheOneAudioTrackAnExportWrites() {
        XCTAssertEqual(VideoTranscoder.outputAudioBitrate(trackCount: 0), 0)
        XCTAssertEqual(VideoTranscoder.outputAudioBitrate(trackCount: 1), VideoTranscoder.audioBitrate)
        XCTAssertEqual(VideoTranscoder.outputAudioBitrate(trackCount: 2), VideoTranscoder.mixedAudioBitrate)
        XCTAssertEqual(VideoTranscoder.outputAudioBitrate(trackCount: 5), VideoTranscoder.mixedAudioBitrate)
        XCTAssertTrue((160_000...192_000).contains(VideoTranscoder.mixedAudioBitrate))
    }

    /// A player plays the enabled audio tracks: one language of a movie, or
    /// the full mix of an OBS recording, whose other tracks repeat its
    /// sources. Only when none is enabled does it fall back to the first.
    func testOnlyTheAudioTracksAPlayerPlaysAreTaken() {
        func played(_ enabled: [Bool]) -> [Int] {
            PreparedVideoSource.playedAudioTracks(Array(enabled.indices), isEnabled: { enabled[$0] })
        }
        XCTAssertEqual(played([true, true]), [0, 1], "a take's microphone and system audio both play")
        XCTAssertEqual(played([true, false]), [0])
        XCTAssertEqual(played([false, true, false]), [1], "the enabled language")
        XCTAssertEqual(played([true, false, false]), [0], "an OBS file's full mix, not its sources again")
        XCTAssertEqual(played([false, false]), [0], "none enabled: the first")
        XCTAssertEqual(played([]), [])
    }

    /// A disabled alternate track is never summed into the export (or the
    /// preview, which plays the same composition), and the editor counts
    /// only the track a player plays, so an untouched file isn't forced to
    /// render a mix.
    func testADisabledAlternateTrackIsNeverMixedIn() async throws {
        // The first track is 440 Hz, the second 880 Hz.
        let cases: [(enabled: [Bool], played: Double)] = [([true, false], 440), ([false, true], 880),
                                                          ([false, false], 440)]
        for (enabled, played) in cases {
            let source = try await AudioTones.tonesMovie(in: directory, tracks: [
                (frequency: 440, seconds: 2, enabled: enabled[0]), (frequency: 880, seconds: 2, enabled: enabled[1]),
            ])
            let asset = AVURLAsset(url: source)
            var flags: [Bool] = []
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            for track in tracks { flags.append(try await track.load(.isEnabled)) }
            XCTAssertEqual(flags, enabled, "the fixture lost its enabled flags")
            let metadata = try await PreparedVideoSource.loadMetadata(for: asset)
            XCTAssertEqual(metadata.audioTrackCount, 1, "\(enabled)")
            XCTAssertEqual(try prepared(source).0.audioTracks.count, 1, "\(enabled)")
            let output = try await export(source, quality: .medium)
            XCTAssertEqual(output.tracks(withMediaType: .audio).count, 1, "\(enabled)")
            let levels = try AudioTones.levels(in: output, frequencies: [440, 880])[0]
            let (kept, alternate) = played == 440 ? (levels[0], levels[1]) : (levels[1], levels[0])
            XCTAssertGreaterThan(kept, 0.15, "\(enabled): the played track is missing")
            XCTAssertLessThan(alternate, 0.03, "\(enabled): the alternate track was mixed in")
        }
    }

    /// The size estimate prices the audio an export writes: the played
    /// tracks with sound somewhere in the kept timeline, mixed into one.
    func testSizeEstimatesCountOnlyTheTracksTheTimelineKeeps() {
        let whole = CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1))
        let short = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1))
        func normal(_ start: Double, _ end: Double) -> VideoSpeeds.Piece {
            VideoSpeeds.Piece(kind: .normal, srcStart: start, srcEnd: end, compositionDuration: end - start)
        }
        func kept(_ ranges: [CMTimeRange], _ pieces: [VideoSpeeds.Piece], muted: Bool = false) -> Int {
            VideoEditorExporter.keptAudioTrackCount(audioTimeRanges: ranges, pieces: pieces, muted: muted, addedSounds: 0)
        }
        let speed = VideoSpeeds.Piece(kind: .speed, srcStart: 1, srcEnd: 3, compositionDuration: 1)
        let freeze = VideoSpeeds.Piece(kind: .freeze, srcStart: 1, srcEnd: 1, compositionDuration: 2)
        XCTAssertEqual(kept([whole, short], [normal(0, 10)]), 2)
        XCTAssertEqual(kept([whole, short], [normal(3, 10)]), 1, "trimmed past the short track: nothing to mix")
        XCTAssertEqual(kept([short], [normal(3, 10)]), 0, "trimmed past all audio")
        XCTAssertEqual(kept([whole, short], [normal(2, 10)]), 1, "a track ending where the trim starts")
        XCTAssertEqual(kept([whole, short], [normal(0, 1), normal(5, 10)]), 2, "a cut keeps its start")
        XCTAssertEqual(kept([whole, short], [speed]), 2)
        XCTAssertEqual(kept([whole, short], [freeze, normal(3, 10)]), 1, "a freeze holds a frame in silence")
        XCTAssertEqual(kept([whole, short], [normal(0, 10)], muted: true), 0)
        XCTAssertEqual(kept([.invalid, whole], [normal(0, 10)]), 1, "a track without a time range has no sound")
        XCTAssertEqual(kept([], [normal(0, 10)]), 0)
        XCTAssertEqual(VideoTranscoder.outputAudioBitrate(trackCount: kept([whole, short], [normal(3, 10)])),
                       VideoTranscoder.audioBitrate, "one source left is priced as one track, not a mix")
    }

    /// The estimate's count is the builder's, on a file whose second track
    /// stops a quarter of the way in, with the ranges the editor loads.
    func testTheEstimatedTrackCountIsWhatTheBuilderKeeps() async throws {
        let source = try await AudioTones.tonesMovie(in: directory, tracks: [
            (frequency: 440, seconds: 2, enabled: true), (frequency: 880, seconds: 0.5, enabled: true),
        ])
        let asset = AVURLAsset(url: source)
        let metadata = try await PreparedVideoSource.loadMetadata(for: asset)
        XCTAssertEqual(metadata.audioTimeRanges.count, 2)
        XCTAssertEqual(try XCTUnwrap(metadata.audioTimeRanges.last).end.seconds, 0.5, accuracy: 0.1)
        let videoEnd = metadata.duration
        func normal(_ start: Double, _ end: Double) -> VideoSpeeds.Piece {
            VideoSpeeds.Piece(kind: .normal, srcStart: start, srcEnd: end, compositionDuration: end - start)
        }
        let speed = VideoSpeeds.Piece(kind: .speed, srcStart: 0, srcEnd: 0.4, compositionDuration: 0.2)
        let freeze = VideoSpeeds.Piece(kind: .freeze, srcStart: 0.25, srcEnd: 0.25, compositionDuration: 0.5)
        let timelines: [(pieces: [VideoSpeeds.Piece], tracks: Int)] = [
            ([normal(0, videoEnd)], 2),
            ([normal(1, videoEnd)], 1),
            ([normal(0, 0.2), normal(1, videoEnd)], 2),
            ([speed, normal(1, videoEnd)], 2),
            ([freeze, normal(1, videoEnd)], 1),
        ]
        for (index, timeline) in timelines.enumerated() {
            let built = try VideoCompositionBuilder.build(asset: asset, pieces: timeline.pieces, includeAudio: true)
            XCTAssertEqual(built.audioTracks.count, timeline.tracks, "timeline \(index)")
            XCTAssertEqual(VideoEditorExporter.keptAudioTrackCount(audioTimeRanges: metadata.audioTimeRanges,
                                                                   pieces: timeline.pieces, muted: false, addedSounds: 0),
                           built.audioTracks.count, "timeline \(index)")
        }
    }
}

/// Decodes an export's audio and measures pure tones (Goertzel), so a test
/// can tell which source landed in which channel.
enum AudioTones {
    static func channels(of track: AVAssetTrack) throws -> UInt32 {
        let format = try XCTUnwrap((track.formatDescriptions as? [CMAudioFormatDescription])?.first)
        return try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee.mChannelsPerFrame
    }

    /// Amplitude of each frequency in each channel of the asset's first audio
    /// track, over 0.25-0.75 s (clear of encoder priming at the start). Keep
    /// `window` inside one piece of an edited timeline: a millisecond's shift
    /// between two pieces is half a wave of these tones and cancels them.
    static func levels(in asset: AVAsset, frequencies: [Double], window: Range<Int> = 12_000..<36_000) throws -> [[Double]] {
        let track = try XCTUnwrap(asset.tracks(withMediaType: .audio).first)
        let channelCount = Int(try channels(of: track))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channelCount,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var interleaved: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let data = try XCTUnwrap(sample.dataBuffer)
            var block = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
            block.withUnsafeMutableBytes { bytes in
                _ = CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            interleaved.append(contentsOf: block)
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThanOrEqual(interleaved.count / channelCount, window.upperBound, "too little audio")
        guard interleaved.count / channelCount >= window.upperBound else {
            return Array(repeating: Array(repeating: 0, count: frequencies.count), count: channelCount)
        }
        return (0..<channelCount).map { channel in
            let samples = window.map { Double(interleaved[$0 * channelCount + channel]) }
            return frequencies.map { goertzelAmplitude(samples, frequency: $0, sampleRate: 48_000) }
        }
    }

    static func goertzelAmplitude(_ samples: [Double], frequency: Double, sampleRate: Double) -> Double {
        let coefficient = 2 * cos(2 * .pi * frequency / sampleRate)
        var previous = 0.0, beforePrevious = 0.0
        for sample in samples {
            let current = sample + coefficient * previous - beforePrevious
            beforePrevious = previous
            previous = current
        }
        let power = previous * previous + beforePrevious * beforePrevious - coefficient * previous * beforePrevious
        return 2 * sqrt(max(0, power)) / Double(samples.count)
    }

    /// A take with only a mono microphone (440 Hz at 0.3).
    static func microphoneOnlyMovie(in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let queue = DispatchQueue(label: "macshot.tests.microphone-only")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30,
                                               recordSystemAudio: false, recordMicAudio: true)
        let pixels = try RecordingMediaFixture.pixels()
        for tick in 0..<60 {
            let time = CMTime(value: Int64(4_800_000 + tick * 1600), timescale: 48_000)
            let mic = try RecordingMediaFixture.audio(samples: 1600, pts: time, frequency: 440,
                                                      phaseSample: tick * 1600, amplitude: 0.3)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                if ProcessInfo.processInfo.systemUptime > deadline { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            queue.sync { writer.handleMicSample(mic) }
        }
        writer.requestStop(atSourceTime: CMTime(value: 3060, timescale: 30))
        try await writer.finish()
        return url
    }

    /// A 2 s QuickTime movie (64×64 H.264 at 30 fps) with one mono AAC track
    /// per tone at 0.3, each `seconds` long and marked enabled or not, the
    /// way a dual-language movie or an OBS recording marks its alternates.
    static func tonesMovie(in directory: URL, tracks: [(frequency: Double, seconds: Double, enabled: Bool)])
        async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings:
            VideoEncodingSettings.outputSettings(width: 64, height: 64, fps: 30, codec: .h264, quality: .high))
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        let layout = AudioChannelLayout(mChannelLayoutTag: kAudioChannelLayoutTag_Mono, mChannelBitmap: [],
                                        mNumberChannelDescriptions: 0, mChannelDescriptions: AudioChannelDescription())
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000,
            AVChannelLayoutKey: Data(bytes: [layout], count: MemoryLayout<AudioChannelLayout>.size),
        ]
        let inputs = tracks.map { track -> AVAssetWriterInput in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            input.marksOutputTrackAsEnabled = track.enabled
            writer.add(input)
            return input
        }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pixels = try RecordingMediaFixture.pixels()
        var finished = [Bool](repeating: false, count: tracks.count)
        for tick in 0..<60 { // one 30 fps frame and 1600 samples of 48 kHz audio per tick
            let time = CMTime(value: Int64(tick * 1600), timescale: 48_000)
            try await waitUntilReady(video, of: writer)
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: time))
            for (index, track) in tracks.enumerated() where !finished[index] {
                guard Double(tick) / 30 < track.seconds else {
                    // An input left open with nothing more to give holds up the others.
                    inputs[index].markAsFinished()
                    finished[index] = true
                    continue
                }
                let sample = try RecordingMediaFixture.audio(samples: 1600, pts: time, frequency: track.frequency,
                                                             phaseSample: tick * 1600, amplitude: 0.3)
                try await waitUntilReady(inputs[index], of: writer)
                XCTAssertTrue(inputs[index].append(sample))
            }
        }
        video.markAsFinished()
        for (index, input) in inputs.enumerated() where !finished[index] { input.markAsFinished() }
        writer.endSession(atSourceTime: CMTime(value: 2, timescale: 1))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
        return url
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput, of writer: AVAssetWriter) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}
