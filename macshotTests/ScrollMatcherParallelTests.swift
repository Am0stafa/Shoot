import CoreGraphics
import XCTest

/// Shifts are scored on several cores. Nothing may depend on that: the scores
/// come back in the order asked for, so the first of two equal costs still wins.
@MainActor
final class ScrollMatcherParallelTests: XCTestCase {

    func testScoresKeepTheirOrderAndLeaveOutWhatCannotBeJudged() {
        let shifts = Array(-40...173)
        // Many equal costs, and every seventh shift can't be judged.
        let cost: @Sendable (Int) -> Float? = { $0 % 7 == 0 ? nil : Float(abs($0) % 5) }
        let alone = ScrollFrameMatcher.scoreShifts(shifts, workPerShift: 1_000_000, maximumBatches: 1, cost: cost)
        XCTAssertEqual(alone.map(\.shift), shifts.filter { $0 % 7 != 0 })
        for batches in [2, 3, 8, 500] {
            let together = ScrollFrameMatcher.scoreShifts(shifts, workPerShift: 1_000_000, maximumBatches: batches, cost: cost)
            XCTAssertEqual(together.map(\.shift), alone.map(\.shift), "\(batches) batches")
            XCTAssertEqual(together.map(\.cost), alone.map(\.cost), "\(batches) batches")
            XCTAssertEqual(together.min { $0.cost < $1.cost }?.shift, alone.min { $0.cost < $1.cost }?.shift)
        }
        XCTAssertTrue(ScrollFrameMatcher.scoreShifts([], workPerShift: 1_000_000, cost: cost).isEmpty)
    }
}
