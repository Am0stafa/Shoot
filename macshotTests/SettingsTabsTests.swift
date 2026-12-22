import XCTest

/// Every Settings tab has to be visible, whatever language names them.
@MainActor
final class SettingsTabsTests: XCTestCase, NSToolbarDelegate {
    private var names: [String] = []

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { names.map { .init($0) } }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { names.map { .init($0) } }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = identifier.rawValue
        item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        return item
    }

    private func width(with names: [String]) throws -> CGFloat {
        self.names = names
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let toolbar = NSToolbar(identifier: "SettingsTabsTests-\(names.joined())")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        window.setContentSize(NSSize(width: 620, height: 520))
        SettingsWindowController.widen(window, toShowEveryItemOf: toolbar)
        let shown = try XCTUnwrap(toolbar.visibleItems)
        try XCTSkipIf(shown.isEmpty, "this session doesn't lay out toolbars")
        XCTAssertEqual(shown.map(\.label), names, "the rest is in the overflow menu")
        XCTAssertEqual(window.contentView?.frame.height, 520)
        return window.contentView?.frame.width ?? 0
    }

    func testTheWindowIsWideEnoughForLongTabNames() throws {
        let english = ["General", "Capture", "Shortcuts", "Tools", "Recording", "Uploads", "Permissions", "About"]
        XCTAssertEqual(try width(with: english), 620, "nothing changes where they fit")
        let filipino = ["Pangkalahatan", "Pagkuha", "Mga Shortcut", "Mga Kasangkapan", "Pag-record", "Mga Upload", "Mga Pahintulot", "Tungkol sa"]
        XCTAssertGreaterThan(try width(with: filipino), 620)
    }
}
