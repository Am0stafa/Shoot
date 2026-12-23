import Cocoa

/// Lets macshot's shortcuts work while its menu bar menu is open.
///
/// An open menu runs an event loop of its own that never delivers Carbon
/// hotkeys, so a capture chord did nothing. While the menu is open they are
/// suspended instead, and the keystroke reaches the menu, whose items carry
/// the same chords. An action without an item gets a hidden one. The menu
/// closes before an item's action runs, so it is never in the capture.
@MainActor
final class StatusMenuHotkeys: NSObject {

    private let run: @MainActor (HotkeyManager.HotkeySlot) -> Void
    /// The menu that suspended the hotkeys. Not whether the current status
    /// menu closed: it can be rebuilt while the old one is still open, and the
    /// hotkeys would stay off.
    private var suspendingMenu: NSMenu?

    init(run: @escaping @MainActor (HotkeyManager.HotkeySlot) -> Void = { HotkeyManager.shared.trigger($0) }) {
        self.run = run
    }

    /// Call once `menu` has all its visible items.
    func addHiddenItems(to menu: NSMenu, refused: Set<HotkeyManager.HotkeySlot>? = nil) {
        // These act on a running take, which has a menu of its own.
        let left = (refused ?? HotkeyManager.shared.failedSlots).union(HotkeyManager.takeSlots.map(\.key))
        for slot in HotkeyManager.HotkeySlot.allCases where !left.contains(slot) {
            let (keyCode, modifiers) = HotkeyManager.readHotkey(for: slot)
            guard modifiers != 0 || HotkeyManager.isFunctionKey(keyCode),
                  let chord = HotkeyManager.menuKeyEquivalent(for: slot),
                  !menu.items.contains(where: { Self.item($0, has: chord) }) else { continue }
            let item = NSMenuItem(title: slot.label, action: #selector(runSlot(_:)), keyEquivalent: "")
            item.target = self
            item.tag = slot.rawValue
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            HotkeyManager.applyMenuShortcut(for: slot, to: item)
            menu.addItem(item)
        }
    }

    private static func item(_ item: NSMenuItem, has chord: (key: String, modifiers: NSEvent.ModifierFlags)) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        return item.keyEquivalent == chord.key
            && item.keyEquivalentModifierMask.intersection(relevant) == chord.modifiers
    }

    @objc private func runSlot(_ sender: NSMenuItem) {
        guard let slot = HotkeyManager.HotkeySlot(rawValue: sender.tag) else { return }
        run(slot)
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Settings suspends them too, while it records a shortcut, and turns
        // them back on itself.
        guard !HotkeyManager.shared.isSuspended else { return }
        HotkeyManager.shared.suspend()
        suspendingMenu = menu
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === suspendingMenu else { return }
        suspendingMenu = nil
        HotkeyManager.shared.resume()
    }
}
