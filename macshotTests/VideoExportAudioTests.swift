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
        let duration = asset.duration.seconds
        let processed = try VideoCompositionBuilder.build(asset: asset,
            pieces: [.init(kind: .normal, srcStart: 0, srcEnd: duration, compositionDuration: duration)],
            includeAudio: includeAudio)
        let composition = try VideoCompositionRendering.scaleComposition(track: processed.videoTrack,
            renderSize: CGSize(width: 64, height: 64), duration: processed.composition.duration,
            frameDuration: processed.frameDuration)
        return (processed, composition)
    }

    /// Settings the editor passes for each quality (nil = High's preset).
    private func videoSettings(_ quality: VideoQuality) -> [String: Any]? {
        quality == .high ? nil
            : VideoEncodingSettings.outputSettings(width: 64, height: 64, fps: 30, codec: .h264, quality: quality)
    }

    private func export(_ source: URL, quality: VideoQuality, includeAudio: Bool = true) async throws -> AVURLAsset {
        let (processed, composition) = try prepared(source, includeAudio: includeAudio)
        let job = try VideoEditorExporter.mp4Job(processed: processed, composition: composition,
            videoSettings: videoSettings(quality), frameDuration: processed.frameDuration, sourceLease: nil,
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
                                                   originalSize: original, project: project, drawsOverSource: false,
                                                   audioTrackCount: audioTracks)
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
}

/// Decodes an export's audio and measures pure tones (Goertzel), so a test
/// can tell which source landed in which channel.
enum AudioTones {
    static func channels(of track: AVAssetTrack) throws -> UInt32 {
        let format = try XCTUnwrap((track.formatDescriptions as? [CMAudioFormatDescription])?.first)
        return try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee.mChannelsPerFrame
    }

    /// Amplitude of each frequency in each channel of the asset's first audio
    /// track, over 0.25-0.75 s (clear of encoder priming at the start).
    static func levels(in asset: AVAsset, frequencies: [Double]) throws -> [[Double]] {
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
        let window = 12_000..<36_000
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
}
