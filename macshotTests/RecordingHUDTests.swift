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

    private func hiddenApps(in hud: RecordingHUDPanel) throws -> RecordingHiddenAppsView {
        try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? RecordingHiddenAppsView }.first)
    }

    private func microphone(in hud: RecordingHUDPanel) throws -> RecordingMicrophoneView {
        try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? RecordingMicrophoneView }.first)
    }

    // MARK: - Layout

    func testEveryControlHasItsOwnPlaceInTheBar() {
        let layouts = [false, true].flatMap { microphone in
            [false, true].map { RecordingHUDLayout(showsMicrophone: microphone, showsHiddenApps: $0) }
        }
        for layout in layouts {
            let controls = [layout.stop, layout.pause, layout.flag, layout.notes, layout.dot, layout.time, layout.microphone,
                            layout.hiddenApps, layout.restart, layout.discard, layout.dragZone].compactMap { $0 }
            for (left, right) in zip(controls, controls.dropFirst()) {
                XCTAssertLessThanOrEqual(left.maxX, right.minX)
            }
            let bar = CGRect(x: 0, y: 0, width: layout.width, height: RecordingHUDLayout.height)
            XCTAssertTrue(controls.allSatisfy { bar.contains($0) })
            for button in [layout.stop, layout.pause, layout.flag, layout.notes, layout.restart, layout.discard] {
                XCTAssertEqual(button.size, CGSize(width: 24, height: 24))
            }
            // Where they have always been: a hand that knows the bar hits them.
            XCTAssertEqual(layout.stop.minX, 6)
            XCTAssertEqual(layout.pause.minX, 32)
            XCTAssertTrue(layout.dragZone.contains(layout.handle))
            XCTAssertFalse(layout.message(upTo: layout.discard).intersects(layout.discard), "clickable while the bar asks")
            XCTAssertFalse(layout.message(upTo: layout.restart).intersects(layout.restart))
        }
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

    /// They have nothing to do with the take, so they open before it records
    /// anything.
    func testTheBarOpensTheSpeakerNotes() throws {
        let (hud, asked) = makeHUD()
        defer { hud.close() }
        var requests = 0
        hud.onSpeakerNotes = { requests += 1 }
        hud.prepareForTake()
        let notes = try button(L("Speaker Notes"), in: hud)
        notes.performClick(nil)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(asked(), [])
        let closed = notes.contentTintColor
        hud.areNotesOpen = true
        XCTAssertNotEqual(notes.contentTintColor, closed, "it shows that they are open")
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

    /// Nobody can have read the question in the middle of a double-click.
    func testTheEndOfADoubleClickIsNoAnswer() throws {
        for (action, texts) in givingUp {
            // A button takes only the first made-up press, so each has its own.
            for clicks in 1...2 {
                let (hud, done) = makeGuardedHUD(recorded: 31)
                defer { hud.close() }
                let asked = try button(L(texts.button), in: hud)
                asked.performClick(nil)
                XCTAssertEqual(try status(of: hud), L(texts.question))

                let place = asked.convert(NSPoint(x: asked.bounds.midX, y: asked.bounds.midY), to: nil)
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: hud.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
                }
                // A button waits for the release, which is on its way already.
                NSApplication.shared.postEvent(try event(.leftMouseUp), atStart: false)
                asked.mouseDown(with: try event(.leftMouseDown))
                NSApplication.shared.discardEvents(matching: .any, before: nil)
                XCTAssertEqual(done(), clicks == 1 ? [action] : [])
            }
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

    // MARK: - Microphone

    private let silence = MicrophoneState(isSilent: true)

    func testTheMicrophoneIsThereOnlyForATakeThatRecordsOne() throws {
        let (hud, _) = makeHUD()
        defer { hud.close() }
        let microphone = try microphone(in: hud)
        hud.takeStarted()
        XCTAssertTrue(microphone.isHidden)

        hud.showsMicrophone = true
        hud.prepareForTake()
        XCTAssertTrue(microphone.isHidden, "the word that stands in for the time needs the room")
        hud.takeStarted()
        XCTAssertFalse(microphone.isHidden)
        XCTAssertEqual(microphone.frame, hud.layout.microphone)
        XCTAssertEqual(hud.frame.width, hud.layout.width)
    }

    /// The glyph tells for as long as it lasts. The words next to the bar
    /// come by themselves only once: a presenter may stay silent on purpose.
    func testTheBarSaysOncePerTakeThatTheMicrophoneIsSilent() throws {
        let (hud, _) = makeHUD()
        defer { hud.close() }
        hud.showsMicrophone = true
        let microphone = try microphone(in: hud)
        for take in 1...2 {
            hud.prepareForTake()
            hud.takeStarted()
            XCTAssertFalse(microphone.isSilent, "take \(take)")
            hud.update(microphone: silence)
            XCTAssertTrue(microphone.isSilent)
            XCTAssertEqual(hud.hintText, L("No sound from the microphone"), "take \(take)")
            XCTAssertEqual(microphone.accessibilityLabel(), L("No sound from the microphone"))

            hud.update(microphone: MicrophoneState(level: 0.6))
            XCTAssertFalse(microphone.isSilent)
            XCTAssertNil(hud.hintText, "it is no longer true")
            hud.update(microphone: silence)
            XCTAssertTrue(microphone.isSilent)
            XCTAssertNil(hud.hintText)
        }
    }

    func testTheWarningWaitsForAQuestionToBeAnswered() throws {
        let (hud, _) = makeGuardedHUD(recorded: 600)
        defer { hud.close() }
        hud.showsMicrophone = true
        try button(L("Discard Recording"), in: hud).performClick(nil)
        let question = hud.hintText
        hud.update(microphone: silence)
        XCTAssertEqual(hud.hintText, question)
        XCTAssertNotNil(question)
        try button(L("Pause"), in: hud).performClick(nil)
        hud.update(microphone: silence)
        XCTAssertEqual(hud.hintText, L("No sound from the microphone"))
    }

    // MARK: - Hidden apps

    func testTheBarCountsTheAppsATakeLeavesOut() throws {
        let (hud, _) = makeHUD()
        defer { hud.close() }
        let apps = try hiddenApps(in: hud)
        hud.takeStarted()
        XCTAssertTrue(apps.isHidden, "the user has none on the list")

        hud.showsHiddenApps = true
        hud.prepareForTake()
        XCTAssertTrue(apps.isHidden, "the word that stands in for the time needs the room")
        hud.takeStarted()
        XCTAssertFalse(apps.isHidden)
        XCTAssertEqual(apps.frame, hud.layout.hiddenApps)
        XCTAssertEqual(apps.accessibilityLabel(), L("None of the apps you never record is open."))

        hud.update(exclusions: TakeExclusionState(hiddenApps: ["Mail", "Chat"]))
        XCTAssertEqual(apps.accessibilityLabel(), String(format: L("Not recorded: %@"), "“Mail”, “Chat”"))
        XCTAssertEqual(apps.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, ["2"])
        XCTAssertNil(hud.hintText, "nothing to worry about")
    }

    func testTheBarSaysOnceWhatItCannotLeaveOut() throws {
        let (hud, _) = makeHUD()
        defer { hud.close() }
        hud.takeStarted()
        let warning = TakeExclusionState.Warning.audible(["Chat"])
        hud.showMomentMarked(for: 60)
        hud.update(exclusions: TakeExclusionState(hiddenApps: ["Chat"], warning: warning))
        XCTAssertEqual(hud.hintText, L("Moment marked"), "it waits for the line to be free")
        try button(L("Pause"), in: hud).performClick(nil)
        hud.update(elapsedSeconds: 1)
        XCTAssertEqual(hud.hintText, warning.text)

        try button(L("Pause"), in: hud).performClick(nil)
        hud.update(elapsedSeconds: 2)
        XCTAssertNil(hud.hintText, "said once")
        XCTAssertEqual(try hiddenApps(in: hud).accessibilityLabel(), warning.text, "whoever points at it can read it again")

        hud.update(exclusions: TakeExclusionState(warning: .withheldWindow))
        XCTAssertEqual(hud.hintText, TakeExclusionState.Warning.withheldWindow.text)
        hud.update(exclusions: TakeExclusionState())
        XCTAssertNil(hud.hintText, "no longer true")
    }

    /// The take is paused and only the user can go on with it, so the bar
    /// goes back to saying why after anything else it says.
    func testABlockedTakeSaysWhyUntilItGoesOn() throws {
        let (hud, _) = makeGuardedHUD(recorded: 600)
        defer { hud.close() }
        let blocked = TakeExclusionState(hiddenApps: ["Mail"], warning: .blocked(["Mail"]))
        hud.update(exclusions: blocked)
        hud.setPaused(true)
        XCTAssertEqual(hud.hintText, blocked.warning?.text)
        hud.update(microphone: silence)
        XCTAssertEqual(hud.hintText, blocked.warning?.text)

        try button(L("Discard Recording"), in: hud).performClick(nil)
        XCTAssertNotEqual(hud.hintText, blocked.warning?.text, "the question comes first")
        try button(L("Resume"), in: hud).performClick(nil)
        XCTAssertEqual(hud.hintText, blocked.warning?.text)

        hud.update(exclusions: TakeExclusionState(hiddenApps: ["Mail"]))
        XCTAssertNil(hud.hintText)
        hud.update(exclusions: blocked)
        hud.prepareForTake()
        XCTAssertNil(hud.hintText, "that take is gone")
    }

    // MARK: - Mark Moment

    /// The flag is used while presenting: the bar says that the moment is
    /// marked, for as long as that is news.
    func testMarkingAMomentIsConfirmedForAnInstant() async throws {
        let (hud, asked) = makeHUD()
        defer { hud.close() }
        hud.prepareForTake()
        let flag = try button(L("Mark Moment"), in: hud)
        XCTAssertFalse(flag.isEnabled, "nothing is recorded yet")
        hud.takeStarted()
        let usualColor = flag.contentTintColor
        flag.performClick(nil)
        XCTAssertEqual(asked(), [.markMoment])
        XCTAssertNil(hud.hintText, "the click only asks")

        hud.showMomentMarked(for: 60)
        XCTAssertEqual(hud.hintText, L("Moment marked"))
        XCTAssertNotEqual(flag.contentTintColor, usualColor)
        hud.prepareForTake()
        XCTAssertNil(hud.hintText, "that take is gone")
        XCTAssertEqual(flag.contentTintColor, usualColor)

        hud.takeStarted()
        hud.showMomentMarked(for: 0.05)
        XCTAssertNotNil(hud.hintText)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while hud.hintText != nil || flag.contentTintColor != usualColor {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("still shown") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - The line next to the bar

    /// "Paused: … can't be left out of the recording. Hide it, then resume." was cut
    /// off before it said what to do, with a long name or in most languages.
    func testALongHintGetsASecondLine() throws {
        let hint = RecordingHUDHintPanel()
        defer { hint.close() }
        let pill = try XCTUnwrap(hint.contentView?.subviews.first), label = try XCTUnwrap(pill.subviews.first as? NSTextField)
        let above = NSRect(x: 500, y: 100, width: 300, height: 40), screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        hint.place(nextTo: above, in: screen)
        hint.show("Pause")
        let line = pill.frame
        XCTAssertEqual(line.minY, 0, "next to the bar")
        XCTAssertEqual(line.midX, hint.frame.width / 2, accuracy: 1)

        let long = String(format: L("Paused: %@ can't be left out of the recording. Hide it, then resume."),
                          TakeExclusionState.quoted(["Remote Desktop Connection Manager", "Password Manager for Teams"]))
        hint.show(long)
        XCTAssertEqual(pill.frame.height, line.height + 14, accuracy: 2)
        XCTAssertTrue(hint.contentLayoutRect.contains(pill.frame), "\(pill.frame)")
        let whole = (long as NSString).boundingRect(with: NSSize(width: label.frame.width - 4, height: 1000),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: try XCTUnwrap(label.font)])
        XCTAssertLessThanOrEqual(whole.height, label.frame.height + 0.5, "all of it can be read")
        XCTAssertEqual(pill.frame.minY, 0)

        hint.place(nextTo: NSRect(x: 500, y: 830, width: 300, height: 40), in: screen)
        XCTAssertEqual(pill.frame.maxY, RecordingHUDHintPanel.size.height, "below the bar, and still next to it")
        hint.show("Pause")
        XCTAssertEqual(pill.frame.height, line.height)
        XCTAssertEqual(pill.frame.maxY, RecordingHUDHintPanel.size.height)
    }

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
