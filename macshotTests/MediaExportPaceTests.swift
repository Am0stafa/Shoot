import XCTest

final class MediaExportPaceTests: XCTestCase {
    /// Reports `speed` (share per second) five times a second.
    private func pace(frames: Int? = nil, _ parts: [(seconds: Double, speed: Double)]) -> MediaExportPace {
        var pace = MediaExportPace(frames: frames), time = 100.0, fraction = 0.0
        pace.record(0, at: time)
        for part in parts {
            for _ in 0..<Int((part.seconds * 5).rounded()) {
                time += 0.2
                fraction = min(1, fraction + part.speed * 0.2)
                pace.record(fraction, at: time)
            }
        }
        return pace
    }

    func testNothingIsSaidUntilThereIsSomethingToGoBy() {
        XCTAssertNil(MediaExportPace(frames: 100).secondsLeft)
        XCTAssertNil(pace([(1.8, 0.01)]).secondsLeft, "the queues are still filling")
        XCTAssertNotNil(pace([(2.2, 0.01)]).secondsLeft)
        XCTAssertNil(pace([(5, 0)]).secondsLeft, "an export that doesn't move has no end")
        XCTAssertNil(pace(frames: 100, [(5, 0)]).framesPerSecond)
    }

    func testASteadyExportCountsDown() throws {
        // 1% a second: after 10 s, 90 s are left.
        XCTAssertEqual(pace([(10, 0.01)]).secondsLeft, 120, "rounded up to whole minutes")
        XCTAssertEqual(pace([(50, 0.01)]).secondsLeft, 50)
        XCTAssertEqual(pace([(78, 0.01)]).secondsLeft, 25, "22 s, in steps of five")
        XCTAssertEqual(pace([(99, 0.01)]).secondsLeft, 5, "never zero while it runs")
        XCTAssertEqual(try XCTUnwrap(pace(frames: 6000, [(30, 0.01)]).framesPerSecond), 60, accuracy: 0.5)
        XCTAssertNil(pace([(30, 0.01)]).framesPerSecond, "nothing counts frames")
    }

    /// A part that is slower to draw, a zoom or a blur, sets the pace within
    /// seconds.
    func testItFollowsAChangeOfSpeed() throws {
        let slowed = pace([(20, 0.02), (9, 0.005)])
        // 55.5% are left at half a percent a second.
        XCTAssertEqual(try XCTUnwrap(slowed.secondsLeft), 120, accuracy: 1)
        let quicker = pace([(40, 0.005), (9, 0.04)])
        XCTAssertEqual(try XCTUnwrap(quicker.secondsLeft), 15, accuracy: 1)
    }

    /// The estimate wavers between two steps; the text must not.
    func testTheTimeLeftDoesNotJumpBackAndForth() {
        var pace = MediaExportPace(frames: nil), time = 0.0, fraction = 0.0, shown: [TimeInterval] = []
        pace.record(0, at: 0)
        for step in 0..<390 {
            time += 0.2
            // 1.25% a second, give or take a third.
            fraction += 0.0025 * (1 + 0.33 * sin(Double(step) * 1.7))
            pace.record(min(0.999, fraction), at: time)
            if let left = pace.secondsLeft, shown.last != left { shown.append(left) }
        }
        XCTAssertEqual(shown.last, 5)
        for (earlier, later) in zip(shown, shown.dropFirst()) { XCTAssertLessThan(later, earlier, "\(shown)") }
    }

    func testReportsThatMakeNoSenseAreIgnored() {
        var pace = pace([(10, 0.05)])
        let before = pace
        pace.record(.nan, at: 111)
        pace.record(0.9, at: 50)
        XCTAssertEqual(pace, before)
    }

    /// An export of hours keeps a handful of samples.
    func testItRemembersOnlyTheLastSeconds() {
        let long = pace([(7200, 0.0001)])
        let count = Mirror(reflecting: long).children.first { $0.label == "samples" }.map { Mirror(reflecting: $0.value).children.count }
        XCTAssertLessThanOrEqual(try XCTUnwrap(count), 40)
        XCTAssertEqual(long.secondsLeft, 2820, "28% at a hundredth of a percent a second is 2,800 s")
    }

    @MainActor func testTimeIsWrittenInTheUnitThatFits() {
        XCTAssertEqual(MediaExportPace.timeLeft(5), String(format: L("About %d s left"), 5))
        XCTAssertEqual(MediaExportPace.timeLeft(55), String(format: L("About %d s left"), 55))
        XCTAssertEqual(MediaExportPace.timeLeft(120), String(format: L("About %d min left"), 2))
        XCTAssertEqual(MediaExportPace.timeLeft(3600 + 300), String(format: L("About %d h %d min left"), 1, 5))
        XCTAssertEqual(MediaExportPace.rounded(56), 60)
        XCTAssertEqual(MediaExportPace.rounded(61), 120)
        XCTAssertEqual(MediaExportPace.rounded(0), 5)
        XCTAssertNil(MediaExportPace().text)
    }
}
