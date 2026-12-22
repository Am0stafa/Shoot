import Cocoa
import XCTest

/// The menu bar item during a take, on an ordinary button: it is all that
/// shows the take when the recording controls are hidden.
@MainActor
final class RecordingStatusItemTests: XCTestCase {

    private final class Log {
        var actions: [TakeAction] = []
        var sources: [TakeActionSource] = []
    }

    private func color(of button: NSButton) -> NSColor? {
        guard button.attributedTitle.length > 0 else { return nil }
        return button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title }, title)
    }

    private func choose(_ item: NSMenuItem) {
        _ = item.target?.perform(item.action, with: item)
    }

    func testTheElapsedTimeShowsOnceSomethingIsRecorded() {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _, _ in }
        XCTAssertEqual(button.title, "", "a running clock would say the take has begun")
        XCTAssertNotNil(button.image)

        item.takeStarted()
        XCTAssertEqual(button.title, " 00:00")
        item.update(elapsedSeconds: 754)
        XCTAssertEqual(button.title, " 12:34")

        item.prepareForTake()
        XCTAssertEqual(button.title, "", "starting over")
    }

    func testTheTimeIsOrangeOnlyWhilePaused() {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _, _ in }
        item.takeStarted()
        item.update(elapsedSeconds: 5)
        XCTAssertNotEqual(color(of: button), .systemOrange)
        item.setPaused(true)
        XCTAssertEqual(button.title, " 00:05")
        XCTAssertEqual(color(of: button), .systemOrange)
        item.setPaused(false)
        XCTAssertNotEqual(color(of: button), .systemOrange)
    }

    func testTheMenuOffersWhatTheTakeAllowsAndAsksForIt() throws {
        let log = Log()
        let statusItem = RecordingStatusItem(button: NSButton()) { action, _ in log.actions.append(action) }

        let starting = statusItem.makeMenu()
        XCTAssertFalse(try item(L("Pause"), in: starting).isEnabled)
        XCTAssertFalse(try item(L("Mark Moment"), in: starting).isEnabled)
        XCTAssertFalse(try item(L("Restart Recording"), in: starting).isEnabled)
        XCTAssertTrue(try item(L("Discard Recording"), in: starting).isEnabled)
        XCTAssertTrue(try item(L("Stop Recording"), in: starting).isEnabled)

        statusItem.takeStarted()
        let running = statusItem.makeMenu()
        XCTAssertTrue(running.items.allSatisfy { $0.isSeparatorItem || $0.isEnabled })
        for entry in running.items where !entry.isSeparatorItem { choose(entry) }
        XCTAssertEqual(Set(log.actions), [.stop, .togglePause, .markMoment, .restart, .discard])

        statusItem.setPaused(true)
        XCTAssertNoThrow(try item(L("Resume"), in: statusItem.makeMenu()))
    }

    func testTheMenuOpensTheSpeakerNotes() throws {
        let log = Log()
        var requests = 0
        let statusItem = RecordingStatusItem(button: NSButton(), onSpeakerNotes: { requests += 1 }) { action, _ in log.actions.append(action) }
        let row = try item(L("Speaker Notes"), in: statusItem.makeMenu())
        XCTAssertEqual(row.state, .off)
        choose(row)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(log.actions, [])
        statusItem.areNotesOpen = true
        XCTAssertEqual(try item(L("Speaker Notes"), in: statusItem.makeMenu()).state, .on)
    }

    /// The status menu's own rows can't be reached during a take.
    func testTheMenuEndsWithRowsThatAreNotAboutTheTake() throws {
        let statusItem = RecordingStatusItem(button: NSButton()) { _, _ in }
        let count = statusItem.makeMenu().items.count
        XCTAssertEqual(statusItem.makeMenu().items.last?.isSeparatorItem, false)
        statusItem.extraItems = { [NSMenuItem(title: "Pins", action: nil, keyEquivalent: "")] }
        let items = statusItem.makeMenu().items
        XCTAssertEqual(items.count, count + 2)
        XCTAssertTrue(items[count].isSeparatorItem)
        XCTAssertEqual(items.last?.title, "Pins")
    }

    /// One slip in the menu must not cost a long take: Restart and Discard
    /// only open another row then, and that one does it.
    func testALongTakeIsGivenUpFromTheMenuWithASecondClick() throws {
        let log = Log()
        let statusItem = RecordingStatusItem(button: NSButton()) { action, source in
            log.actions.append(action)
            log.sources.append(source)
        }
        statusItem.takeStarted()
        let givingUp = [L("Restart Recording"), L("Discard Recording")]

        statusItem.update(elapsedSeconds: 30)
        let short = statusItem.makeMenu()
        for title in givingUp {
            let row = try item(title, in: short)
            XCTAssertNil(row.submenu)
            choose(row)
        }
        XCTAssertEqual(log.sources, [.click, .click], "it may be long by the time it is chosen, and then it asks")

        log.actions = []
        log.sources = []
        statusItem.update(elapsedSeconds: 31)
        let long = statusItem.makeMenu()
        for title in givingUp {
            let rows = try XCTUnwrap(try item(title, in: long).submenu, title).items
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(rows[0].isEnabled)
            XCTAssertEqual(rows[0].keyEquivalent, "", "one key press in the open menu must not do it")
            choose(rows[0])
        }
        XCTAssertEqual(log.actions, [.restart, .discard])
        XCTAssertEqual(log.sources, [.secondClick, .secondClick])
        XCTAssertNil(try item(L("Stop Recording"), in: long).submenu)
    }

    /// With the controls hidden, this is where a shortcut asks.
    func testTheItemShowsTheQuestionALongTakeAsks() throws {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _, _ in }
        item.takeStarted()
        item.update(elapsedSeconds: 600)
        let usual = button.toolTip
        var confirmation = TakeConfirmation()
        XCTAssertEqual(confirmation.decide(.discard, from: .shortcut, recordedSeconds: 600, showsControls: false, at: 0), .ask)
        item.show(confirmation.question)
        item.update(elapsedSeconds: 601)
        XCTAssertEqual(button.title, " " + L("Discard?"))
        XCTAssertEqual(color(of: button), .systemRed)
        XCTAssertEqual(button.toolTip, confirmation.question?.instruction)

        item.show(nil)
        XCTAssertEqual(button.title, " 10:01")
        XCTAssertNotEqual(color(of: button), .systemRed)
        XCTAssertEqual(button.toolTip, usual)
    }

    /// With the controls hidden, this is also where a silent microphone shows.
    func testASilentMicrophoneShowsBesideTheTime() {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _, _ in }
        let usual = button.toolTip
        let silence = MicrophoneState(isSilent: true)
        item.update(microphone: silence)
        XCTAssertEqual(button.title, "", "nothing is recorded yet")
        XCTAssertEqual(button.toolTip, usual)

        item.takeStarted()
        item.update(elapsedSeconds: 7)
        XCTAssertTrue(button.title.hasPrefix(" 00:07"))
        XCTAssertTrue(button.attributedTitle.containsAttachments)
        XCTAssertEqual(button.toolTip, L("No sound from the microphone"))

        var confirmation = TakeConfirmation()
        XCTAssertEqual(confirmation.decide(.restart, from: .shortcut, recordedSeconds: 60, showsControls: false, at: 0), .ask)
        item.show(confirmation.question)
        XCTAssertEqual(button.title, " " + L("Restart?"), "a question waits for an answer; the warning can wait")
        item.show(nil)
        XCTAssertTrue(button.attributedTitle.containsAttachments)

        item.update(microphone: MicrophoneState(level: 0.4))
        XCTAssertEqual(button.title, " 00:07")
        XCTAssertFalse(button.attributedTitle.containsAttachments)
        XCTAssertEqual(button.toolTip, usual)
    }

    /// And where a take that can't leave something out says so.
    func testAWarningAboutHiddenAppsShowsBesideTheTime() throws {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _, _ in }
        let usual = button.toolTip
        XCTAssertFalse(item.makeMenu().items.contains { !$0.isEnabled && $0.action == nil && !$0.isSeparatorItem })
        let audible = TakeExclusionState(hiddenApps: ["Mail", "Chat"], warning: .audible(["Chat"]))
        item.update(exclusions: audible)
        item.takeStarted()
        XCTAssertTrue(button.attributedTitle.containsAttachments)
        XCTAssertEqual(button.toolTip, audible.warning?.menuBarText)
        let count = try self.item(String(format: L("Hidden apps: %d"), 2), in: item.makeMenu())
        XCTAssertFalse(count.isEnabled, "it only tells")

        item.update(exclusions: TakeExclusionState(hiddenApps: ["Mail"]))
        XCTAssertEqual(button.title, " 00:00")
        XCTAssertFalse(button.attributedTitle.containsAttachments)
        XCTAssertEqual(button.toolTip, usual)

        item.update(exclusions: audible)
        item.prepareForTake()
        item.takeStarted()
        XCTAssertFalse(button.attributedTitle.containsAttachments, "that take is gone")
    }

    /// The same button is the ordinary menu bar item again after the take.
    func testTheButtonGoesBackToWhatItWas() {
        let button = NSButton()
        button.font = .menuBarFont(ofSize: 0)
        button.imagePosition = .imageOnly
        button.toolTip = "before"
        button.sendAction(on: .leftMouseDown)
        let font = button.font

        let item = RecordingStatusItem(button: button) { _, _ in }
        item.takeStarted()
        item.setPaused(true)
        item.end()

        XCTAssertEqual(button.title, "")
        XCTAssertEqual(button.font, font)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.toolTip, "before")
        XCTAssertNil(button.target)
        XCTAssertNil(button.action)
        XCTAssertEqual(NSEvent.EventTypeMask(rawValue: UInt64(button.sendAction(on: []))), .leftMouseDown)
    }
}
