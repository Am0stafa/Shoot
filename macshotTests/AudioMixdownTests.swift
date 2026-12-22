import AVFoundation
import XCTest

/// Exports add their sounds up themselves: AVFoundation's offline mixer hangs
/// now and then once one of several tracks changes speed.
@MainActor
final class AudioMixdownTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// A take with a cut, a double-speed stretch and a held frame.
    private static let edited = VideoSpeeds.pieces(
        keptRanges: VideoCuts.keptRanges(trimStart: 0, trimEnd: 2, cuts: [VideoCutSegment(startTime: 0.5, endTime: 0.75)]),
        speeds: [VideoSpeedSegment(startTime: 1, endTime: 1.5, speedFactor: 2)],
        freezes: [VideoFreezeSegment(atTime: 1.25, holdDuration: 0.5)])

    private func timeline(_ pieces: [VideoSpeeds.Piece], of source: URL) throws -> VideoCompositionBuilder.Result {
        try VideoCompositionBuilder.build(asset: AVURLAsset(url: source), pieces: pieces, includeAudio: true)
    }

    /// Interleaved stereo samples of a mix, and the time of the first one.
    nonisolated private static func read(_ tracks: [AVAssetTrack], of asset: AVAsset, range: CMTimeRange,
                                         mix: AVAudioMix? = nil) throws -> (samples: [Float], start: Double) {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let mixdown = try AudioMixdown(tracks: tracks, mix: mix, timeRange: range, reader: reader)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var samples: [Float] = [], start: Double?, next: CMTime?
        while let buffer = mixdown.copyNextSampleBuffer() {
            if let next { XCTAssertEqual(CMTimeCompare(next, buffer.presentationTimeStamp), 0, "the mix has no gaps") }
            next = CMTimeAdd(buffer.presentationTimeStamp, buffer.duration)
            start = start ?? buffer.presentationTimeStamp.seconds
            samples += try floats(buffer)
        }
        XCTAssertEqual(reader.status, .completed, "every output was read to its end")
        return (samples, start ?? -1)
    }

    nonisolated private static func floats(_ buffer: CMSampleBuffer) throws -> [Float] {
        let data = try XCTUnwrap(buffer.dataBuffer)
        var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
        let status = values.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        XCTAssertEqual(status, kCMBlockBufferNoErr)
        return values
    }

    private struct Job: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let tracks: [AVAssetTrack]
    }

    /// AVFoundation's own mixer hung in 1 of 40 of these reads, so 160 of
    /// them would catch it 49 times out of 50. Four run at a time.
    func testSeveralSoundsWithSpeedChangesNeverHang() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        for round in 0..<40 {
            let reads = try (0..<4).map { index -> XCTestExpectation in
                let built = try timeline(Self.edited, of: source)
                let job = Job(asset: built.composition, tracks: built.audioTracks)
                let range = CMTimeRange(start: .zero, duration: built.composition.duration)
                let read = expectation(description: "round \(round), read \(index)")
                Thread {
                    let mixed = try? Self.read(job.tracks, of: job.asset, range: range)
                    XCTAssertEqual(Double(mixed?.samples.count ?? 0) / 2, 2 * 48_000, accuracy: 480)
                    read.fulfill()
                }.start()
                return read
            }
            await fulfillment(of: reads, timeout: 20)
        }
    }

    func testTheMixIsTheSumOfItsSoundsAtTheirVolumes() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        let built = try timeline([.init(kind: .normal, srcStart: 0, srcEnd: 2, compositionDuration: 2)], of: source)
        XCTAssertEqual(built.audioTracks.count, 2)
        let range = CMTimeRange(start: CMTime(value: 14_401, timescale: 48_000), duration: CMTime(value: 50_000, timescale: 48_000))
        let mix = AVMutableAudioMix()
        let parameters = AVMutableAudioMixInputParameters(track: built.audioTracks[1])
        parameters.setVolume(0.5, at: .zero)
        mix.inputParameters = [parameters]
        let first = try Self.read([built.audioTracks[0]], of: built.composition, range: range)
        let second = try Self.read([built.audioTracks[1]], of: built.composition, range: range)
        let both = try Self.read(built.audioTracks, of: built.composition, range: range, mix: mix)
        XCTAssertEqual(both.start, 14_401.0 / 48_000, accuracy: 0.000001)
        XCTAssertEqual(both.samples.count, 100_000, "exactly the range, in stereo")
        XCTAssertGreaterThan(first.samples.map(abs).max() ?? 0, 0.2)
        XCTAssertGreaterThan(second.samples.map(abs).max() ?? 0, 0.2)
        let worst = zip(both.samples, zip(first.samples, second.samples)).map { abs($0 - $1.0 - 0.5 * $1.1) }.max() ?? 1
        XCTAssertLessThan(worst, 0.0005)
    }

    func testSoundsThatStartLateOrEndEarlyKeepTheirPlace() async throws {
        let asset = AVURLAsset(url: try await RecordingMediaFixture.mixedMovie(in: directory))
        let composition = AVMutableComposition()
        let audio = asset.tracks(withMediaType: .audio)
        func add(_ source: AVAssetTrack, from: Double, duration: Double, at time: Double) throws -> AVMutableCompositionTrack {
            let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            track.naturalTimeScale = 48_000
            try track.insertTimeRange(CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48_000),
                                                  duration: CMTime(seconds: duration, preferredTimescale: 48_000)),
                                      of: source, at: CMTime(seconds: time, preferredTimescale: 48_000))
            return track
        }
        let tracks = [try add(audio[0], from: 0.2, duration: 0.5, at: 0), try add(audio[1], from: 0.2, duration: 0.3, at: 1.2)]
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1))
        let mixed = try Self.read(tracks, of: composition, range: range)
        XCTAssertEqual(mixed.start, 0)
        XCTAssertEqual(Double(mixed.samples.count) / 96_000, 1.5, accuracy: 0.05, "the mix ends with its last sound")
        func level(_ from: Double, _ to: Double) -> Float { mixed.samples[Int(from * 48_000) * 2..<Int(to * 48_000) * 2].map(abs).max() ?? 0 }
        XCTAssertGreaterThan(level(0.05, 0.45), 0.2)
        XCTAssertLessThan(level(0.55, 1.15), 0.01)
        XCTAssertGreaterThan(level(1.25, 1.45), 0.2)
    }

    /// High quality goes through an export session, which hangs the same way
    /// when it mixes by itself.
    func testHighQualityGetsItsSoundsAsOneTrack() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        let mixes = directory.appendingPathComponent("mixes")
        try FileManager.default.createDirectory(at: mixes, withIntermediateDirectories: true)
        for round in 0..<12 {
            let built = try timeline(Self.edited, of: source)
            let composition = try VideoCompositionRendering.scaleComposition(
                track: built.videoTrack, renderSize: CGSize(width: 64, height: 64),
                duration: built.composition.duration, frameDuration: built.frameDuration)
            var timeline = VideoExportJob.Timeline(composition: built.composition, sounds: built.audioTracks, audioMix: nil,
                                                   videoComposition: composition, metadata: [])
            timeline.mixDirectory = mixes
            let output = directory.appendingPathComponent("high-\(round).mp4")
            nonisolated(unsafe) var steps: [Double] = []
            try await VideoExportJob(timeline: timeline).export(to: output) { steps.append($0) }
            let result = AVURLAsset(url: output)
            XCTAssertEqual(result.duration.seconds, 2, accuracy: 0.05)
            let tracks = result.tracks(withMediaType: .audio)
            XCTAssertEqual(tracks.count, 1)
            XCTAssertEqual(try tracks.first.map { try AudioTones.channels(of: $0) }, 2)
            let levels = try AudioTones.levels(in: result, frequencies: [440, 880], window: 6_000..<23_000)
            XCTAssertGreaterThan(levels[0][0], 0.15, "the microphone")
            XCTAssertGreaterThan(levels[0][1], 0.15, "the system audio")
            XCTAssertEqual(steps, steps.sorted(), "progress never goes back")
            XCTAssertEqual(steps.last, 1)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: mixes.path), [], "the mix is removed again")
        }
    }

    func testACancelledMixLeavesNothingBehind() async throws {
        let source = try await RecordingMediaFixture.mixedMovie(in: directory)
        let built = try timeline(Self.edited, of: source)
        let composition = try VideoCompositionRendering.scaleComposition(
            track: built.videoTrack, renderSize: CGSize(width: 64, height: 64),
            duration: built.composition.duration, frameDuration: built.frameDuration)
        let mixes = directory.appendingPathComponent("mixes")
        try FileManager.default.createDirectory(at: mixes, withIntermediateDirectories: true)
        var timeline = VideoExportJob.Timeline(composition: built.composition, sounds: built.audioTracks, audioMix: nil,
                                               videoComposition: composition, metadata: [])
        timeline.mixDirectory = mixes
        let output = directory.appendingPathComponent("cancelled.mp4")
        let job = VideoExportJob(timeline: timeline)
        let task = Task { try await job.export(to: output) }
        task.cancel()
        do { try await task.value; XCTFail("a cancelled export succeeded") }
        catch is CancellationError {} catch { XCTFail("unexpected error: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: mixes.path), [])
    }
}
