import XCTest

/// Finding speech in levels, and making room for it.
final class SpeechDetectorTests: XCTestCase {
    private let rate = SoundLevels.rate

    /// Levels of `seconds` with background noise around `noise`, and bursts.
    private func levels(_ seconds: Double, noise: (Double) -> Float = { _ in 0.002 },
                        bursts: [(from: Double, to: Double, level: Float)]) -> [Float] {
        var random = SeededGenerator(seed: 3)
        return (0..<Int(seconds * rate)).map { index in
            let time = Double(index) / rate
            let background = noise(time) * Float.random(in: 0.8...1.25, using: &random)
            guard let burst = bursts.first(where: { time >= $0.from && time < $0.to }) else { return background }
            // Syllables: loud and less loud, a few times a second.
            return max(background, burst.level * Float(0.6 + 0.4 * abs(sin(time * 13))))
        }
    }

    private func assertSpans(_ spans: [ClosedRange<Double>], _ expected: [ClosedRange<Double>], accuracy: Double = 0.05,
                             _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(spans.count, expected.count, "\(spans) \(message)", line: line)
        for (span, wanted) in zip(spans, expected) {
            XCTAssertEqual(span.lowerBound, wanted.lowerBound, accuracy: accuracy, message, line: line)
            XCTAssertEqual(span.upperBound, wanted.upperBound, accuracy: accuracy, message, line: line)
        }
    }

    func testSpeechStandsOutOfTheNoise() {
        // The same words, spoken quietly and loudly, over a quiet and a noisy room.
        for (noise, voice) in [(Float(0.000_5), Float(0.02)), (0.002, 0.1), (0.01, 0.12), (0.0, 0.3)] {
            let found = SpeechDetector.spans(in: levels(30, noise: { _ in noise },
                bursts: [(2, 4, voice), (4.2, 5, voice), (20, 21, voice)]))
            assertSpans(found, [2...5, 20...21], "noise \(noise)")
        }
    }

    func testClicksAndSilenceAreNoSpeech() {
        XCTAssertEqual(SpeechDetector.spans(in: levels(20, bursts: [(3, 3.06, 0.5), (7, 7.08, 0.4), (7.5, 7.56, 0.6)])), [])
        XCTAssertEqual(SpeechDetector.spans(in: levels(20, bursts: [])), [])
        XCTAssertEqual(SpeechDetector.spans(in: [Float](repeating: 0, count: 500)), [])
        XCTAssertEqual(SpeechDetector.spans(in: []), [])
        // Loud all the way: there is nothing it stands out of.
        XCTAssertEqual(SpeechDetector.spans(in: levels(30, noise: { _ in 0.2 }, bursts: [])), [])
    }

    /// A fan comes on halfway: it is no speech, and speech over it still is.
    func testTheThresholdFollowsTheRoom() {
        let found = SpeechDetector.spans(in: levels(120, noise: { $0 < 60 ? 0.001 : 0.015 },
            bursts: [(10, 12, 0.05), (100, 102, 0.2)]))
        XCTAssertTrue(found.contains { abs($0.lowerBound - 10) < 0.05 && abs($0.upperBound - 12) < 0.05 }, "\(found)")
        XCTAssertTrue(found.contains { abs($0.lowerBound - 100) < 0.05 && abs($0.upperBound - 102) < 0.05 }, "\(found)")
        // Until the floor has caught up the fan may count, for a few seconds.
        XCTAssertLessThan(found.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, 15, "\(found)")
    }

    func testSpansFollowTheEdit() {
        // Keeps 1...3, 5...7 at double speed, a second of hold at 7, 7...10.
        let map = VideoSoundPlacement.timeMap(of: [
            .init(kind: .normal, srcStart: 1, srcEnd: 3, compositionDuration: 2),
            .init(kind: .speed, srcStart: 5, srcEnd: 7, compositionDuration: 1),
            .init(kind: .freeze, srcStart: 7, srcEnd: 7, compositionDuration: 1),
            .init(kind: .normal, srcStart: 7, srcEnd: 10, compositionDuration: 3)])
        assertSpans(SpeechDetector.spans([0...0.5, 2...6, 6.5...8, 9.5...12], through: map),
                    [1...2, 2...2.5, 2.75...3, 4...5, 6.5...7], accuracy: 0.000_1)
    }

    func testMusicIsDownBeforeTheFirstWordAndTakesItsTimeToReturn() throws {
        XCTAssertNil(SpeechDetector.duckCurve(for: []))
        // The pause between the first two is too short to come back for.
        let curve = try XCTUnwrap(SpeechDetector.duckCurve(for: [8...9, 2...3, 4...5]))
        let expected: [(Double, Double)] = [(0, 0), (1.79, 0), (1.9, 0.5), (2, 1), (3.5, 1), (5, 1), (5.3, 0.5), (5.61, 0),
                                            (7.7, 0), (7.9, 0.5), (8, 1), (9, 1), (9.6, 0), (20, 0)]
        for (time, value) in expected { XCTAssertEqual(curve.value(after: time), value, accuracy: 0.001, "at \(time)") }
    }

    /// Music hardly ever stops, so nothing of it stands out. It is heard all
    /// the same.
    func testEverythingTheMacPlaysIsHeard() {
        let music = levels(60, noise: { (10..<50).contains($0) ? 0.2 : 0 }, bursts: [])
        XCTAssertEqual(SpeechDetector.spans(in: music).filter { $0.contains(30) }, [])
        for hasNoise in [false, true] {
            assertSpans(SpeechDetector.sounding(in: music, hasNoise: hasNoise), [10...50], accuracy: 0.05)
            // Without a quiet moment it is still music.
            assertSpans(SpeechDetector.sounding(in: levels(60, noise: { _ in 0.2 }, bursts: []), hasNoise: hasNoise), [0...60], accuracy: 0.05)
        }
        // A chime counts, however short, and what comes right after it belongs to it.
        assertSpans(SpeechDetector.sounding(in: levels(20, noise: { _ in 0 }, bursts: [(3, 3.06, 0.5), (3.3, 3.4, 0.1), (9, 9.04, 0.1)]), hasNoise: false),
                    [3...3.4, 9...9.04], accuracy: 0.05)
        XCTAssertEqual(SpeechDetector.sounding(in: [], hasNoise: false), [])
        XCTAssertEqual(SpeechDetector.sounding(in: [Float](repeating: 0, count: 500), hasNoise: true), [])
    }

    /// A microphone mixed into the track brings its noise along.
    func testNoiseUnderTheMacsSoundDoesNotCount() {
        let mixed = levels(60, noise: { (20..<40).contains($0) ? 0.2 : 0.01 }, bursts: [])
        assertSpans(SpeechDetector.sounding(in: mixed, hasNoise: true), [20...40], accuracy: 0.05)
        assertSpans(SpeechDetector.sounding(in: mixed, hasNoise: false), [0...60], accuracy: 0.05)
    }
}
