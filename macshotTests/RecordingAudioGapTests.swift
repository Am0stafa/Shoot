import AVFoundation
import XCTest

/// AVFoundation writes a track's sound end to end, whatever the times of its
/// buffers say. Sources leave stretches out: system audio while nothing plays,
/// a microphone that drops out, a clock that runs slow. What comes after has
/// to stay where it was heard.
final class RecordingAudioGapTests: XCTestCase {
    private var directory: URL!
    private let queue = DispatchQueue(label: "macshot.tests.gaps")
    private let rate = 48_000

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// One take. Every time is in seconds from its start.
    private struct Take {
        var length = 0.0
        /// Where each source delivers buffers; nil for a source that is off.
        var system: [ClosedRange<Double>]?, microphone: [ClosedRange<Double>]?
        /// How much faster than its samples the microphone's clock advances.
        var microphoneStretch = 1.0
        var stopsAt: Double?
    }

    /// Buffers of 20 ms, frames twice a second.
    @discardableResult
    private func record(_ take: Take) async throws -> (url: URL, warning: Error?) {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30,
                                               recordSystemAudio: take.system != nil, recordMicAudio: take.microphone != nil)
        let pixels = try RecordingMediaFixture.pixels()
        func sounds(_ stretches: [ClosedRange<Double>]?, at time: Double) -> Bool {
            stretches?.contains { time >= $0.lowerBound - 1e-6 && time < $0.upperBound - 1e-6 } ?? false
        }
        for tick in 0..<Int((take.length * 50).rounded()) {
            let seconds = Double(tick) / 50, time = CMTime(value: Int64(100 * rate + tick * 960), timescale: CMTimeScale(rate))
            if tick % 25 == 0 {
                let deadline = ProcessInfo.processInfo.systemUptime + 20
                while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
                // A take is far ahead of a busy Mac's encoder here: never
                // more than its queue holds.
                while queue.sync(execute: { writer.maintainForTesting() }) > 2 {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
            }
            if sounds(take.microphone, at: seconds) {
                let late = CMTime(seconds: 100 + seconds * take.microphoneStretch, preferredTimescale: 1_000_000_000)
                let sample = try RecordingMediaFixture.audio(samples: 960, pts: late, phaseSample: tick * 960, amplitude: 0.5)
                queue.sync { writer.handleMicSample(sample) }
            }
            if sounds(take.system, at: seconds) {
                let sample = try RecordingMediaFixture.audio(samples: 960, pts: time, frequency: 880, phaseSample: tick * 960,
                                                             amplitude: 0.5, rightFrequency: 880)
                queue.sync { writer.handleSystemAudioSample(sample) }
            }
        }
        writer.requestStop(atSourceTime: CMTime(seconds: 100 + (take.stopsAt ?? take.length), preferredTimescale: 48_000))
        let finished = try await writer.finish()
        return (url, finished.warning)
    }

    /// The stretches of a track that are at least half as loud as the tones,
    /// joined over the zero crossings.
    private func loudStretches(of url: URL, microphone: Bool = false) throws -> [ClosedRange<Double>] {
        let asset = AVURLAsset(url: url)
        let tracks = asset.tracks(withMediaType: .audio)
        let track = try XCTUnwrap(microphone ? tracks.first : tracks.last)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var stretches: [(start: Double, end: Double)] = []
        while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
            var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
            let status = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            XCTAssertEqual(status, noErr)
            let start = sample.presentationTimeStamp.seconds
            for (index, value) in values.enumerated() where abs(value) > 0.25 {
                let time = start + Double(index) / Double(rate)
                if let last = stretches.last, time - last.end < 0.01 {
                    stretches[stretches.count - 1].end = time
                } else {
                    stretches.append((time, time))
                }
            }
        }
        XCTAssertEqual(reader.status, .completed, "\(String(describing: reader.error))")
        return stretches.map { $0.start...$0.end }
    }

    private func assertHeard(_ expected: [ClosedRange<Double>], in url: URL, microphone: Bool = false, accuracy: Double = 0.003,
                             _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let heard = try loudStretches(of: url, microphone: microphone)
        guard heard.count == expected.count else { return XCTFail("\(name): heard \(heard), not \(expected)", file: file, line: line) }
        for (actual, expected) in zip(heard, expected) {
            XCTAssertEqual(actual.lowerBound, expected.lowerBound, accuracy: accuracy, name, file: file, line: line)
            XCTAssertEqual(actual.upperBound, expected.upperBound, accuracy: accuracy, name, file: file, line: line)
        }
    }

    func testSystemAudioKeepsItsPlaceAfterAQuietInterval() async throws {
        for (quiet, microphone) in [(0.06, false), (0.5, false), (0.5, true), (5, false), (5, true)] {
            let sounds = [0...1, (1 + quiet)...(2 + quiet)], length = 2 + quiet
            let take = try await record(Take(length: length, system: sounds, microphone: microphone ? [0...length] : nil))
            let name = "quiet for \(quiet) s, microphone \(microphone)"
            XCTAssertNil(take.warning, name)
            try assertHeard(sounds, in: take.url, name)
            if microphone { try assertHeard([0...length], in: take.url, microphone: true, name) }
        }
    }

    /// The first sound of a take always kept its place. The later ones must
    /// too.
    func testSystemAudioThatStartsLateAndPausesKeepsItsPlace() async throws {
        let sounds = [0.8...1.4, 2...2.4, 5.2...5.8]
        try assertHeard(sounds, in: try await record(Take(length: 6, system: sounds)).url, "three sounds")
    }

    func testAStretchTheMicrophoneLeftOutStaysQuiet() async throws {
        let sounds = [0...1, 1.3...2, 4.5...5]
        for system in [nil, [0...5.0]] {
            let take = try await record(Take(length: 5, system: system, microphone: sounds))
            try assertHeard(sounds, in: take.url, microphone: true, "system audio \(system != nil)")
        }
    }

    /// The interval ends just before the take does: its silence and the sound
    /// after it are still written while the movie is finished.
    func testASoundRightBeforeTheEndKeepsItsPlace() async throws {
        let sounds = [0...0.5, 2.4...2.44]
        let take = try await record(Take(length: 2.44, system: sounds))
        let heard = try loudStretches(of: take.url)
        XCTAssertEqual(heard.count, 2)
        XCTAssertEqual(try XCTUnwrap(heard.last).lowerBound, 2.4, accuracy: 0.003)
    }

    /// Longer than the queue of waiting sound could hold.
    func testNothingIsLostAfterALongQuietInterval() async throws {
        let sounds = [0...1, 121...126.0]
        for microphone in [false, true] {
            let result = try await record(Take(length: 126, system: microphone ? nil : sounds, microphone: microphone ? sounds : nil))
            XCTAssertNil(result.warning)
            try assertHeard(sounds, in: result.url, microphone: microphone, "microphone \(microphone)")
        }
    }

    /// Without a sound there is nothing to keep in place.
    func testASystemThatNeverMadeASoundGetsNoTrack() async throws {
        let take = try await record(Take(length: 6, system: []))
        XCTAssertEqual(AVURLAsset(url: take.url).tracks(withMediaType: .audio).count, 0)
    }

    /// The device's clock is not the Mac's. AVFoundation closes the gaps of a
    /// slow one, a fraction of a sample each: at the end of a long take the
    /// voice was ahead of the picture.
    func testAMicrophoneWithASlowOrFastClockStaysInStep() async throws {
        for stretch in [1.001, 1, 0.999] {
            var take = Take(length: 30, microphone: [0...30])
            take.microphoneStretch = stretch
            take.stopsAt = 31
            let result = try await record(take)
            let end = try XCTUnwrap(AVURLAsset(url: result.url).tracks(withMediaType: .audio).first).timeRange.end.seconds
            XCTAssertEqual(end, 30 * stretch, accuracy: 0.006, "a clock \(stretch) as fast")
            let heard = try loudStretches(of: result.url, microphone: true)
            XCTAssertEqual(heard.count, 1, "no holes: \(heard)")
        }
    }
}
