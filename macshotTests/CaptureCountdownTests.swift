import Carbon
import Cocoa
import XCTest

// MARK: - Fakes

/// Something started by a countdown, recording whether it was stopped.
@MainActor
private final class FakeResource: CountdownResource {
    let handler: () -> Void
    private(set) var stopCount = 0
    var isStopped: Bool { stopCount > 0 }

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    func stop() { stopCount += 1 }
}

/// Drives the clock and Escape by hand, and counts what is still running.
@MainActor
private final class FakeCountdownEnvironment: CountdownEnvironment {
    private(set) var tickers: [FakeResource] = []
    private(set) var escapeListeners: [FakeResource] = []

    var runningTickers: Int { tickers.filter { !$0.isStopped }.count }
    var activeEscapeListeners: Int { escapeListeners.filter { !$0.isStopped }.count }
    var everyResourceStoppedOnce: Bool { (tickers + escapeListeners).allSatisfy { $0.stopCount == 1 } }

    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) -> CountdownResource {
        XCTAssertEqual(interval, 1, "the count goes down one per second")
        let ticker = FakeResource(handler: tick)
        tickers.append(ticker)
        return ticker
    }

    func listenForEscape(_ handler: @escaping () -> Void) -> CountdownResource {
        let listener = FakeResource(handler: handler)
        escapeListeners.append(listener)
        return listener
    }

    /// One second passes. `late` also delivers to stopped tickers, like a
    /// timer callback already queued when the countdown ended.
    func tick(late: Bool = false) {
        for ticker in tickers where late || !ticker.isStopped { ticker.handler() }
    }

    /// Escape is pressed, in whatever app is active.
    func pressEscape(late: Bool = false) {
        for listener in escapeListeners where late || !listener.isStopped { listener.handler() }
    }
}

@MainActor
private final class FakeDisplay: CountdownDisplay {
    var onClick: (() -> Void)?
    private(set) var shown: [Int] = []
    private(set) var updates: [Int] = []
    private(set) var closeCount = 0

    func show(remaining: Int) { shown.append(remaining) }
    func update(remaining: Int) { updates.append(remaining) }
    func close() { closeCount += 1 }
}

// MARK: - The countdown

/// Capture Delay and the recording countdown share one state machine. It
/// must finish exactly once, whichever way out comes first, and give back the
/// Escape binding it holds: a leaked one would keep swallowing Escape in
/// every app.
@MainActor
final class CaptureCountdownTests: XCTestCase {

    private var environment: FakeCountdownEnvironment!
    private var display: FakeDisplay!
    private var completions = 0
    private var cancellations = 0

    override func setUp() {
        super.setUp()
        environment = FakeCountdownEnvironment()
        display = FakeDisplay()
        completions = 0
        cancellations = 0
    }

    private func makeCountdown(_ kind: CaptureCountdown.Kind, seconds: Int = 3) -> CaptureCountdown {
        CaptureCountdown(kind: kind, seconds: seconds, display: display, environment: environment,
                         onComplete: { [unowned self] in self.completions += 1 },
                         onCancel: { [unowned self] in self.cancellations += 1 })
    }

    private func assertNothingLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(environment.runningTickers, 0, "the tick timer is still running", file: file, line: line)
        XCTAssertEqual(environment.activeEscapeListeners, 0, "Escape is still bound", file: file, line: line)
        XCTAssertTrue(environment.everyResourceStoppedOnce, file: file, line: line)
        XCTAssertNil(display.onClick, file: file, line: line)
        XCTAssertEqual(display.closeCount, 1, "the countdown must leave the screen", file: file, line: line)
    }

    func testCountsDownOncePerSecondAndCompletesOnce() {
        let countdown = makeCountdown(.screenshot, seconds: 3)
        countdown.start()
        XCTAssertEqual(display.shown, [3])
        XCTAssertEqual(countdown.state, .counting(remaining: 3))
        XCTAssertEqual(environment.activeEscapeListeners, 1, "Escape is live while it counts")

        environment.tick()
        environment.tick()
        XCTAssertEqual(display.updates, [2, 1])
        XCTAssertEqual(completions, 0)

        environment.tick()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(cancellations, 0)
        XCTAssertEqual(countdown.state, .completed)
        assertNothingLeft()

        // Late timer and key callbacks, and a cancel after the fact, change nothing.
        environment.tick(late: true)
        environment.pressEscape(late: true)
        countdown.cancel()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(cancellations, 0)
    }

    private func assertEscapeCallsOff(_ kind: CaptureCountdown.Kind,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let countdown = makeCountdown(kind, seconds: 5)
        countdown.start()
        environment.tick()
        environment.pressEscape()

        XCTAssertEqual(cancellations, 1, file: file, line: line)
        XCTAssertEqual(completions, 0, file: file, line: line)
        XCTAssertEqual(countdown.state, .cancelled, file: file, line: line)
        assertNothingLeft(file: file, line: line)

        // The screenshot or take must not start anyway.
        for _ in 0..<10 { environment.tick(late: true) }
        environment.pressEscape(late: true)
        XCTAssertEqual(completions, 0, file: file, line: line)
        XCTAssertEqual(cancellations, 1, file: file, line: line)
    }

    func testEscapeCallsOffAScreenshotCountdownAndGivesEverythingBack() {
        assertEscapeCallsOff(.screenshot)
    }

    func testEscapeCallsOffARecordingCountdownAndGivesEverythingBack() {
        assertEscapeCallsOff(.recording)
    }

    func testAClickCallsOffARecordingCountdown() throws {
        let countdown = makeCountdown(.recording)
        countdown.start()
        let click = try XCTUnwrap(display.onClick, "a recording countdown takes clicks")
        click()
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(countdown.state, .cancelled)
        assertNothingLeft()
    }

    func testAScreenshotCountdownLetsThePointerThrough() {
        // The user may be setting up a hover or a menu under it.
        makeCountdown(.screenshot).start()
        XCTAssertNil(display.onClick)
    }

    func testCancellingFromAnyPathFinishesOnce() {
        let countdown = makeCountdown(.recording)
        countdown.start()
        countdown.cancel()          // a record hotkey
        environment.pressEscape(late: true)
        display.onClick?()
        countdown.cancel()
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(completions, 0)
        assertNothingLeft()
    }

    func testCalledOffBeforeItStartsItNeverShowsOrListens() {
        let countdown = makeCountdown(.screenshot)
        countdown.cancel()
        countdown.start()
        XCTAssertEqual(cancellations, 1)
        XCTAssertTrue(display.shown.isEmpty)
        XCTAssertTrue(environment.tickers.isEmpty)
        XCTAssertTrue(environment.escapeListeners.isEmpty)
    }

    func testNoDelayCompletesAtOnceWithoutShowingAnything() {
        let countdown = makeCountdown(.recording, seconds: 0)
        countdown.start()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(countdown.state, .completed)
        XCTAssertTrue(display.shown.isEmpty)
        XCTAssertTrue(environment.tickers.isEmpty)
        XCTAssertTrue(environment.escapeListeners.isEmpty)
    }

    // MARK: - Record hotkeys

    func testRecordHotkeysToggle() {
        XCTAssertEqual(RecordHotkeyAction(takeRunning: true, pendingCountdown: nil), .stopTake)
        XCTAssertEqual(RecordHotkeyAction(takeRunning: false, pendingCountdown: .recording), .cancelCountdown)
        XCTAssertEqual(RecordHotkeyAction(takeRunning: false, pendingCountdown: nil), .setUpTake)
        // A screenshot countdown isn't a take; the new take is then refused
        // because a capture is already pending.
        XCTAssertEqual(RecordHotkeyAction(takeRunning: false, pendingCountdown: .screenshot), .setUpTake)
    }

    func testARecordHotkeyDuringATakesCountdownCallsItOff() {
        let countdown = makeCountdown(.recording, seconds: 10)
        countdown.start()
        environment.tick()
        XCTAssertEqual(RecordHotkeyAction(takeRunning: false, pendingCountdown: countdown.kind), .cancelCountdown)
        countdown.cancel()
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(completions, 0, "the take must not start")
        assertNothingLeft()
    }

    // MARK: - One countdown per take

    func testScreenshotsWaitBeforeTheFreezeAndTakesCountDownOnce() {
        // Capture Area: Capture Delay before the screen freezes, no take.
        XCTAssertEqual(CountdownPlan.secondsBeforeFreeze(configured: 3, startsRecording: false), 3)
        // Record Area and Record Screen: nothing before the freeze, then the
        // take's countdown. They used to count down twice.
        XCTAssertEqual(CountdownPlan.secondsBeforeFreeze(configured: 3, startsRecording: true), 0)
        XCTAssertEqual(CountdownPlan.secondsBeforeTake(sessionOverride: nil, configured: 3), 3)
        // Record Screen with a delay starts by itself into that countdown.
        XCTAssertTrue(CountdownPlan.recordScreenStartsByItself(configured: 3))
        XCTAssertFalse(CountdownPlan.recordScreenStartsByItself(configured: 0))
    }

    func testTheRecordingPopoverDelayWinsForTheTake() {
        XCTAssertEqual(CountdownPlan.secondsBeforeTake(sessionOverride: 0, configured: 5), 0, "None in the popover")
        XCTAssertEqual(CountdownPlan.secondsBeforeTake(sessionOverride: 10, configured: 0), 10)
        XCTAssertEqual(CountdownPlan.secondsBeforeTake(sessionOverride: nil, configured: 0), 0)
    }

    func testNegativeDelaysCountAsNone() {
        XCTAssertEqual(CountdownPlan.secondsBeforeFreeze(configured: -3, startsRecording: false), 0)
        XCTAssertEqual(CountdownPlan.secondsBeforeTake(sessionOverride: -1, configured: 5), 0)
    }
}

// MARK: - The panel

@MainActor
final class CountdownPanelTests: XCTestCase {

    private func click(_ panel: CountdownPanel) {
        guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else {
            return XCTFail("could not synthesize a click")
        }
        panel.contentView?.mouseDown(with: event)
    }

    /// Showing the countdown must leave the app being captured active.
    func testThePanelNeverActivatesMacshotOrTakesTheKeyboard() {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate, "it stays up while another app is active")
        XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.statusBar.rawValue,
                             "above the recorded area's border and scrim")
        XCTAssertEqual(panel.caption, L("Press Esc to cancel"))
    }

    func testOnlyAClickableCountdownStopsThePointer() {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        XCTAssertTrue(panel.ignoresMouseEvents, "a screenshot countdown lets hovering and clicks through")
        XCTAssertEqual(panel.contentView?.acceptsFirstMouse(for: nil), false)

        var clicks = 0
        panel.onClick = { clicks += 1 }
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.contentView?.acceptsFirstMouse(for: nil), true,
                       "the first click must call the countdown off, not just focus the panel")
        click(panel)
        XCTAssertEqual(clicks, 0, "it acts after the click is handled: acting closes and releases the panel")
        let handled = expectation(description: "the click's turn of the main queue")
        DispatchQueue.main.async { handled.fulfill() }
        wait(for: [handled], timeout: 10)
        XCTAssertEqual(clicks, 1)

        panel.onClick = nil
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testThePanelShowsTheCount() {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        panel.update(remaining: 4)
        XCTAssertEqual(panel.remaining, 4)
    }

    func testThePanelStaysOnItsScreen() throws {
        try XCTSkipIf(NSScreen.main == nil, "no main screen in this environment")
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = screen.frame
        for corner in [NSPoint(x: frame.minX, y: frame.minY), NSPoint(x: frame.maxX, y: frame.maxY)] {
            let panel = CountdownPanel(centeredAt: corner, on: screen)
            XCTAssertTrue(frame.contains(panel.frame), "\(panel.frame) leaves \(frame)")
            panel.close()
        }
    }

    func testTheHintFitsLongTranslations() {
        let long = CountdownContentView(caption: "A megszakításhoz nyomd meg az Esc billentyűt")
        XCTAssertGreaterThanOrEqual(long.frame.width, long.caption.frame.width)
        XCTAssertGreaterThan(long.caption.frame.width, 140)
        let short = CountdownContentView(caption: "Esc")
        XCTAssertEqual(short.frame.width, 140, "never narrower than the disc")
    }
}
