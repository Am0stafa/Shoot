import CoreGraphics
import XCTest

/// Nothing gets into the movie while a never-recorded app that the filter
/// doesn't leave out could be seen in it.
final class RecordingFrameGateTests: XCTestCase {
    private var windows: [[String: Any]] = []
    private var asked = 0
    private var time: TimeInterval = 100
    private var holds = 0

    private func gate(region: CGRect? = CGRect(x: 0, y: 0, width: 1000, height: 800)) -> RecordingFrameGate {
        let gate = RecordingFrameGate(region: region, windowList: { [unowned self] in
            self.asked += 1
            return self.windows as NSArray
        }, now: { [unowned self] in self.time })
        gate.onHold = { [unowned self] in self.holds += 1 }
        return gate
    }

    private func window(pid: pid_t, frame: CGRect = CGRect(x: 100, y: 100, width: 300, height: 200), alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
    }

    func testNothingIsLookedUpWhileEveryAppIsLeftOut() {
        let gate = gate()
        windows = [window(pid: 7)]
        XCTAssertTrue(gate.admits(frameAt: 100))
        XCTAssertTrue(gate.admitsSound(at: 100))
        XCTAssertEqual(asked, 0)
    }

    func testFramesAndSoundWaitWhileAWatchedAppIsInTheRecordedArea() {
        let gate = gate()
        gate.watch([7])
        windows = [window(pid: 8)]
        XCTAssertTrue(gate.admits(frameAt: 100), "another app")
        windows.append(window(pid: 7))
        XCTAssertFalse(gate.admits(frameAt: 101))
        XCTAssertFalse(gate.admits(frameAt: 102))
        XCTAssertFalse(gate.admitsSound(at: 102))
        XCTAssertEqual(gate.blockingProcesses(), [7])
        XCTAssertEqual(holds, 1, "asked for help once")
    }

    func testWindowsThatCannotBeSeenDoNotHoldAnythingBack() {
        let gate = gate()
        gate.watch([7])
        windows = [window(pid: 7, alpha: 0), window(pid: 7, frame: CGRect(x: 10, y: 10, width: 1, height: 1)),
                   window(pid: 7, frame: CGRect(x: 2000, y: 0, width: 300, height: 300))]
        XCTAssertTrue(gate.admits(frameAt: 100))
        XCTAssertEqual(holds, 0)

        let everywhere = self.gate(region: nil)
        everywhere.watch([7])
        XCTAssertFalse(everywhere.admits(frameAt: 100), "without a known area, any place counts")
    }

    /// A window that the list can't place is taken for one that shows.
    func testAWindowWithoutAPlaceCounts() {
        let gate = gate()
        gate.watch([7])
        windows = [[kCGWindowOwnerPID as String: pid_t(7)]]
        XCTAssertFalse(gate.admits(frameAt: 100))
    }

    /// Frames are on their way for a moment: one composed while the window
    /// was still there arrives when it no longer is.
    func testFramesFromBeforeTheWindowWentStayOut() {
        let gate = gate()
        gate.watch([7])
        windows = [window(pid: 7)]
        XCTAssertFalse(gate.admits(frameAt: 100))
        windows = []
        time = 101
        XCTAssertFalse(gate.admits(frameAt: 101))
        XCTAssertFalse(gate.admits(frameAt: 101 + RecordingFrameGate.displayLatency))
        XCTAssertTrue(gate.admits(frameAt: 101.1))
        XCTAssertFalse(gate.admitsSound(at: 101))
        XCTAssertTrue(gate.admitsSound(at: 101.1))
    }

    /// The filter leaves the app out now, though its window is still there.
    /// The first frame made with it counts: when nothing on screen changes,
    /// there is no second one.
    func testFramesFromBeforeTheFilterChangedStayOut() {
        let gate = gate()
        gate.watch([7])
        windows = [window(pid: 7)]
        XCTAssertFalse(gate.admits(frameAt: 100))
        time = 100.5
        gate.watch([])
        XCTAssertFalse(gate.admits(frameAt: 100.5))
        time = 100.6
        XCTAssertTrue(gate.admits(frameAt: 100.6))
        XCTAssertFalse(gate.admitsSound(at: 100.5))
        XCTAssertTrue(gate.admitsSound(at: 100.6))
        XCTAssertEqual(holds, 1)
    }

    /// The ordinary case: the app launched and was left out before it opened
    /// a window. Not one frame is lost.
    func testAnAppLeftOutBeforeItsFirstWindowCostsNoFrame() {
        let gate = gate()
        gate.watch([7])
        XCTAssertTrue(gate.admits(frameAt: 100))
        gate.watch([])
        windows = [window(pid: 7)]
        XCTAssertTrue(gate.admits(frameAt: 100.001))
        XCTAssertEqual(holds, 0)
    }

    func testTheNextWindowAsksForHelpAgain() {
        let gate = gate()
        gate.watch([7])
        windows = [window(pid: 7)]
        _ = gate.admits(frameAt: 100)
        windows = []
        _ = gate.admits(frameAt: 101)
        windows = [window(pid: 7)]
        XCTAssertFalse(gate.admits(frameAt: 110))
        XCTAssertEqual(holds, 2)
    }

    /// The window server's own list has the shape the gate reads. A login
    /// session always has windows on screen, the menu bar's at least.
    func testTheRealWindowListIsUnderstood() throws {
        let owners = RecordingFrameGate.windowsOnScreen().compactMap {
            ($0 as? NSDictionary)?[kCGWindowOwnerPID as NSString] as? pid_t
        }
        try XCTSkipIf(owners.isEmpty, "no login session")
        let gate = RecordingFrameGate(region: nil)
        gate.watch(Set(owners))
        XCTAssertFalse(gate.blockingProcesses().isEmpty)
        XCTAssertTrue(gate.blockingProcesses().isSubset(of: owners))
    }
}
