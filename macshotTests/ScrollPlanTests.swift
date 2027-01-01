import CoreGraphics
import XCTest

/// Auto Scroll has to get to the end of a page whatever an app makes of its
/// wheel events, never outrun what can be placed, and stop when nothing works.
@MainActor
final class ScrollPlanTests: XCTestCase {

    /// A page that answers wheel events.
    private struct Page {
        var position = 0
        var end = 6000
        /// Pixels it moves for one point, and for one line.
        var perPoint = 2.0
        var perLine = 40.0
        /// A longer move than this can't be placed.
        var placeable = 480
        var placedAt = 0
        var sent: [Int] = []

        mutating func scroll(_ amount: Int, _ unit: AutoScrollPlan.Unit) {
            sent.append(amount)
            position = max(0, min(end, position + Int(Double(amount) * (unit == .points ? perPoint : perLine))))
        }

        /// Pixels moved since the last frame that was placed; nil when this one can't be.
        mutating func measure() -> Int? {
            let moved = position - placedAt
            guard abs(moved) <= placeable else { return nil }
            placedAt = position
            return moved
        }
    }

    /// Follows the plan until it stops. Fails when it doesn't.
    private func follow(_ plan: inout AutoScrollPlan, on page: inout Page, hidden: (Int) -> Bool = { _ in false },
                        file: StaticString = #filePath, line: UInt = #line) -> AutoScrollPlan.Stop? {
        for action in 0..<400 {
            switch plan.next() {
            case .stop(let reason): return reason
            case .lookAgain: break
            case .scroll(let amount, let unit): page.scroll(amount, unit)
            }
            plan.record(moved: hidden(action) ? nil : page.measure())
        }
        XCTFail("still going after 400 actions", file: file, line: line)
        return nil
    }

    func testReachesTheEndWithStepsThatCanBePlaced() {
        for speed in 1...4 {
            for perPoint in [1.0, 2.0, 5.0] {
                var page = Page(perPoint: perPoint), plan = AutoScrollPlan(speed: speed, area: 900, scale: 2, hasMoved: false)
                XCTAssertEqual(follow(&plan, on: &page), .endOfPage, "speed \(speed), \(perPoint) px a point")
                XCTAssertEqual(page.position, page.end)
                // Once measured, no step is longer than the speed asks for.
                let longest = page.sent.dropFirst(5).map { Double($0) * perPoint }.max() ?? 0
                XCTAssertLessThanOrEqual(longest, 900 * AutoScrollPlan.share(speed: speed) + perPoint, "speed \(speed), \(perPoint) px a point")
                XCTAssertGreaterThan(longest, 900 * AutoScrollPlan.share(speed: speed) * 0.8)
            }
        }
    }

    func testAPageThatOnlyKnowsWheelLinesIsScrolledByLines() {
        var page = Page(perPoint: 0), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        XCTAssertEqual(follow(&plan, on: &page), .endOfPage)
        XCTAssertEqual(page.position, page.end)
    }

    func testAPageThatNeverMovesIsGivenUpSoon() {
        var page = Page(perPoint: 0, perLine: 0), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        XCTAssertEqual(follow(&plan, on: &page), .cannotScroll)
        XCTAssertLessThanOrEqual(page.sent.count, 4)
    }

    /// A page glides to rest at its end, so its last two moves are short. It
    /// then loads more: the next step still has to be one that can be placed.
    func testShortMovesAtTheEndOfAPageDontMakeForAHugeStep() {
        var plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        var sent: [Int] = []
        for moved in [108, 162, 242, 270, 270, 12, 4, 0, 0] {
            guard case .scroll(let amount, .points) = plan.next() else { return XCTFail("stopped after \(sent)") }
            sent.append(amount)
            plan.record(moved: moved)
        }
        XCTAssertLessThanOrEqual(sent.max() ?? 0, 900 / 2 / 2, "\(sent)")
    }

    /// Something can hide where the page is for a moment. That costs a second
    /// look, not a step back.
    func testAPassingChangeOnlyCostsAnotherLook() {
        var page = Page(), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        XCTAssertEqual(follow(&plan, on: &page, hidden: { $0 % 5 == 2 }), .endOfPage)
        XCTAssertEqual(page.position, page.end)
        XCTAssertTrue(page.sent.allSatisfy { $0 > 0 }, "\(page.sent)")
    }

    func testAStepTooLongToPlaceIsTakenBackAndTriedShorter() {
        // Only a tenth of the area can be placed here: far less than the speed asks for.
        var page = Page(end: 2000, placeable: 100), plan = AutoScrollPlan(speed: 4, area: 900, scale: 2, hasMoved: false)
        let first = 900 * 0.12 / 2
        XCTAssertEqual(plan.next(), .scroll(amount: Int(first), unit: .points))
        page.scroll(Int(first), .points)
        plan.record(moved: page.measure())
        XCTAssertEqual(plan.next(), .lookAgain)
        plan.record(moved: page.measure())
        XCTAssertEqual(plan.next(), .scroll(amount: -Int(first), unit: .points))
        page.scroll(-Int(first), .points)
        XCTAssertEqual(page.position, 0)
        plan.record(moved: page.measure())
        guard case .scroll(let second, .points) = plan.next() else { return XCTFail("no second try") }
        XCTAssertLessThanOrEqual(second, Int(first) / 2)
    }

    /// A page that changed so much that nothing on it can be placed any more.
    func testAPageThatIsLostForGoodEndsTheRun() {
        var page = Page(), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        XCTAssertEqual(follow(&plan, on: &page, hidden: { $0 >= 6 }), .lostPage)
        XCTAssertLessThan(page.sent.count, 20)
    }

    /// The page can't be placed past one point, however short the steps. It is
    /// left where it was last placed, so the user can go on from there.
    func testAPlaceNoStepGetsPastEndsTheRunWhereItWasLastPlaced() {
        var page = Page(), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        var actions = 0, stop: AutoScrollPlan.Stop?
        while stop == nil, actions < 200 {
            actions += 1
            switch plan.next() {
            case .stop(let reason): stop = reason
            case .lookAgain: plan.record(moved: page.position > 1000 ? nil : page.measure())
            case .scroll(let amount, let unit):
                page.scroll(amount, unit)
                plan.record(moved: page.position > 1000 ? nil : page.measure())
            }
        }
        XCTAssertEqual(stop, .lostPage)
        XCTAssertEqual(page.position, page.placedAt)
        XCTAssertGreaterThan(page.position, 700)
    }

    /// Scrolled by hand before, and not moving now: that isn't the end of the
    /// page for sure, so the capture must not be finished for it.
    func testStandingStillIsOnlyTheEndOfAPageAutoScrollHasMoved() {
        var page = Page(position: 6000, placedAt: 6000), plan = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: false)
        XCTAssertEqual(follow(&plan, on: &page), .cannotScroll)
        var again = AutoScrollPlan(speed: 3, area: 900, scale: 2, hasMoved: true)
        XCTAssertEqual(follow(&again, on: &page), .endOfPage)
    }

    /// A header and a cookie banner leave less of the frame to scroll.
    func testStepsShrinkToThePartThatScrolls() {
        var page = Page(), plan = AutoScrollPlan(speed: 4, area: 900, scale: 2, hasMoved: false)
        plan.limitArea(to: 300)
        XCTAssertEqual(follow(&plan, on: &page), .endOfPage)
        XCTAssertLessThanOrEqual(page.sent.max() ?? 0, Int(300 * 0.4 / 2))
    }
}
