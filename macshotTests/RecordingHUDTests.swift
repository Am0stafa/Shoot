import Cocoa
import XCTest

/// The recording controls. They are built but never put on screen.
@MainActor
final class RecordingHUDTests: XCTestCase {

    private func makeHUD() -> (hud: RecordingHUDPanel, asked: () -> [TakeAction]) {
        let hud = RecordingHUDPanel()
        final class Log { var actions: [TakeAction] = [] }
        let log = Log()
        hud.onAction = { log.actions.append($0) }
        return (hud, { log.actions })
    }

    /// The controls of a take `seconds` long, wired like the app wires them:
    /// what they ask for goes through the guard, which asks back in the bar.
    private func makeGuardedHUD(recorded seconds: Int) -> (hud: RecordingHUDPanel, done: () -> [TakeAction]) {
        let (hud, _) = makeHUD()
        final class Log { var actions: [TakeAction] = [] }
        let log = Log()
        let takeGuard = TakeGuard { [weak hud] in hud?.show($0) }
        hud.onAction = {
            if takeGuard.allows($0, from: .click, recordedSeconds: TimeInterval(seconds), showsControls: true) { log.actions.append($0) }
        }
        hud.takeStarted()
        hud.update(elapsedSeconds: seconds)
        return (hud, { log.actions })
    }

    private func button(_ label: String, in hud: RecordingHUDPanel) throws -> NSButton {
        let buttons = (hud.contentView?.subviews ?? []).compactMap { $0 as? NSButton }
        return try XCTUnwrap(buttons.first { $0.accessibilityLabel() == label }, label)
    }

    /// The time, or the words standing in for it.
    private func status(of hud: RecordingHUDPanel) throws -> String {
        try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? NSTextField }.first).stringValue
    }

    // MARK: - Layout

    func testEveryControlHasItsOwnPlaceInTheBar() {
        let layout = RecordingHUDLayout()
        let controls = [layout.stop, layout.pause, layout.dot, layout.time, layout.restart, layout.discard, layout.dragZone]
        for (left, right) in zip(controls, controls.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX)
        }
        let bar = CGRect(x: 0, y: 0, width: layout.width, height: RecordingHUDLayout.height)
        XCTAssertTrue(controls.allSatisfy { bar.contains($0) })
        for button in [layout.stop, layout.pause, layout.restart, layout.discard] {
            XCTAssertEqual(button.size, CGSize(width: 24, height: 24))
        }
        // Where they have always been: a hand that knows the bar hits them.
        XCTAssertEqual(layout.stop.minX, 6)
        XCTAssertEqual(layout.pause.minX, 32)
        XCTAssertTrue(layout.dragZone.contains(layout.handle))
        XCTAssertFalse(layout.message(upTo: layout.discard).intersects(layout.discard), "clickable while the bar asks")
        XCTAssertFalse(layout.message(upTo: layout.restart).intersects(layout.restart))
    }

    /// The bar never resizes during a take, so the longest time must fit.
    func testTheTimeFitsForTakesOfManyHours() {
        let font = UIFonts.monospacedDigit(ofSize: 13, weight: .semibold)
        let text = RecordingTimeText.string(seconds: 999 * 60 + 59)
        XCTAssertEqual(text, "999:59")
        XCTAssertLessThanOrEqual((text as NSString).size(withAttributes: [.font: font]).width + 4,
                                 RecordingHUDLayout().time.width, "a label insets its text by 2 points a side")
    }

    // MARK: - Starting

    func testTheBarSaysStartingUntilTheTakeIsRecorded() throws {
        let (hud, asked) = makeHUD()
        defer { hud.close() }
        hud.prepareForTake()
        XCTAssertEqual(try status(of: hud), L("Starting…"))
        let pause = try button(L("Pause"), in: hud)
        XCTAssertFalse(pause.isEnabled, "nothing to pause yet")
        XCTAssertTrue(try button(L("Restart Recording"), in: hud).isHidden)

        // The clock starts with the stream, before the first frame.
        hud.update(elapsedSeconds: 1)
        XCTAssertEqual(try status(of: hud), L("Starting…"))

        hud.takeStarted()
        XCTAssertEqual(try status(of: hud), "00:01")
        XCTAssertTrue(pause.isEnabled)
        XCTAssertFalse(try button(L("Restart Recording"), in: hud).isHidden)
        pause.performClick(nil)
        XCTAssertEqual(asked(), [.togglePause])
    }

    func testARestartedTakeStartsFromScratch() throws {
        let (hud, _) = makeHUD()
        defer { hud.close() }
        hud.takeStarted()
        hud.update(elapsedSeconds: 75)
        hud.setPaused(true)
        XCTAssertEqual(try status(of: hud), "01:15")
        XCTAssertNoThrow(try button(L("Resume"), in: hud))

        hud.prepareForTake()
        XCTAssertEqual(try status(of: hud), L("Starting…"))
        hud.takeStarted()
        XCTAssertEqual(try status(of: hud), "00:00")
        XCTAssertNoThrow(try button(L("Pause"), in: hud), "the new take isn't paused")
    }

    // MARK: - Restart and Discard

    private let givingUp: KeyValuePairs<TakeAction, (button: String, question: String)> = [
        .restart: ("Restart Recording", "Restart?"), .discard: ("Discard Recording", "Discard?"),
    ]

    func testAShortTakeIsGivenUpWithOneClick() throws {
        for (action, texts) in givingUp {
            let (hud, done) = makeGuardedHUD(recorded: 30)
            defer { hud.close() }
            try button(L(texts.button), in: hud).performClick(nil)
            XCTAssertEqual(done(), [action])
        }
    }

    func testALongTakeAsksForASecondClickInsideTheBar() throws {
        for (action, texts) in givingUp {
            let (hud, done) = makeGuardedHUD(recorded: 31)
            defer { hud.close() }
            let asked = try button(L(texts.button), in: hud)
            let place = asked.frame
            asked.performClick(nil)
            XCTAssertEqual(done(), [], "31 seconds of work are not thrown away by a slip")
            XCTAssertEqual(try status(of: hud), L(texts.question))
            XCTAssertNotNil(hud.hintText)
            XCTAssertFalse(hud.canBecomeKey, "the question must not take the keyboard from the app being recorded")
            XCTAssertEqual(asked.contentTintColor, .systemRed)
            XCTAssertFalse(asked.isHidden, "the answer is a click on the same button")
            XCTAssertEqual(asked.frame, place)

            // The clock goes on without answering for the user.
            hud.update(elapsedSeconds: 32)
            XCTAssertEqual(try status(of: hud), L(texts.question))
            asked.performClick(nil)
            XCTAssertEqual(done(), [action])
            XCTAssertEqual(try status(of: hud), "00:32")
            XCTAssertNil(hud.hintText)
        }
    }

    func testDoingAnythingElseTakesTheQuestionBack() throws {
        let (hud, done) = makeGuardedHUD(recorded: 600)
        defer { hud.close() }
        let discard = try button(L("Discard Recording"), in: hud)
        discard.performClick(nil)
        try button(L("Pause"), in: hud).performClick(nil)
        XCTAssertEqual(try status(of: hud), "10:00")
        discard.performClick(nil)
        XCTAssertEqual(done(), [.togglePause], "the first click after that asks again")
    }

    // MARK: - The line next to the bar

    func testTheHintStaysOnTheScreenAndOffTheBar() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let bar = NSSize(width: RecordingHUDLayout().width, height: RecordingHUDLayout.height)
        let places = [
            NSRect(origin: NSPoint(x: 600, y: 400), size: bar),
            NSRect(origin: NSPoint(x: 1440 - bar.width - 4, y: 875 - bar.height - 4), size: bar),
            NSRect(origin: NSPoint(x: 4, y: 4), size: bar),
        ]
        for place in places {
            let hint = NSRect(origin: RecordingHUDHintPanel.origin(for: place, in: screen), size: RecordingHUDHintPanel.size)
            XCTAssertTrue(screen.contains(hint), "\(place)")
            XCTAssertFalse(hint.intersects(place), "\(place)")
        }
        XCTAssertGreaterThan(RecordingHUDHintPanel.origin(for: places[0], in: screen).y, places[0].maxY)
        XCTAssertLessThan(RecordingHUDHintPanel.origin(for: places[1], in: screen).y, places[1].minY,
                          "no room above a bar at the top of the screen")
    }
}
