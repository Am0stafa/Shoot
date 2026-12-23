import AppKit
import XCTest

/// Other copies of macshot that run beside this one.
final class RunningCopiesTests: XCTestCase {
    /// Seconds that pass only while somebody waits.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 0.0
        var now: Double { lock.withLock { seconds } }
        func pass(_ time: Double) { lock.withLock { seconds += time } }
    }

    /// An export can keep the copy that "Restart macshot" replaces for a long
    /// time. Kept pins and unfinished recordings come once it is gone, not
    /// never because it took more than a minute.
    func testWaitsAsLongAsTheOtherCopyRuns() async {
        let clock = Clock(), leaves = 25 * 60.0
        let copies = RunningCopies { clock.now < leaves ? [7, 8] : [8] }
        await copies.waitForExit(of: [7], pause: { clock.pass(0.5) })
        XCTAssertEqual(clock.now, leaves)
    }

    func testDoesntWaitForAnybodyElse() async {
        let nobody: @Sendable () async -> Void = { XCTFail("waited") }
        await RunningCopies { [] }.waitForExit(of: [7], pause: nobody)
        await RunningCopies { [8] }.waitForExit(of: [7], pause: nobody)
        await RunningCopies { [8] }.waitForExit(of: [], pause: nobody)
    }

    /// Sooner or later the id of a process that is gone belongs to another
    /// program.
    func testOnlyThisAppIsACopyOfIt() throws {
        let app = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier != nil && $0.bundleIdentifier != Log.subsystem && !$0.isTerminated }
        guard let app, let id = app.bundleIdentifier else { throw XCTSkip("Nobody is logged in here") }
        let process = app.processIdentifier
        XCTAssertTrue(RunningCopies(bundleID: id).isRunning(process))
        XCTAssertFalse(RunningCopies(bundleID: id, except: process).isRunning(process), "itself")
        XCTAssertFalse(RunningCopies.system.isRunning(process))
        XCTAssertFalse(RunningCopies.system.isRunning(getpid()))
        XCTAssertFalse(RunningCopies.system.isRunning(1))
    }
}
