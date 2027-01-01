import Carbon
import Cocoa
import XCTest

/// macshot's shortcuts while its menu bar menu is open: the key goes to the
/// menu instead of the Carbon hotkeys.
@MainActor
final class StatusMenuHotkeysTests: XCTestCase {

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared  // sends the items' actions
    }

    override func tearDown() {
        HotkeyManager.shared.unregisterAll()
        super.tearDown()
    }

    private final class Clicks: NSObject {
        private(set) var count = 0
        @objc func capture() { count += 1 }
    }

    /// Every slot unbound except the given ones.
    private func withChords(_ chords: [HotkeyManager.HotkeySlot: (key: Int, modifiers: Int)], _ body: () throws -> Void) rethrows {
        var defaults: [String: Any?] = [:]
        for slot in HotkeyManager.HotkeySlot.allCases {
            defaults.updateValue(chords[slot]?.key, forKey: slot.keyCodeKey)
            defaults.updateValue(chords[slot]?.modifiers, forKey: slot.modifiersKey)
            defaults.updateValue(chords[slot] == nil, forKey: slot.disabledKey)
        }
        try withDefaults(defaults, body)
    }

    private func press(_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags, in menu: NSMenu) throws -> Bool {
        let character = try XCTUnwrap(KeyboardShortcutMatcher.currentLayoutCharacter(for: UInt32(keyCode)))
        return menu.performKeyEquivalent(with: TestKeyEvent.keyDown(characters: character, keyCode: UInt16(keyCode),
                                                                    modifiers: modifiers))
    }

    func testAShortcutWithoutAnItemRunsFromTheOpenMenu() throws {
        let hyper = controlKey | shiftKey | cmdKey
        try withChords([.captureArea: (kVK_ANSI_X, shiftKey | cmdKey), .clearHistory: (kVK_ANSI_K, hyper),
                        .pinFromClipboard: (kVK_ANSI_J, hyper), .quickCapture: (kVK_ANSI_L, 0), .markMoment: (kVK_ANSI_M, hyper)]) {
            var ran: [HotkeyManager.HotkeySlot] = []
            let hotkeys = StatusMenuHotkeys { ran.append($0) }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let clicks = Clicks()
            let captureArea = NSMenuItem(title: "Capture Area", action: #selector(Clicks.capture), keyEquivalent: "")
            captureArea.target = clicks
            HotkeyManager.applyMenuShortcut(for: .captureArea, to: captureArea)
            menu.addItem(captureArea)
            hotkeys.addHiddenItems(to: menu, refused: [.pinFromClipboard])

            XCTAssertEqual(menu.items.filter { !$0.isHidden }, [captureArea], "nothing is added to what the menu shows")
            XCTAssertTrue(try press(kVK_ANSI_K, [.control, .shift, .command], in: menu))
            XCTAssertEqual(ran, [.clearHistory])

            XCTAssertTrue(try press(kVK_ANSI_X, [.shift, .command], in: menu))
            XCTAssertEqual(clicks.count, 1, "the visible item keeps its own shortcut")

            XCTAssertFalse(try press(kVK_ANSI_J, [.control, .shift, .command], in: menu), "macOS refused this chord")
            XCTAssertFalse(try press(kVK_ANSI_L, [], in: menu), "a plain letter is no shortcut")
            XCTAssertFalse(try press(kVK_ANSI_M, [.control, .shift, .command], in: menu), "there is no take to act on")
            XCTAssertEqual(ran, [.clearHistory])
        }
    }

    func testTheHotkeysAreOffOnlyWhileTheMenuIsOpen() {
        let manager = HotkeyManager.shared
        let hotkeys = StatusMenuHotkeys()
        let menu = NSMenu()
        hotkeys.menuWillOpen(menu)
        XCTAssertTrue(manager.isSuspended)
        hotkeys.menuDidClose(NSMenu())
        XCTAssertTrue(manager.isSuspended, "a submenu closed")
        hotkeys.menuDidClose(menu)
        XCTAssertFalse(manager.isSuspended)
    }

    func testAShortcutBeingRecordedInSettingsKeepsThemOff() {
        let manager = HotkeyManager.shared
        manager.suspend()
        defer { manager.resume() }
        let hotkeys = StatusMenuHotkeys()
        let menu = NSMenu()
        hotkeys.menuWillOpen(menu)
        hotkeys.menuDidClose(menu)
        XCTAssertTrue(manager.isSuspended, "Settings turns them back on when it is done")
    }
}
