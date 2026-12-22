import XCTest

/// Where a duplicate lands.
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
}
