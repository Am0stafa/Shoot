import XCTest

/// Failures and notices share one toast. A notice (a link ignored, a shortcut
/// refused) must never replace a failure the user can't otherwise see, such as
/// a capture that wasn't saved.
final class FailureToastQueueTests: XCTestCase {

    func testANoticeWaitsWhileAFailureShowsAndGoesUpAfterIt() {
        var queue = FailureToastQueue()
        queue.postFailure()
        XCTAssertNil(queue.postNotice { "links are off" }, "a notice must not cover a failure")
        XCTAssertEqual(queue.showing, .failure)
        XCTAssertEqual(queue.waitingCount, 1)

        XCTAssertEqual(queue.toastDidGoAway(), "links are off")
        XCTAssertEqual(queue.showing, .notice)
        XCTAssertNil(queue.toastDidGoAway())
        XCTAssertNil(queue.showing)
    }

    func testANoticeGoesUpAtOnceWhenNothingShows() {
        var queue = FailureToastQueue()
        XCTAssertEqual(queue.postNotice { "shortcut refused" }, "shortcut refused")
        XCTAssertEqual(queue.showing, .notice)
    }

    func testAFailureReplacesANoticeThatThenComesBack() {
        var queue = FailureToastQueue()
        XCTAssertEqual(queue.postNotice { "shortcut refused" }, "shortcut refused")
        queue.postFailure()
        XCTAssertEqual(queue.showing, .failure, "a failure always goes up at once")
        XCTAssertEqual(queue.toastDidGoAway(), "shortcut refused", "the notice it pushed off comes back")
        XCTAssertNil(queue.toastDidGoAway())
    }

    func testAFailureStillReplacesAFailure() {
        var queue = FailureToastQueue()
        queue.postFailure()
        queue.postFailure()
        XCTAssertEqual(queue.showing, .failure)
        XCTAssertEqual(queue.waitingCount, 0, "failures never wait, as before")
        XCTAssertNil(queue.toastDidGoAway())
    }

    func testNoticesTakeTurns() {
        var queue = FailureToastQueue()
        XCTAssertEqual(queue.postNotice { "first" }, "first")
        XCTAssertNil(queue.postNotice { "second" })
        XCTAssertEqual(queue.toastDidGoAway(), "second")
        XCTAssertNil(queue.toastDidGoAway())
    }

    func testAWaitingNoticeIsWordedWhenItGoesUp() {
        var queue = FailureToastQueue()
        var stillRefused = true
        queue.postFailure()
        XCTAssertNil(queue.postNotice { stillRefused ? "shortcut refused" : nil })
        XCTAssertNil(queue.postNotice { "links are off" })

        stillRefused = false  // fixed in Settings while it waited
        XCTAssertEqual(queue.toastDidGoAway(), "links are off", "a notice with nothing left to say is dropped")
        XCTAssertNil(queue.toastDidGoAway())
        XCTAssertNil(queue.showing)
    }

    func testANoticeWithNothingToSayNeverTakesTheToast() {
        var queue = FailureToastQueue()
        XCTAssertNil(queue.postNotice { nil })
        XCTAssertNil(queue.showing)
        XCTAssertEqual(queue.postNotice { "links are off" }, "links are off")
    }

    /// Every toast sits at the top centre of the screen: they take turns, and
    /// none is ever in macshot's own screenshot or recording.
    func testToastsStayOutOfCapturesAndNeverCoverAFailure() {
        let idle = ToastVisibility(capturing: false, failureToastUp: false, otherToastUp: false)
        XCTAssertFalse(idle.failureToastHidden || idle.otherToastsHidden || idle.recoveredNoticeHidden)

        let capturing = ToastVisibility(capturing: true, failureToastUp: false, otherToastUp: false)
        XCTAssertTrue(capturing.failureToastHidden && capturing.otherToastsHidden && capturing.recoveredNoticeHidden,
                      "a Studio result or a notice was recorded into the take")

        let failure = ToastVisibility(capturing: false, failureToastUp: true, otherToastUp: true)
        XCTAssertFalse(failure.failureToastHidden)
        XCTAssertTrue(failure.otherToastsHidden, "a 'Saved to…' toast covered a failure nobody had read")
        XCTAssertTrue(failure.recoveredNoticeHidden)

        let upload = ToastVisibility(capturing: false, failureToastUp: false, otherToastUp: true)
        XCTAssertFalse(upload.otherToastsHidden)
        XCTAssertTrue(upload.recoveredNoticeHidden, "the taller notice covered an upload's error")
    }
}
