import Cocoa
import XCTest

/// AppDelegate hands every delay countdown to one coordinator, and routes
/// what can end it there: Escape and clicks (through the countdown), the
/// record hotkeys, Stop Recording and Quit. These drive it with a fake clock,
/// Escape key and display, and check which of AppDelegate's side effects
/// would run: freezing the screen, restoring what a capture hid, beginning
/// or abandoning a take.
@MainActor
final class CaptureCountdownCoordinatorTests: XCTestCase {

    private var environment: FakeCountdownEnvironment!
    private var coordinator: CaptureCountdownCoordinator!
    /// AppDelegate's side effects, in the order they ran.
    private var effects: [String] = []
    private var begun: [TakeRequest] = []
    private var abandoned: [TakeRequest] = []

    override func setUp() {
        super.setUp()
        environment = FakeCountdownEnvironment()
        coordinator = CaptureCountdownCoordinator(environment: environment)
        effects = []
        begun = []
        abandoned = []
    }

    // MARK: - Helpers

    @discardableResult
    private func startScreenshot(seconds: Int = 3, onADisplay: Bool = true) -> FakeCountdownDisplay? {
        let display = onADisplay ? FakeCountdownDisplay() : nil
        coordinator.startScreenshotCountdown(
            seconds: seconds, display: display,
            capture: { [unowned self] in
                // The screen freezes with the countdown already gone.
                XCTAssertTrue(self.coordinator.allowsNewCapture(capturing: false, takeRunning: false))
                self.effects.append("capture")
            },
            restore: { [unowned self] in self.effects.append("restore") })
        return display
    }

    private func makeTake(hideHUD: Bool = false, webcam: WebcamOverlay? = nil) throws -> TakeRequest {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "no display in this environment")
        return TakeRequest(rect: NSRect(x: 40, y: 30, width: 320, height: 180), screen: screen,
                           fpsOverride: 30, onStopOverride: "clipboard",
                           existingWebcam: webcam, hideHUD: hideHUD, microphone: .off)
    }

    @discardableResult
    private func startTake(_ take: TakeRequest, seconds: Int = 3) -> FakeCountdownDisplay {
        let display = FakeCountdownDisplay()
        coordinator.startTakeCountdown(
            take, seconds: seconds, display: display,
            begin: { [unowned self] in
                XCTAssertTrue(self.coordinator.allowsNewCapture(capturing: false, takeRunning: false))
                self.effects.append("begin")
                self.begun.append($0)
            },
            abandon: { [unowned self] in
                self.effects.append("abandon")
                self.abandoned.append($0)
            })
        return display
    }

    private func assertNothingLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(coordinator.pendingKind, "the countdown is forgotten", file: file, line: line)
        XCTAssertEqual(environment.runningTickers, 0, "the tick timer is still running", file: file, line: line)
        XCTAssertEqual(environment.activeEscapeListeners, 0, "Escape is still bound", file: file, line: line)
    }

    private func skipWithoutADisplay() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "a take needs a display")
    }

    // MARK: - Holding off other captures

    func testNoCaptureStartsWhileACountdownIsPending() throws {
        try skipWithoutADisplay()
        XCTAssertTrue(self.coordinator.allowsNewCapture(capturing: false, takeRunning: false))
        XCTAssertFalse(coordinator.allowsNewCapture(capturing: true, takeRunning: false), "an overlay is up")
        XCTAssertFalse(coordinator.allowsNewCapture(capturing: false, takeRunning: true), "a take is running")

        startScreenshot()
        XCTAssertFalse(coordinator.allowsNewCapture(capturing: false, takeRunning: false))
        for _ in 0..<3 { environment.tick() }
        XCTAssertEqual(effects, ["capture"])
        XCTAssertTrue(self.coordinator.allowsNewCapture(capturing: false, takeRunning: false))

        // A take's countdown runs after its overlay is gone, with no take yet:
        // only the countdown holds the next capture off.
        startTake(try makeTake())
        XCTAssertFalse(coordinator.allowsNewCapture(capturing: false, takeRunning: false))
        environment.pressEscape()
        XCTAssertTrue(self.coordinator.allowsNewCapture(capturing: false, takeRunning: false))
    }

    /// Never two countdowns, never a dropped one: a request that slips past
    /// `allowsNewCapture` is called off instead of replacing the pending one,
    /// which would keep its Escape binding with nothing left to release it.
    func testASecondCountdownIsCalledOffInsteadOfReplacingTheFirst() throws {
        try skipWithoutADisplay()
        startScreenshot()
        let second = startTake(try makeTake())
        XCTAssertEqual(effects, ["abandon"])
        XCTAssertEqual(second.closeCount, 1)
        XCTAssertTrue(second.shown.isEmpty)
        XCTAssertEqual(coordinator.pendingKind, .screenshot, "the first countdown is untouched")
        XCTAssertEqual(environment.escapeListeners.count, 1)

        environment.pressEscape()
        XCTAssertEqual(effects, ["abandon", "restore"])
        assertNothingLeft()
    }

    // MARK: - Screenshot delay

    func testAScreenshotCountdownThatRunsOutFreezesTheScreenOnce() {
        let display = startScreenshot(seconds: 2)
        XCTAssertEqual(display?.shown, [2])
        environment.tick()
        XCTAssertEqual(effects, [])
        environment.tick()
        XCTAssertEqual(effects, ["capture"])
        assertNothingLeft()
        environment.tick(late: true)
        environment.pressEscape(late: true)
        coordinator.cancelForQuit()
        XCTAssertEqual(effects, ["capture"])
    }

    func testCallingOffAScreenshotCountdownRestoresWhatTheCaptureHid() {
        let display = startScreenshot()
        environment.tick()
        environment.pressEscape()
        XCTAssertEqual(effects, ["restore"], "stashed windows, previews and pending flags come back")
        XCTAssertEqual(display?.closeCount, 1)
        assertNothingLeft()
        for _ in 0..<5 { environment.tick(late: true) }
        XCTAssertEqual(effects, ["restore"], "the screen never freezes after that")
    }

    func testWithNoDisplayToCountDownOnTheCaptureIsCalledOffAtOnce() {
        startScreenshot(onADisplay: false)
        XCTAssertEqual(effects, ["restore"], "isCapturing must not stay set with nothing on screen")
        XCTAssertTrue(environment.tickers.isEmpty)
        XCTAssertTrue(environment.escapeListeners.isEmpty)
        assertNothingLeft()
    }

    // MARK: - A take's countdown

    /// The delayed start used to drop "Hide recording controls" and restart
    /// the webcam; it now gets the very request the take was set up with.
    func testATakesCountdownStartsItWithEveryChoiceFromSetup() throws {
        try skipWithoutADisplay()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let webcam = WebcamOverlay(screen: screen)
        let take = try makeTake(hideHUD: true, webcam: webcam)
        let display = startTake(take, seconds: 2)
        XCTAssertEqual(display.shown, [2])
        environment.tick()
        environment.tick()

        XCTAssertEqual(effects, ["begin"])
        let started = try XCTUnwrap(begun.first)
        XCTAssertTrue(started.hideHUD, "Hide recording controls")
        XCTAssertTrue(started.existingWebcam === webcam, "the live preview, not a restarted camera")
        XCTAssertEqual(started.rect, take.rect)
        XCTAssertTrue(started.screen === take.screen)
        XCTAssertEqual(started.fpsOverride, 30)
        XCTAssertEqual(started.onStopOverride, "clipboard")
        XCTAssertTrue(abandoned.isEmpty)
        assertNothingLeft()
    }

    func testACalledOffTakeHandsBackItsWebcamToClose() throws {
        try skipWithoutADisplay()
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let webcam = WebcamOverlay(screen: screen)
        startTake(try makeTake(webcam: webcam))
        environment.pressEscape()
        XCTAssertEqual(effects, ["abandon"])
        XCTAssertTrue(abandoned.first?.existingWebcam === webcam)
        assertNothingLeft()
    }

    func testAClickOnATakesCountdownCallsItOff() throws {
        try skipWithoutADisplay()
        let display = startTake(try makeTake())
        try XCTUnwrap(display.onClick)()
        XCTAssertEqual(effects, ["abandon"])
        XCTAssertEqual(display.closeCount, 1)
        assertNothingLeft()
    }

    // MARK: - Record hotkeys and Stop Recording

    func testARecordHotkeyDuringATakesCountdownCallsItOffOnce() throws {
        try skipWithoutADisplay()
        startTake(try makeTake(), seconds: 10)
        environment.tick()
        var stops = 0
        XCTAssertTrue(coordinator.recordHotkeyPressed(takeRunning: false) { stops += 1 })
        XCTAssertEqual(effects, ["abandon"], "the take's border, previews and webcam are put back, once")
        XCTAssertEqual(stops, 0, "there is no take to stop yet")
        assertNothingLeft()
        for _ in 0..<10 { environment.tick(late: true) }
        XCTAssertEqual(effects, ["abandon"], "the take must not start anyway")

        // The next press sets up a new take.
        XCTAssertFalse(coordinator.recordHotkeyPressed(takeRunning: false) { stops += 1 })
        XCTAssertEqual(stops, 0)
        XCTAssertEqual(effects, ["abandon"])
    }

    func testARecordHotkeyDuringATakeStopsIt() {
        var stops = 0
        XCTAssertTrue(coordinator.recordHotkeyPressed(takeRunning: true) { stops += 1 })
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(effects.isEmpty)
    }

    func testARecordHotkeyWhileIdleSetsUpATake() {
        var stops = 0
        XCTAssertFalse(coordinator.recordHotkeyPressed(takeRunning: false) { stops += 1 })
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(effects.isEmpty)
    }

    /// A screenshot countdown isn't a take: the hotkey leaves it alone, and
    /// the new take it would set up is refused because a capture is pending.
    func testARecordHotkeyLeavesAScreenshotCountdownAlone() {
        startScreenshot()
        var stops = 0
        XCTAssertFalse(coordinator.recordHotkeyPressed(takeRunning: false) { stops += 1 })
        XCTAssertEqual(coordinator.pendingKind, .screenshot)
        XCTAssertFalse(coordinator.allowsNewCapture(capturing: true, takeRunning: false))
        XCTAssertTrue(effects.isEmpty)
        XCTAssertEqual(stops, 0)
    }

    func testStopRecordingBeforeATakeCallsOffOnlyATakesCountdown() throws {
        try skipWithoutADisplay()
        startScreenshot()
        coordinator.stopRequestedBeforeTake()   // macshot://stop-recording
        XCTAssertEqual(coordinator.pendingKind, .screenshot, "a screenshot countdown is not a take")
        environment.pressEscape()

        startTake(try makeTake())
        coordinator.stopRequestedBeforeTake()
        XCTAssertEqual(effects, ["restore", "abandon"])
        assertNothingLeft()
    }

    // MARK: - Quit

    /// Quit can wait for exports or history writes in the normal event loop.
    /// A countdown left running there used to start its capture or take
    /// after the user quit.
    func testQuitCallsOffWhicheverCountdownIsPending() throws {
        try skipWithoutADisplay()
        startScreenshot()
        coordinator.cancelForQuit()
        XCTAssertEqual(effects, ["restore"])
        assertNothingLeft()

        startTake(try makeTake())
        coordinator.cancelForQuit()
        XCTAssertEqual(effects, ["restore", "abandon"])
        assertNothingLeft()

        for _ in 0..<5 { environment.tick(late: true) }
        coordinator.cancelForQuit()
        XCTAssertEqual(effects, ["restore", "abandon"], "nothing starts after Quit")
    }
}

/// A delayed screenshot's countdown leaves the app being captured active,
/// so the user can switch apps while it runs. The capture then belongs to
/// the app frontmost when the screen freezes: its name and window title fill
/// `{app}` and `{window}`, and it gets focus back afterwards.
@MainActor
final class DelayedCaptureTargetTests: XCTestCase {

    private func twoOtherApps() throws -> (NSRunningApplication, NSRunningApplication) {
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        try XCTSkipIf(others.count < 2, "needs two other running apps")
        return (others[0], others[1])
    }

    func testTheAppFrontmostAtTheFreezeIsTheTarget() throws {
        let (startedIn, switchedTo) = try twoOtherApps()
        XCTAssertTrue(AppDelegate.delayedCaptureTarget(startedWith: startedIn, frontmostAtFreeze: switchedTo)
                      === switchedTo, "the user switched apps during the countdown")
        XCTAssertTrue(AppDelegate.delayedCaptureTarget(startedWith: startedIn, frontmostAtFreeze: startedIn)
                      === startedIn)
        XCTAssertTrue(AppDelegate.delayedCaptureTarget(startedWith: nil, frontmostAtFreeze: switchedTo)
                      === switchedTo)
    }

    /// The test runner isn't a registered app, so another app stands in for
    /// macshot: the user clicked into a macshot window during the countdown.
    func testMacshotItselfNeverBecomesTheTarget() throws {
        let (startedIn, macshot) = try twoOtherApps()
        XCTAssertTrue(AppDelegate.delayedCaptureTarget(startedWith: startedIn, frontmostAtFreeze: macshot,
                                                       ownProcess: macshot.processIdentifier)
                      === startedIn, "focus must go back to an app, not to macshot")
        XCTAssertTrue(AppDelegate.delayedCaptureTarget(startedWith: startedIn, frontmostAtFreeze: nil)
                      === startedIn, "no frontmost app reported: keep the one from the start")
    }
}
