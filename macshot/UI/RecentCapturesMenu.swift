import Cocoa

/// The Recent Captures submenu of the menu bar menu.
@MainActor
enum RecentCapturesMenu {

    /// An unlimited history would make a menu longer than the screen, with a
    /// thumbnail for every row. The history panel has the rest.
    static let maximumEntries = 20

    struct Actions {
        let copy: Selector
        let showPanel: Selector
        let clear: Selector
    }

    static func fill(_ menu: NSMenu, with entries: [HistoryEntry], target: AnyObject, actions: Actions,
                     thumbnail: (HistoryEntry) -> NSImage?) {
        menu.removeAllItems()
        guard !entries.isEmpty else {
            let emptyItem = NSMenuItem(title: L("No recent captures"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
            return
        }

        for entry in entries.prefix(maximumEntries) {
            let title = "\(entry.pixelWidth) \u{00D7} \(entry.pixelHeight)  ·  \(entry.timeAgoString)"
            let item = NSMenuItem(title: title, action: actions.copy, keyEquivalent: "")
            item.target = target
            // Not its position: a capture saved while the menu is open moves
            // every entry, and the row would copy its neighbour.
            item.representedObject = entry.id
            item.image = thumbnail(entry)
            item.keepImageVisible()
            menu.addItem(item)
        }

        menu.addItem(NSMenuItem.separator())
        if entries.count > maximumEntries {
            let panelItem = NSMenuItem(title: L("Show History Panel"), action: actions.showPanel, keyEquivalent: "")
            panelItem.target = target
            menu.addItem(panelItem)
        }
        let clearItem = NSMenuItem(title: L("Clear History"), action: actions.clear, keyEquivalent: "")
        clearItem.target = target
        menu.addItem(clearItem)
    }

    /// The entry a row was made for, or nil when it has been deleted since.
    static func entry(for item: NSMenuItem, in entries: [HistoryEntry]) -> HistoryEntry? {
        guard let id = item.representedObject as? String else { return nil }
        return entries.first { $0.id == id }
    }
}
