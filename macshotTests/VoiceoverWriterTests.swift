import AVFoundation
import XCTest

/// The file a voice-over is written into while it is spoken.
final class VoiceoverWriterTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("voiceover.caf") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// Samples as the microphone sends them, starting at a host time.
    private func buffer(_ samples: [Float], at time: Double) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AudioMixdown.format(channels: 1))
        return try XCTUnwrap(AudioMixdown.buffer(of: samples, channels: 1, format: format, at: CMTime(seconds: time, preferredTimescale: 1_000_000_000)))
    }

    private func append(_ samples: [Float], at time: Double, to writer: VoiceoverWriter) throws {
        let buffer = try buffer(samples, at: time)
        writer.queue.sync { writer.append(buffer) }
    }

    private func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else { return [] }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    func testOnlyWhatIsSaidAfterItBeganIsKept() throws {
        let writer = try VoiceoverWriter(url: url)
        try append([Float](repeating: 0.9, count: 480), at: 100, to: writer)
        XCTAssertEqual(writer.status().peak, 0.9, "the level moves before that")
        writer.begin(at: 100.015)
        try append([Float](repeating: 0.5, count: 480), at: 100.01, to: writer)
        try append([Float](repeating: 0.25, count: 480), at: 100.02, to: writer)
        writer.finish()
        try append([Float](repeating: 0.7, count: 480), at: 100.03, to: writer)
        let status = writer.status()
        XCTAssertEqual(try XCTUnwrap(status.fileStart), 100.01, accuracy: 1e-6)
        XCTAssertEqual(status.length, 0.02, accuracy: 1e-6)
        let samples = try read(url)
        XCTAssertEqual(samples.count, 960)
        XCTAssertEqual(samples[100], 0.5, accuracy: 0.001)
        XCTAssertEqual(samples[900], 0.25, accuracy: 0.001)
    }

    func testAFileThatIsStillBeingWrittenCanBeRead() throws {
        let writer = try VoiceoverWriter(url: url)
        writer.begin(at: 10)
        for index in 0..<200 { try append([Float](repeating: Float(index % 10) / 10, count: 480), at: 10 + Double(index) / 100, to: writer) }
        // What a crash leaves behind.
        let copy = directory.appendingPathComponent("copy.caf")
        try FileManager.default.copyItem(at: url, to: copy)
        let samples = try read(copy)
        XCTAssertEqual(samples.count, 96_000)
        XCTAssertEqual(samples[95_900], 0.9, accuracy: 0.001)
        let asset = AVURLAsset(url: copy)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).first?.timeRange.duration.seconds ?? 0, 2, accuracy: 0.001)
        writer.finish()
    }

    func testGapsBecomeSilenceAndOverlapsAreDropped() throws {
        let writer = try VoiceoverWriter(url: url)
        writer.begin(at: 10)
        try append([Float](repeating: 0.5, count: 4_800), at: 10, to: writer)
        // A tenth of a second is missing, then 50 ms come twice.
        try append([Float](repeating: 0.6, count: 4_800), at: 10.2, to: writer)
        try append([Float](repeating: 0.7, count: 4_800), at: 10.25, to: writer)
        // Timestamps that jitter mean nothing.
        try append([Float](repeating: 0.8, count: 4_800), at: 10.355, to: writer)
        writer.finish()
        let samples = try read(url)
        XCTAssertEqual(samples.count, 21_600)
        for (index, value) in [(2_400, 0.5), (7_200, 0), (12_000, 0.6), (15_600, 0.7), (18_000, 0.8)] as [(Int, Float)] {
            XCTAssertEqual(samples[index], value, accuracy: 0.001, "at \(index)")
        }
    }

    func testAMicrophoneThatStartsLateLeavesSilence() throws {
        let writer = try VoiceoverWriter(url: url)
        writer.begin(at: 10)
        try append([Float](repeating: 0.5, count: 4_800), at: 10.5, to: writer)
        writer.finish()
        XCTAssertEqual(writer.status().fileStart, 10)
        let samples = try read(url)
        XCTAssertEqual(samples.firstIndex { $0 > 0.1 }, 24_000)
    }

    func testADeadMicrophoneIsNoticed() throws {
        let writer = try VoiceoverWriter(url: url)
        XCTAssertNil(writer.status().lastArrival)
        try append([Float](repeating: 0, count: 480), at: 1, to: writer)
        XCTAssertNotNil(writer.status().lastArrival)
        XCTAssertFalse(writer.status().hasSignal)
        try append([Float](repeating: 0.000_1, count: 480), at: 1.01, to: writer)
        XCTAssertTrue(writer.status().hasSignal, "the noise of a quiet room")
    }

    func testOddSamplesDoNoHarm() throws {
        let writer = try VoiceoverWriter(url: url)
        writer.begin(at: 0)
        try append([.nan, .infinity, -.infinity, 3, -3], at: 5, to: writer)
        writer.finish()
        for sample in try read(url) { XCTAssertTrue((-1...1).contains(sample)) }
        writer.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
