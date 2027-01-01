import XCTest

/// Where duplicates land, how far items move, and what a cut between two
/// points takes.
final class VideoItemPlacementTests: XCTestCase {

    private func gap(after end: Double, _ length: Double, _ taken: [(Double, Double)], duration: Double = 60) -> [Double]? {
        VideoItemPlacement.nextGap(after: end, length: length, taken: taken, duration: duration).map { [$0.0, $0.1] }
    }

    func testACopyFollowsTheOriginal() {
        XCTAssertEqual(gap(after: 13, 3, [(10, 13)]), [13, 16])
        XCTAssertEqual(gap(after: 13, 3, [(10, 13), (16, 20)]), [13, 16], "a gap that is just long enough")
    }

    func testACopyGoesToTheNextGapThatIsLongEnough() {
        XCTAssertEqual(gap(after: 13, 3, [(30, 32), (10, 13), (15, 20), (22, 25)]), [25, 28])
        XCTAssertEqual(gap(after: 13, 3, [(10, 13), (13, 20), (20, 21)]), [21, 24])
    }

    func testWithoutRoomBehindTheOriginalThereIsNoCopy() {
        XCTAssertNil(gap(after: 13, 3, [(10, 13), (15, 58)]))
        XCTAssertNil(gap(after: 58, 3, [(55, 58)]))
        XCTAssertEqual(gap(after: 57, 3, [(54, 57)]), [57, 60])
    }

    func testAnEarlierItemThatReachesPastTheOriginalIsInTheWayToo() {
        XCTAssertEqual(gap(after: 13, 3, [(5, 15), (10, 13)]), [15, 18])
    }

    func testRoundingDoesNotPushACopyAway() {
        let end = 0.1 + 0.2
        XCTAssertEqual(gap(after: end, 0.3, [(0, 0.3), (0.6, 2)])?.first, end)
        XCTAssertEqual(gap(after: end, 0.3, [(0, 0.3), (0.6, 2)])?.last, 0.6, "and never over its neighbour")
    }

    func testWhereItemsStackACopyOnlyNeedsTheRecording() {
        XCTAssertEqual([VideoItemPlacement.after(13, length: 3, duration: 60)].flatMap { [$0.0, $0.1] }, [13, 16])
        XCTAssertEqual([VideoItemPlacement.after(59, length: 3, duration: 60)].flatMap { [$0.0, $0.1] }, [57, 60])
        XCTAssertEqual([VideoItemPlacement.after(4, length: 80, duration: 60)].flatMap { [$0.0, $0.1] }, [0, 60])
    }

    // MARK: Moving

    private func room(_ delta: Double, _ range: (Double, Double), _ others: [(Double, Double)] = []) -> Double {
        VideoItemPlacement.room(for: delta, from: range, others: others, in: 0...60)
    }

    func testAnItemMovesUntilItMeetsAnother() {
        XCTAssertEqual(room(1, (10, 13), [(20, 22)]), 1)
        XCTAssertEqual(room(1, (10, 13), [(20, 22), (13.5, 15)]), 0.5)
        XCTAssertEqual(room(-1, (10, 13), [(5, 9.25), (0, 2)]), -0.75)
        XCTAssertEqual(room(1, (10, 13), [(13, 15)]), 0, "they touch already")
        XCTAssertEqual(room(-1, (10, 13), [(13, 15), (8, 10)]), 0)
    }

    func testAnItemStaysInTheRecording() {
        XCTAssertEqual(room(5, (56, 58)), 2)
        XCTAssertEqual(room(-5, (3, 58)), -3)
        XCTAssertEqual(room(5, (58, 61)), 0, "one that reaches out already doesn't jump")
    }

    // MARK: Cutting

    private func cut(_ a: Double, _ b: Double, over cuts: [(Double, Double)] = [], trim: ClosedRange<Double> = 0...60) -> [Double]? {
        VideoItemPlacement.cut(from: a, to: b, over: cuts, in: trim, shortest: 0.1).map { [$0.0, $0.1] }
    }

    func testACutGoesFromOnePointToTheOtherWhicheverCameFirst() {
        XCTAssertEqual(cut(10, 14), [10, 14])
        XCTAssertEqual(cut(14, 10), [10, 14])
    }

    func testACutStaysWithinTheTrim() {
        XCTAssertEqual(cut(2, 14, trim: 5...50), [5, 14])
        XCTAssertEqual(cut(40, 58, trim: 5...50), [40, 50])
        XCTAssertNil(cut(1, 4, trim: 5...50))
    }

    func testBetweenTwoPointsAtTheSamePlaceThereIsNothingToCut() {
        XCTAssertNil(cut(10, 10))
        XCTAssertNil(cut(10, 10.05))
        XCTAssertEqual(cut(10, 10.1), [10, 10.1])
    }

    func testCutsItTouchesBecomePartOfIt() {
        XCTAssertEqual(cut(10, 14, over: [(12, 13), (13.5, 16), (20, 21)]), [10, 16])
        XCTAssertEqual(cut(10, 14, over: [(8, 10), (14, 15)]), [8, 15])
        // The one at the end reaches the next, whatever their order.
        XCTAssertEqual(cut(10, 14, over: [(15, 18), (13, 15.5)]), [10, 18])
        XCTAssertEqual(cut(10, 14, over: [(9, 20)]), [9, 20], "there is nothing left to cut in there")
    }
}
