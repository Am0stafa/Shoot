import XCTest

/// Loud mixes are turned down, never cut off.
final class PeakLimiterTests: XCTestCase {
    private static let rate = 48_000.0

    /// Runs interleaved samples through a limiter in blocks of the given
    /// sizes and returns them lined up with the input again.
    private func limit(_ input: [Float], channels: Int = 1, blocks: [Int] = [8_192]) -> [Float] {
        let limiter = PeakLimiter(channels: channels, sampleRate: Self.rate)
        var samples = input + [Float](repeating: 0, count: limiter.latency * channels)
        let frames = samples.count / channels
        samples.withUnsafeMutableBufferPointer { buffer in
            var at = 0, block = 0
            while at < frames {
                let count = min(blocks[block % blocks.count], frames - at)
                let left = buffer.baseAddress! + at * channels
                limiter.process(left, channels == 2 ? left + 1 : nil, stride: channels, frames: count)
                at += count
                block += 1
            }
        }
        return Array(samples.dropFirst(limiter.latency * channels))
    }

    private func tone(_ amplitude: Float, frequency: Double = 440, seconds: Double = 0.5) -> [Float] {
        (0..<Int(seconds * Self.rate)).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / Self.rate)) }
    }

    func testNothingChangesBelowTheCeiling() {
        let quiet = tone(0.95)
        XCTAssertEqual(limit(quiet), quiet, "bit for bit")
    }

    func testNoSampleComesOutAboveTheCeiling() {
        var random = SeededGenerator(seed: 3)
        // Noise with bursts far above full scale, single spikes included.
        var loud = (0..<96_000).map { _ in Float.random(in: -0.4...0.4, using: &random) }
        for _ in 0..<60 {
            let start = Int.random(in: 0..<95_000, using: &random)
            let gain = Float.random(in: 1...12, using: &random)
            for index in start..<min(96_000, start + Int.random(in: 1...900, using: &random)) { loud[index] *= gain }
        }
        let limited = limit(loud)
        XCTAssertGreaterThan(loud.map(abs).max() ?? 0, 2)
        XCTAssertLessThanOrEqual(limited.map(abs).max() ?? 9, PeakLimiter.ceiling * 1.000_01)
        XCTAssertEqual(limited.count, loud.count)
    }

    /// Cutting the tops off a 2x tone makes harmonics; turning it down doesn't.
    func testALoudToneStaysATone() {
        let loud = tone(2, frequency: 440, seconds: 1)
        let limited = limit(loud)
        // The middle: past the moment the level comes down.
        let middle = limited[12_000..<36_000].map(Double.init)
        let fundamental = AudioTones.goertzelAmplitude(middle, frequency: 440, sampleRate: Self.rate)
        let harmonic = AudioTones.goertzelAmplitude(middle, frequency: 1_320, sampleRate: Self.rate)
        XCTAssertEqual(fundamental, Double(PeakLimiter.ceiling), accuracy: 0.01)
        XCTAssertLessThan(harmonic, 0.002)
        let clipped = loud[12_000..<36_000].map { Double(max(-1, min(1, $0))) }
        XCTAssertGreaterThan(AudioTones.goertzelAmplitude(clipped, frequency: 1_320, sampleRate: Self.rate), 0.2,
                             "what clipping would have done")
    }

    func testTheLevelComesBackExactlyAfterAPeak() {
        var samples = tone(0.5, seconds: 2)
        samples[24_000] = 3
        let limited = limit(samples)
        XCTAssertEqual(Array(limited[..<23_000]), Array(samples[..<23_000]), "untouched well before the peak")
        XCTAssertEqual(limited[24_000], PeakLimiter.ceiling, accuracy: 0.000_1)
        XCTAssertEqual(Array(limited[95_000...]), Array(samples[95_000...]), "and untouched again after it")
    }

    func testBothChannelsAreTurnedDownTogether() {
        // A peak on the left only: the right keeps its place in the picture.
        var samples = [Float](repeating: 0.25, count: 48_000 * 2)
        for frame in 20_000..<20_400 { samples[frame * 2] = 1.932 }
        let limited = limit(samples, channels: 2)
        XCTAssertEqual(limited[20_200 * 2], PeakLimiter.ceiling, accuracy: 0.001)
        XCTAssertEqual(limited[20_200 * 2 + 1], 0.125, accuracy: 0.001)
    }

    func testBlockSizesMakeNoDifference() {
        var random = SeededGenerator(seed: 11)
        let loud = (0..<30_000).map { _ in Float.random(in: -1.4...1.4, using: &random) }
        let whole = limit(loud, blocks: [40_000])
        XCTAssertEqual(limit(loud, blocks: [1, 7, 512, 33]), whole)
    }
}
