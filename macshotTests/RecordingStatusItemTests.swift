import Cocoa
import XCTest

/// The menu bar item during a take, on an ordinary button: it is all that
/// shows the take when the recording controls are hidden.
@MainActor
final class RecordingStatusItemTests: XCTestCase {

    private final class Log { var actions: [TakeAction] = [] }

    private func color(of button: NSButton) -> NSColor? {
        guard button.attributedTitle.length > 0 else { return nil }
        return button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title }, title)
    }

    func testTheElapsedTimeShowsOnceSomethingIsRecorded() {
        let button = NSButton()
        let item = RecordingStatusItem(button: button) { _ in }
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
        let item = RecordingStatusItem(button: button) { _ in }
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
        let statusItem = RecordingStatusItem(button: NSButton()) { log.actions.append($0) }

        let starting = statusItem.makeMenu()
        XCTAssertFalse(try item(L("Pause"), in: starting).isEnabled)
        XCTAssertFalse(try item(L("Restart Recording"), in: starting).isEnabled)
        XCTAssertTrue(try item(L("Discard Recording"), in: starting).isEnabled)
        XCTAssertTrue(try item(L("Stop Recording"), in: starting).isEnabled)

        statusItem.takeStarted()
        let running = statusItem.makeMenu()
        XCTAssertTrue(running.items.allSatisfy { $0.isSeparatorItem || $0.isEnabled })
        for entry in running.items where !entry.isSeparatorItem {
            _ = entry.target?.perform(entry.action, with: entry)
        }
        XCTAssertEqual(Set(log.actions), [.stop, .togglePause, .restart, .discard])

        statusItem.setPaused(true)
        XCTAssertNoThrow(try item(L("Resume"), in: statusItem.makeMenu()))
    }

    /// The same button is the ordinary menu bar item again after the take.
    func testTheButtonGoesBackToWhatItWas() {
        let button = NSButton()
        button.font = .menuBarFont(ofSize: 0)
        button.imagePosition = .imageOnly
        button.toolTip = "before"
        button.sendAction(on: .leftMouseDown)
        let font = button.font

        let item = RecordingStatusItem(button: button) { _ in }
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
