import Carbon
import Cocoa
import XCTest

// MARK: - Fakes (shared with CaptureCountdownCoordinatorTests)

/// Something started by a countdown, recording whether it was stopped.
@MainActor
class FakeCountdownResource: CountdownResource {
    let handler: () -> Void
    private(set) var stopCount = 0
    var isStopped: Bool { stopCount > 0 }

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    func stop() { stopCount += 1 }
}

/// Escape, heard from any app unless the test says the binding was refused.
@MainActor
final class FakeEscapeListener: FakeCountdownResource, CountdownEscapeListener {
    let hearsEscapeFromAnyApp: Bool

    init(hearsEscapeFromAnyApp: Bool, handler: @escaping () -> Void) {
        self.hearsEscapeFromAnyApp = hearsEscapeFromAnyApp
        super.init(handler: handler)
    }
}

/// Drives the clock and Escape by hand, and counts what is still running.
@MainActor
final class FakeCountdownEnvironment: CountdownEnvironment {
    private(set) var tickers: [FakeCountdownResource] = []
    private(set) var escapeListeners: [FakeEscapeListener] = []
    /// False plays a refused Escape binding: only the local monitor is left.
    var escapeWorksFromAnyApp = true

    var runningTickers: Int { tickers.filter { !$0.isStopped }.count }
    var activeEscapeListeners: Int { escapeListeners.filter { !$0.isStopped }.count }
    var everyResourceStoppedOnce: Bool {
        (tickers + escapeListeners.map { $0 as FakeCountdownResource }).allSatisfy { $0.stopCount == 1 }
    }

    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) -> CountdownResource {
        XCTAssertEqual(interval, 1, "the count goes down one per second")
        let ticker = FakeCountdownResource(handler: tick)
        tickers.append(ticker)
        return ticker
    }

    func listenForEscape(_ handler: @escaping () -> Void) -> CountdownEscapeListener {
        let listener = FakeEscapeListener(hearsEscapeFromAnyApp: escapeWorksFromAnyApp, handler: handler)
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
final class FakeCountdownDisplay: CountdownDisplay {
    var onClick: (() -> Void)?
    private(set) var shown: [Int] = []
    private(set) var hints: [CountdownHint] = []
    private(set) var updates: [Int] = []
    private(set) var closeCount = 0

    func show(remaining: Int, hint: CountdownHint) {
        shown.append(remaining)
        hints.append(hint)
    }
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
    private var display: FakeCountdownDisplay!
    private var completions = 0
    private var cancellations = 0

    override func setUp() {
        super.setUp()
        environment = FakeCountdownEnvironment()
        display = FakeCountdownDisplay()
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

    // MARK: - The hint names only what works

    func testBothCountdownsSayEscapeWhenItWorksFromAnyApp() {
        makeCountdown(.screenshot).start()
        makeCountdown(.recording).start()
        XCTAssertEqual(display.hints, [.pressEscape, .pressEscape])
    }

    /// Without the Carbon binding, Escape is heard only while macshot is
    /// active, which a countdown never makes it. Saying "Press Esc" then
    /// would send the key to the app being captured (Keynote leaves its
    /// slideshow) while the take starts anyway.
    func testWithoutAGlobalEscapeATakeSaysClickAndAScreenshotSaysNothing() throws {
        environment.escapeWorksFromAnyApp = false
        let take = makeCountdown(.recording)
        take.start()
        XCTAssertEqual(display.hints, [.click])
        try XCTUnwrap(display.onClick, "the click it offers works")()
        XCTAssertEqual(cancellations, 1)

        makeCountdown(.screenshot).start()
        XCTAssertEqual(display.hints.last, CountdownHint.none, "nothing calls it off from another app")
        XCTAssertNil(display.onClick, "the pointer still goes through to the hover being set up")
    }

    func testEachHintHasItsText() {
        XCTAssertEqual(CountdownHint.pressEscape.text, L("Press Esc to cancel"))
        XCTAssertEqual(CountdownHint.click.text, L("Click to cancel"))
        XCTAssertNil(CountdownHint.none.text)
        XCTAssertEqual(CountdownHint(kind: .screenshot, escapeFromAnyApp: true), .pressEscape)
        XCTAssertEqual(CountdownHint(kind: .recording, escapeFromAnyApp: true), .pressEscape)
        XCTAssertEqual(CountdownHint(kind: .recording, escapeFromAnyApp: false), .click)
        XCTAssertEqual(CountdownHint(kind: .screenshot, escapeFromAnyApp: false), CountdownHint.none)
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

    private func click(_ panel: CountdownPanel, clickCount: Int = 1,
                       at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10),
                                             modifierFlags: [], timestamp: timestamp,
                                             windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: clickCount, pressure: 1) else {
            return XCTFail("could not synthesize a click")
        }
        panel.contentView?.mouseDown(with: event)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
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
        drainMainQueue()
        XCTAssertEqual(clicks, 1)

        panel.onClick = nil
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    /// A take's countdown is centered on the recorded area, so on a small
    /// area it opens right over Start Recording. The second press of a
    /// double-click on Start used to land on it and call the take off.
    func testTheRestOfADoubleClickDoesNotCallATakeOff() {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        var clicks = 0
        panel.onClick = { clicks += 1 }
        let shown: TimeInterval = 1_000
        panel.prepareToShow(remaining: 3, hint: .pressEscape, at: shown)

        click(panel, clickCount: 2, at: shown + 0.2)     // the double-click's second press
        click(panel, clickCount: 1, at: shown + 0.05)    // a press the system didn't pair
        click(panel, clickCount: 3, at: shown + 5)       // still part of a multi-click
        drainMainQueue()
        XCTAssertEqual(clicks, 0, "presses that belong to what was under the countdown must not cancel it")

        click(panel, clickCount: 1, at: shown + CountdownPanel.doubleClickGrace + 0.01)
        drainMainQueue()
        XCTAssertEqual(clicks, 1, "a deliberate click still calls the take off")
    }

    func testTheGraceNeverOutlastsASecond() {
        XCTAssertLessThanOrEqual(CountdownPanel.doubleClickGrace, 1,
                                 "a slow double-click setting must not leave a short countdown unclickable")
        XCTAssertGreaterThan(CountdownPanel.doubleClickGrace, 0)
    }

    /// Only what is drawn takes a click: the clear corners around the disc
    /// and the space beside a short hint don't.
    func testOnlyTheDiscAndTheHintAreClickable() throws {
        let content = CountdownContentView(caption: "Esc")
        let disc = content.countdown.frame
        let pill = try XCTUnwrap(content.caption).frame
        XCTAssertTrue(content.isClickTarget(NSPoint(x: disc.midX, y: disc.midY)), "the disc")
        XCTAssertTrue(content.isClickTarget(NSPoint(x: pill.midX, y: pill.midY)), "the hint")
        XCTAssertFalse(content.isClickTarget(NSPoint(x: disc.minX + 3, y: disc.maxY - 3)), "the disc's clear corner")
        XCTAssertFalse(content.isClickTarget(NSPoint(x: 2, y: pill.midY)), "beside a short hint")

        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        panel.onClick = {}
        let view = try XCTUnwrap(panel.contentView)
        let center = NSPoint(x: view.frame.midX, y: view.frame.maxY - 70)
        XCTAssertTrue(view.hitTest(center) === view)
        XCTAssertNil(view.hitTest(NSPoint(x: view.frame.minX + 1, y: view.frame.maxY - 1)))
    }

    /// The darkest and the lightest visible pixel of `rect` in `view`.
    private func brightness(of view: NSView, in rect: NSRect) throws -> (darkest: CGFloat, lightest: CGFloat) {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        var values: [CGFloat] = []
        for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
            for y in Int((view.bounds.height - rect.maxY) * scale)..<Int((view.bounds.height - rect.minY) * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.5 else { continue }
                values.append(color.brightnessComponent)
            }
        }
        return (try XCTUnwrap(values.min()), try XCTUnwrap(values.max()))
    }

    /// The countdown is chrome like the overlay's hint pills: dark unless the
    /// toolbar appearance is light, and readable on both.
    func testTheCountdownFollowsTheToolbarAppearance() throws {
        let disc = CountdownView(frame: NSRect(x: 0, y: 0, width: 140, height: 140))
        disc.remaining = 8
        let pill = CountdownCaptionView(text: "Press Esc to cancel")
        // Between the ring and the number, and before the first letter.
        let discBackground = NSRect(x: 65, y: 20, width: 10, height: 8)
        let pillBackground = NSRect(x: 4, y: 10, width: 5, height: 4)
        let number = NSRect(x: 45, y: 45, width: 50, height: 50)
        let letters = pill.bounds.insetBy(dx: 12, dy: 4)

        for appearance in [nil, HUDAppearance.dark.rawValue] {
            try withDefaults([HUDAppearance.defaultsKey: appearance]) {
                XCTAssertLessThan(try brightness(of: disc, in: discBackground).lightest, 0.05)
                XCTAssertLessThan(try brightness(of: pill, in: pillBackground).lightest, 0.05)
                XCTAssertGreaterThan(try brightness(of: disc, in: number).lightest, 0.95)
                XCTAssertGreaterThan(try brightness(of: pill, in: letters).lightest, 0.8)
            }
        }
        try withDefaults([HUDAppearance.defaultsKey: HUDAppearance.light.rawValue]) {
            XCTAssertGreaterThan(try brightness(of: disc, in: discBackground).darkest, 0.9)
            XCTAssertGreaterThan(try brightness(of: pill, in: pillBackground).darkest, 0.9)
            XCTAssertLessThan(try brightness(of: disc, in: number).darkest, 0.25)
            XCTAssertLessThan(try brightness(of: pill, in: letters).darkest, 0.4)
        }
    }

    func testThePanelShowsTheCount() {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        panel.update(remaining: 4)
        XCTAssertEqual(panel.remaining, 4)
    }

    /// The hint names only what works, and the countdown stays centered
    /// whatever its size.
    func testThePanelShowsTheHintItIsGiven() throws {
        let panel = CountdownPanel(centeredAt: NSPoint(x: 400, y: 300), on: nil)
        defer { panel.close() }
        var clicks = 0
        panel.onClick = { clicks += 1 }

        panel.prepareToShow(remaining: 5, hint: .click, at: 0)
        XCTAssertEqual(panel.caption, L("Click to cancel"))
        XCTAssertEqual(panel.remaining, 5)
        XCTAssertEqual(panel.frame.midX, 400, accuracy: 1)
        XCTAssertEqual(panel.frame.midY, 300, accuracy: 1)
        click(panel, at: 10)
        drainMainQueue()
        XCTAssertEqual(clicks, 1, "the new hint keeps the click that calls the take off")

        panel.prepareToShow(remaining: 5, hint: .none, at: 0)
        XCTAssertNil(panel.caption)
        XCTAssertEqual(panel.frame.size, NSSize(width: 140, height: 140), "just the disc")
        XCTAssertEqual(panel.frame.midX, 400, accuracy: 1)
        XCTAssertEqual(panel.frame.midY, 300, accuracy: 1)

        panel.prepareToShow(remaining: 5, hint: .pressEscape, at: 0)
        XCTAssertEqual(panel.caption, L("Press Esc to cancel"))
    }

    func testThePanelStaysOnItsScreen() throws {
        try XCTSkipIf(NSScreen.main == nil, "no main screen in this environment")
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = screen.frame
        for corner in [NSPoint(x: frame.minX, y: frame.minY), NSPoint(x: frame.maxX, y: frame.maxY)] {
            let panel = CountdownPanel(centeredAt: corner, on: screen)
            XCTAssertTrue(frame.contains(panel.frame), "\(panel.frame) leaves \(frame)")
            panel.prepareToShow(remaining: 3, hint: .none, at: 0)
            XCTAssertTrue(frame.contains(panel.frame), "\(panel.frame) leaves \(frame) after a new hint")
            panel.close()
        }
    }

    func testTheHintFitsLongTranslations() throws {
        let long = CountdownContentView(caption: "A megszakításhoz nyomd meg az Esc billentyűt")
        let caption = try XCTUnwrap(long.caption)
        XCTAssertGreaterThanOrEqual(long.frame.width, caption.frame.width)
        XCTAssertGreaterThan(caption.frame.width, 140)
        let short = CountdownContentView(caption: "Esc")
        XCTAssertEqual(short.frame.width, 140, "never narrower than the disc")
    }
}
