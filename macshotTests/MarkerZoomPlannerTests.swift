import XCTest

/// One zoom for every marked moment.
final class MarkerZoomPlannerTests: XCTestCase {

    private func plans(_ markers: [Double], kept: [(Double, Double)] = [(0, 60)], zooms: [(Double, Double)] = []) -> [[Double]] {
        MarkerZoomPlanner.plans(at: markers, kept: kept, zooms: zooms).map { [$0.start, $0.end, $0.marker].map { ($0 * 100).rounded() / 100 } }
    }

    func testEachMarkerGetsAZoomThatIsInWhenItsMomentComes() {
        XCTAssertEqual(plans([30, 10]), [[9.1, 13, 10], [29.1, 33, 30]])
        XCTAssertTrue(plans([]).isEmpty)
    }

    func testMomentsCloseTogetherShareOne() {
        XCTAssertEqual(plans([10, 12, 15.5, 30]), [[9.1, 18.5, 10], [29.1, 33, 30]])
        XCTAssertEqual(plans([10, 14]), [[9.1, 13, 10], [13.1, 17, 14]], "four seconds apart each has its own")
    }

    func testAMarkerThatHasAZoomGetsNoSecondOne() {
        XCTAssertEqual(plans([10, 30], zooms: [(9, 12)]), [[29.1, 33, 30]])
        let first = MarkerZoomPlanner.plans(at: [10, 12, 30], kept: [(0, 60)], zooms: [])
        XCTAssertTrue(plans([10, 12, 30], zooms: first.map { ($0.start, $0.end) }).isEmpty, "a second click adds nothing")
    }

    func testAZoomFitsBetweenItsNeighbours() {
        XCTAssertEqual(plans([10], zooms: [(5, 9.6), (11.5, 14)]), [[9.6, 11.5, 10]])
        XCTAssertTrue(plans([10], zooms: [(5, 9.6), (10.7, 14)]).isEmpty, "1.1 s show nothing")
    }

    func testAZoomNeverReachesAcrossACutOrAJoin() {
        XCTAssertEqual(plans([10, 21], kept: [(0, 11), (20.5, 60)]), [[9.1, 11, 10], [20.5, 24, 21]])
        XCTAssertEqual(plans([19.5, 20.5], kept: [(0, 20), (20, 60)]), [[18.6, 20, 19.5], [20, 23.5, 20.5]])
    }

    func testAMarkerTheEditDoesNotShowGetsNone() {
        XCTAssertTrue(plans([15, 60, 75], kept: [(0, 11), (20, 60)]).isEmpty)
    }

    func testAMarkerRightAtTheEdgeStillGetsAZoomOneCanSee() {
        XCTAssertEqual(plans([0], kept: [(0, 60)]), [[0, 3, 0]])
        XCTAssertEqual(plans([59.9], kept: [(0, 60)]), [[58.8, 60, 59.9]])
        XCTAssertEqual(plans([10], kept: [(9.9, 60)], zooms: [(10.2, 20)]), [], "no room at all")
    }

    func testWhatIsKeptEndsWhereATakeDoes() {
        func unbroken(_ kept: [(Double, Double)], _ joins: [Double]) -> [[Double]] {
            MarkerZoomPlanner.unbroken(kept, joins: joins).map { [$0.0, $0.1] }
        }
        XCTAssertEqual(unbroken([(0, 10), (12, 30)], []), [[0, 10], [12, 30]])
        XCTAssertEqual(unbroken([(0, 10), (12, 30)], [20, 5, 15, 11]), [[0, 5], [5, 10], [12, 15], [15, 20], [20, 30]])
        XCTAssertEqual(unbroken([(0, 10)], [0, 10]), [[0, 10]], "nothing empty at its ends")
        XCTAssertEqual(unbroken([], [5]), [])
    }
}
