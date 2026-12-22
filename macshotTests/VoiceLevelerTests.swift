import XCTest

/// How a voice's volume is evened out.
final class VoiceLevelerTests: XCTestCase {
    private let rate = SoundLevels.rate

    /// Levels of phrases (span, level) over noise.
    private func levels(_ phrases: [(ClosedRange<Double>, Float)], noise: Float = 0.001, seconds: Double) -> [Float] {
        (0..<Int(seconds * rate)).map { index in
            phrases.first { $0.0.contains(Double(index) / rate) }?.1 ?? noise
        }
    }

    func testEachPhraseComesToTheTarget() {
        let phrases: [(ClosedRange<Double>, Float)] = [(2...6, 0.02), (10...14, 0.4), (18...22, 0.11)]
        let curve = VoiceLeveler.curve(for: levels(phrases, seconds: 25), speech: phrases.map(\.0), quietsPauses: false)
        for (span, level) in phrases {
            let middle = (span.lowerBound + span.upperBound) / 2
            XCTAssertEqual(curve.value(after: middle) * Double(level), VoiceLeveler.target, accuracy: 0.01, "at \(middle)")
        }
        // Nothing jumps: at most 6 dB within a tenth of a second.
        for time in stride(from: 0.0, to: 24.9, by: 0.05) {
            let ratio = curve.value(after: time + 0.1) / curve.value(after: time)
            XCTAssertTrue((0.5...2).contains(ratio), "at \(time): \(ratio)")
        }
    }

    func testWhatIsBarelyThereIsNotBlownUp() {
        let curve = VoiceLeveler.curve(for: levels([(1...3, 0.006)], seconds: 5), speech: [1...3], quietsPauses: false)
        XCTAssertEqual(curve.value(after: 2), VoiceLeveler.range.upperBound)
    }

    func testPausesAreTurnedDownAndWordsStayWhole() {
        let speech = [2.0...4.0, 6.0...8.0]
        let curve = VoiceLeveler.curve(for: levels(speech.map { ($0, 0.11) }, seconds: 10), speech: speech, quietsPauses: true)
        XCTAssertEqual(curve.value(after: 1), VoiceLeveler.pauseGain, accuracy: 0.03)
        XCTAssertEqual(curve.value(after: 5), VoiceLeveler.pauseGain, accuracy: 0.03)
        for time in [1.93, 2, 3, 4, 4.1] { XCTAssertEqual(curve.value(after: time), 1, accuracy: 0.05, "at \(time)") }
    }

    func testWithoutAVoiceNothingChanges() {
        XCTAssertEqual(VoiceLeveler.curve(for: levels([], seconds: 5), speech: [], quietsPauses: true), .constant(1))
        XCTAssertEqual(VoiceLeveler.curve(for: [], speech: [], quietsPauses: true), .constant(1))
    }
}
