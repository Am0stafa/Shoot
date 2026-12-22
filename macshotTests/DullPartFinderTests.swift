import CoreGraphics
import XCTest

/// Where a recording is dull, from the pointer, clicks and keys it recorded.
final class DullPartFinderTests: XCTestCase {

    // MARK: A recording

    /// A 1000 × 500 pt area whose pointer rests at its middle except while it moves.
    private func recording(_ duration: Double, moving: [ClosedRange<Double>] = [], clicks: [Double] = [],
                           keys: [CursorRecording.Key] = [], parts: [CursorTelemetry.Part]? = nil) -> CursorRecording {
        var header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 1000, height: 500), pixelSize: CGSize(width: 2000, height: 1000),
                                            frameRate: 60, cursorHiddenInVideo: true, overlaysInTelemetry: true)
        header.parts = parts
        var recording = CursorRecording(header: header, events: [])
        recording.times = stride(from: 0, to: duration, by: 0.05).map { $0 }
        recording.xs = recording.times.map { time in
            let moved = moving.reduce(0) { $0 + min(max(0, time - $1.lowerBound), $1.upperBound - $1.lowerBound) }
            return Float(0.2 + moved * 0.05)
        }
        recording.ys = recording.times.map { _ in 0.5 }
        recording.clicks = clicks.map { .init(time: $0, upTime: $0 + 0.1, button: .left, position: CGPoint(x: 0.5, y: 0.5)) }
        recording.keys = keys
        return recording
    }

    private func key(_ time: Double, _ characters: String = "a", _ modifiers: UInt32 = 0) -> CursorRecording.Key {
        .init(time: time, keyCode: 0, modifiers: modifiers, characters: characters)
    }

    private func typed(from start: Double, to end: Double, every step: Double = 0.2, _ characters: String = "a") -> [CursorRecording.Key] {
        stride(from: start, through: end + 0.0001, by: step).map { key($0, characters) }
    }

    private func rounded(_ spans: [(Double, Double)]) -> [[Double]] {
        spans.map { [($0.0 * 100).rounded() / 100, ($0.1 * 100).rounded() / 100] }
    }

    private func idle(_ recording: CursorRecording, in trim: ClosedRange<Double>, busy: [(Double, Double)] = []) -> [[Double]] {
        rounded(DullPartFinder.idle(in: trim, busy: DullPartFinder.activity(in: recording) + busy, joins: DullPartFinder.joins(in: recording)))
    }

    // MARK: Idle

    func testWaitsBetweenActionsAreFoundWithRoomAroundThem() {
        let take = recording(40, moving: [2...4], clicks: [4.5, 20], keys: [key(30, "s", KeystrokeTimeline.commandMask)])
        // Each action keeps 0.3 s before it and 0.6 s after it.
        XCTAssertEqual(idle(take, in: 0...40), [[5.2, 19.7], [20.7, 29.7], [30.6, 40]])
    }

    func testAShortWaitIsPartOfTheRhythm() {
        let take = recording(20, clicks: [3, 6.5, 10, 13.5, 17])
        XCTAssertEqual(idle(take, in: 0...20), [], "2.5 s between one click and the next")
    }

    func testARestingHandIsNoMovement() {
        var take = recording(10)
        // A point and a half to the side and back.
        take.xs[101] = 0.2015
        take.xs[102] = 0.2015
        XCTAssertEqual(idle(take, in: 0...10), [[0, 10]])
    }

    func testOnlyTheTrimmedPartIsLookedAt() {
        let take = recording(40, clicks: [20])
        XCTAssertEqual(idle(take, in: 10...26), [[10, 19.7], [20.7, 26]])
        XCTAssertEqual(idle(take, in: 10...12), [])
    }

    func testWhatMustPlayAtItsOwnPaceSplitsAWait() {
        let take = recording(30)
        let speech = DullPartFinder.ranges(aroundSpeech: [10...12])
        XCTAssertEqual(idle(take, in: 0...30, busy: speech + [(20, 27.5)]), [[0, 9.7], [12.4, 20]], "2.5 s at the end are too short")
        XCTAssertEqual(idle(take, in: 0...30, busy: [(-5, 40)]), [])
    }

    func testNothingReachesFromOneJoinedTakeIntoTheNext() {
        let take = recording(20, parts: [.init(start: 0, cursorHiddenInVideo: true, overlaysInTelemetry: true),
                                             .init(start: 8, cursorHiddenInVideo: true, overlaysInTelemetry: true),
                                             .init(start: 10, cursorHiddenInVideo: true, overlaysInTelemetry: true)])
        XCTAssertEqual(idle(take, in: 0...20), [[0, 8], [10, 20]], "the take between them is too short")
    }

    func testAPointerThatIsElsewhereInTheNextTakeDidNotMoveThere() {
        var take = recording(20, parts: [.init(start: 0, cursorHiddenInVideo: true, overlaysInTelemetry: true),
                                             .init(start: 10, cursorHiddenInVideo: true, overlaysInTelemetry: true)])
        for i in take.times.indices where take.times[i] >= 9.999 { take.xs[i] = 0.9 }
        XCTAssertEqual(idle(take, in: 0...20), [[0, 10], [10, 20]])
    }

    func testATakeWithoutPointerDataIsIdleWhereNothingElseSaysOtherwise() {
        XCTAssertEqual(rounded(DullPartFinder.idle(in: 0...12, busy: [(4, 5)])), [[0, 4], [5, 12]])
    }

    // MARK: Typing

    func testTypingIsFoundFromTheFirstPressesToTheLast() {
        let take = recording(30, keys: typed(from: 5, to: 12))
        XCTAssertEqual(rounded(DullPartFinder.typing(in: take)), [[5.4, 12]])
    }

    func testTypingWithoutItsTextCountsToo() {
        // What a Shortcuts Only take keeps of a press: when it was.
        let take = recording(30, keys: typed(from: 5, to: 12, ""))
        XCTAssertEqual(rounded(DullPartFinder.typing(in: take)), [[5.4, 12]])
    }

    func testAWordOrTwoIsNotWorthIt() {
        XCTAssertTrue(DullPartFinder.typing(in: recording(30, keys: typed(from: 5, to: 7))).isEmpty)
        let slow = recording(30, keys: typed(from: 5, to: 12, every: 1.4))
        XCTAssertEqual(DullPartFinder.typing(in: slow).count, 1, "slow, but typing")
        XCTAssertTrue(DullPartFinder.typing(in: recording(30, keys: typed(from: 5, to: 9.5, every: 1.4))).isEmpty, "four presses")
    }

    func testAPauseToThinkEndsARun() {
        let take = recording(30, keys: typed(from: 5, to: 9) + typed(from: 11, to: 15))
        XCTAssertEqual(rounded(DullPartFinder.typing(in: take)), [[5.4, 9], [11.4, 15]])
    }

    func testAClickOrACombinationWhileTypingPlaysAtItsOwnPace() {
        let take = recording(40, clicks: [9], keys: typed(from: 5, to: 13) + [key(20.1, "s", KeystrokeTimeline.commandMask)] + typed(from: 17, to: 24))
        XCTAssertEqual(rounded(DullPartFinder.typing(in: take)), [[5.4, 8.7], [9.7, 13], [17.4, 19.8], [20.7, 24]])
    }

    func testMovingThroughAPresentationIsNotTyping() {
        XCTAssertTrue(DullPartFinder.typing(in: recording(30, keys: typed(from: 5, to: 15, "→"))).isEmpty)
        let corrected = typed(from: 5, to: 8) + typed(from: 8.2, to: 9, "⌫") + [key(9.2, "↩")] + typed(from: 9.4, to: 12)
        XCTAssertEqual(rounded(DullPartFinder.typing(in: recording(30, keys: corrected))), [[5.4, 12]], "but correcting oneself is")
    }

    func testTypingOnBothSidesOfAJoinIsTwoRuns() {
        let take = recording(20, keys: typed(from: 3, to: 13), parts: [.init(start: 0, cursorHiddenInVideo: true, overlaysInTelemetry: true),
                                                                           .init(start: 8.1, cursorHiddenInVideo: true, overlaysInTelemetry: true)])
        XCTAssertEqual(rounded(DullPartFinder.typing(in: take)), [[3.4, 8], [8.6, 13]])
    }

    // MARK: What is left

    func testAnHourOfActionsIsWalkedOnce() {
        let busy = (0..<36_000).map { (Double($0) * 0.1, Double($0) * 0.1 + 0.05) }
        let spans = (0..<900).map { (Double($0) * 4, Double($0) * 4 + 3.5) }
        measure { XCTAssertTrue(DullPartFinder.free(of: busy, in: spans, shortest: 1).isEmpty) }
    }

    func testWhatIsLeftMatchesTheObviousWay() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let busy = (0..<Int.random(in: 0...8, using: &generator)).map { _ -> (Double, Double) in
                let start = Double.random(in: -5...55, using: &generator)
                return (start, start + Double.random(in: 0.01...12, using: &generator))
            }
            var spans: [(Double, Double)] = [], cursor = 0.0
            while cursor < 50 {
                let start = cursor + Double.random(in: 0...6, using: &generator), end = start + Double.random(in: 0.5...20, using: &generator)
                spans.append((start, end))
                cursor = end
            }
            let left = DullPartFinder.free(of: busy, in: spans.shuffled(using: &generator), shortest: 0)
            for tick in 0..<600 {
                let time = Double(tick) / 10 + 0.05
                let expected = spans.contains { $0.0 < time && time < $0.1 } && !busy.contains { $0.0 < time && time < $0.1 }
                XCTAssertEqual(left.contains { $0.0 < time && time < $0.1 }, expected, "\(time) of \(spans) without \(busy)")
            }
        }
    }
}
