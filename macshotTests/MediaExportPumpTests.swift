import AVFoundation
import XCTest

/// The pump copies two tracks at once. A reader can hold one output back
/// until the other is drained, so a read that waits must never stop the other
/// track, Cancel or the watchdog.
final class MediaExportPumpTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// Calls `beforeRead` ahead of every sample, on the queue that reads.
    private final class GatedOutput: AVAssetReaderTrackOutput, @unchecked Sendable {
        nonisolated(unsafe) var beforeRead: () -> Void = {}
        nonisolated(unsafe) var afterRead: (CMSampleBuffer?) -> Void = { _ in }
        override func copyNextSampleBuffer() -> CMSampleBuffer? {
            beforeRead()
            let sample = super.copyNextSampleBuffer()
            afterRead(sample)
            return sample
        }
    }

    private struct Rig {
        let pump: MediaExportPump
        let video: GatedOutput
        let audio: GatedOutput
        let url: URL
    }

    private func rig() async throws -> Rig {
        let source = AVURLAsset(url: try await RecordingMediaFixture.mixedMovie(in: directory))
        let reader = try AVAssetReader(asset: source)
        let range = CMTimeRange(start: .zero, duration: source.duration)
        reader.timeRange = range
        let videoTrack = try XCTUnwrap(source.tracks(withMediaType: .video).first)
        let audioTrack = try XCTUnwrap(source.tracks(withMediaType: .audio).first)
        let video = GatedOutput(track: videoTrack, outputSettings: nil)
        let audio = GatedOutput(track: audioTrack, outputSettings: nil)
        reader.add(video)
        reader.add(audio)
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        func input(_ track: AVAssetTrack) throws -> AVAssetWriterInput {
            let format = try XCTUnwrap(track.formatDescriptions.first) as! CMFormatDescription
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: format)
            writer.add(input)
            return input
        }
        let tracks = [MediaExportPump.Track(output: video, input: try input(videoTrack), requiresSamples: true),
                      MediaExportPump.Track(output: audio, input: try input(audioTrack), requiresSamples: true)]
        return Rig(pump: MediaExportPump(reader: reader, writer: writer, tracks: tracks, timeRange: range),
                   video: video, audio: audio, url: url)
    }

    func testATrackThatWaitsForTheOtherDoesNotStopTheExport() async throws {
        let rig = try await rig()
        // The audio read returns only once half a second of video was read:
        // what an AVAssetReader does when one output's samples pile up.
        let videoAdvanced = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var signalled = false
        rig.video.afterRead = { sample in
            guard !signalled, let sample, sample.presentationTimeStamp.seconds >= 0.5 else { return }
            signalled = true
            videoAdvanced.signal()
        }
        nonisolated(unsafe) var waited = false
        rig.audio.beforeRead = {
            guard !waited else { return }
            waited = true
            _ = videoAdvanced.wait(timeout: .now() + 20)
        }
        let started = ProcessInfo.processInfo.systemUptime
        try await rig.pump.run()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 15, "the audio read waited out its limit")
        let written = AVURLAsset(url: rig.url)
        XCTAssertEqual(written.duration.seconds, 2, accuracy: 0.05)
        XCTAssertEqual(written.tracks(withMediaType: .audio).count, 1)
    }

    func testCancelReturnsWhileAReadHangs() async throws {
        let rig = try await rig()
        let hanging = expectation(description: "the audio read hangs")
        let release = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var entered = false
        rig.audio.beforeRead = {
            guard !entered else { return }
            entered = true
            hanging.fulfill()
            release.wait()
        }
        let run = Task { try await rig.pump.run() }
        await fulfillment(of: [hanging], timeout: 10)
        let cancelled = ProcessInfo.processInfo.systemUptime
        rig.pump.cancel()
        do {
            try await run.value
            XCTFail("a cancelled export must not succeed")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - cancelled, MediaExportPump.stuckReadLimit + 3)
        // The read may still come back; nothing may be written after that.
        release.signal()
        do {
            try await rig.pump.run()
            XCTFail("a finished pump keeps its result")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    /// AVFoundation can miss that an input takes more, and never ask again.
    func testAnExportGetsThroughWhenTheWriterNeverAsks() async throws {
        AVAssetWriterInput.neverAsksForTesting = true
        defer { AVAssetWriterInput.neverAsksForTesting = false }
        let rig = try await rig()
        let started = ProcessInfo.processInfo.systemUptime
        try await rig.pump.run()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 5)
        let written = AVURLAsset(url: rig.url)
        XCTAssertEqual(written.duration.seconds, 2, accuracy: 0.05)
        XCTAssertEqual(written.tracks(withMediaType: .audio).count, 1)
    }

    func testFinishingABigFileOnASlowDiskIsNotAStall() {
        XCTAssertEqual(MediaExportPump.finishLimit(duration: 5), MediaExportPump.stallLimit)
        // An hour of 1440p, 12 GB at high quality, on a disk that writes 20 MB/s.
        XCTAssertGreaterThan(MediaExportPump.finishLimit(duration: 3_600), 12_000 / 20)
    }

    func testCancelDuringNormalReadsIsPromptAndRemovesNothingElse() async throws {
        let rig = try await rig()
        let reading = expectation(description: "video is being read")
        nonisolated(unsafe) var seen = 0
        rig.video.beforeRead = {
            seen += 1
            if seen == 5 { reading.fulfill() }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let run = Task { try await rig.pump.run() }
        await fulfillment(of: [reading], timeout: 10)
        let cancelled = ProcessInfo.processInfo.systemUptime
        rig.pump.cancel()
        do {
            try await run.value
            XCTFail("a cancelled export must not succeed")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - cancelled, 2)
    }
}
