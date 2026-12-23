import CoreGraphics
import XCTest

/// #506: playback must never undo a scroll the user made on a zoomed-in
/// timeline. Ticks only page forward while following; explicit seeks reveal
/// once in either direction.
final class PlayheadFollowPolicyTests: XCTestCase {
    /// 1000 pt wide view scrolled to 2000…3000 on a long timeline.
    private let visible = CGRect(x: 2000, y: 0, width: 1000, height: 200)

    func testTickDoesNothingWhileNotFollowing() {
        // The user scrolled ahead; the playhead is far behind, left of the view.
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 300, previousX: 290, follows: false))
        // Or crossing the right edge: still the user's view.
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2970, previousX: 2950, follows: false))
    }

    func testTickNeverScrollsBackwardToAPlayheadLeftOfTheView() {
        // Following, but the playhead is behind the view (the old code jumped
        // back to it on the next frame).
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 1500, previousX: 1490, follows: true))
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 1500, previousX: nil, follows: true))
    }

    func testTickStaysWhileThePlayheadIsInView() {
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2500, previousX: 2490, follows: true))
        // Right up to the margin.
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2960, previousX: 2950, follows: true))
    }

    func testCrossingTheRightEdgePagesForwardByAboutEightyPercent() throws {
        let origin = try XCTUnwrap(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2961, previousX: 2959,
                                                                  follows: true))
        XCTAssertGreaterThan(origin, visible.minX)
        // The playhead lands a fifth of the way in from the left edge.
        XCTAssertEqual(2961 - origin, visible.width * (1 - PlayheadFollowPolicy.pageFraction), accuracy: 0.001)
        // So the view moved by roughly 80% of its width (less the margin).
        XCTAssertEqual(origin - visible.minX, visible.width * PlayheadFollowPolicy.pageFraction
                       - PlayheadFollowPolicy.edgeMargin + 1, accuracy: 0.001)
    }

    func testAPlayheadThatJumpedPastTheViewStillLandsInsideIt() throws {
        // A stalled main thread can skip several ticks.
        let origin = try XCTUnwrap(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 3400, previousX: 2900,
                                                                  follows: true))
        XCTAssertTrue((origin...(origin + visible.width)).contains(3400))
    }

    func testTickDoesNotPageWhenMovingBackward() {
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2980, previousX: 2990, follows: true))
    }

    func testTickPagesToAPlayheadAlreadyPastTheEdge() throws {
        // The window narrowed (or the playhead got there during a drag) while
        // following: it must not run off the view for the rest of the take.
        // At the end of the take the view can't move, which the view checks.
        let origin = try XCTUnwrap(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2975, previousX: 2970,
                                                                  follows: true))
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible.offsetBy(dx: origin - visible.minX, dy: 0),
                                                    playheadX: 2975))
    }

    func testFirstTickAfterFollowingStartsPagesWhenPastTheEdge() {
        XCTAssertNotNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2975, previousX: nil, follows: true))
    }

    func testExplicitSeekRevealsOnceInEitherDirection() throws {
        // Home / previous edit: behind the view.
        let back = try XCTUnwrap(PlayheadFollowPolicy.revealOrigin(visible: visible, playheadX: 400))
        XCTAssertLessThan(back, visible.minX)
        XCTAssertTrue((back...(back + visible.width)).contains(400))
        // End / next edit: ahead of the view.
        let ahead = try XCTUnwrap(PlayheadFollowPolicy.revealOrigin(visible: visible, playheadX: 5200))
        XCTAssertGreaterThan(ahead, visible.minX)
        XCTAssertTrue((ahead...(ahead + visible.width)).contains(5200))
        // Already in view: nothing moves.
        XCTAssertNil(PlayheadFollowPolicy.revealOrigin(visible: visible, playheadX: 2400))
    }

    func testRevealNearTheStartNeverGoesNegative() {
        XCTAssertEqual(PlayheadFollowPolicy.revealOrigin(visible: visible, playheadX: 14), 0)
    }

    func testInViewExcludesTheRightMargin() {
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 2000))
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 2960))
        XCTAssertFalse(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 2961))
        XCTAssertFalse(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 1999))
    }

    func testZoomKeysAnchorAtAVisiblePlayhead() {
        XCTAssertEqual(PlayheadFollowPolicy.zoomAnchor(visible: visible, playheadX: 2100), 2100)
        XCTAssertEqual(PlayheadFollowPolicy.zoomAnchor(visible: visible, playheadX: 2990), 2990)
    }

    func testZoomKeysAnchorAtTheMiddleOfTheViewWhenThePlayheadIsOffScreen() {
        // Scrolled to 2:30 with the playhead at 0:10: zooming around the
        // playhead's off-screen offset moved the view to neither of them.
        XCTAssertEqual(PlayheadFollowPolicy.zoomAnchor(visible: visible, playheadX: 300), visible.midX)
        XCTAssertEqual(PlayheadFollowPolicy.zoomAnchor(visible: visible, playheadX: 5200), visible.midX)
    }

    // MARK: Playing backwards (J)

    func testPlayingBackwardsPagesAtTheLeftEdge() throws {
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2040, previousX: 2050, follows: true, backwards: true))
        let origin = try XCTUnwrap(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2039, previousX: 2041, follows: true,
                                                                  backwards: true))
        // The playhead lands a fifth of the way in from the right edge.
        XCTAssertEqual(origin + visible.width - 2039, visible.width * (1 - PlayheadFollowPolicy.pageFraction), accuracy: 0.001)
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible.offsetBy(dx: origin - visible.minX, dy: 0), playheadX: 2039, backwards: true))
    }

    func testPlayingBackwardsNeverScrollsAheadNorWhileNotFollowing() {
        // Right of the view, or moving right after a seek: nothing to page to.
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 3500, previousX: 3510, follows: true, backwards: true))
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2030, previousX: 2020, follows: true, backwards: true))
        XCTAssertNil(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 2030, previousX: 2041, follows: false, backwards: true))
    }

    func testPlayingBackwardsStopsPagingAtTheBeginning() {
        let start = CGRect(x: 0, y: 0, width: 1000, height: 200)
        XCTAssertEqual(PlayheadFollowPolicy.newOrigin(visible: start, playheadX: 30, previousX: 32, follows: true, backwards: true), 0)
        XCTAssertEqual(PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: 500, previousX: 520, follows: true, backwards: true), 0)
    }

    func testBackwardsTheOtherMarginIsOutOfView() {
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 3000, backwards: true))
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 2040, backwards: true))
        XCTAssertFalse(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 2039, backwards: true))
        XCTAssertFalse(PlayheadFollowPolicy.isInView(visible: visible, playheadX: 3001, backwards: true))
    }
}
