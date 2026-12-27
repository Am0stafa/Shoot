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

    /// A hint that counts on more room than it gets is a line too low, and its last
    /// line is missing. Which languages that hits depends on where their lines break.
    func testEveryHintShowsItsLastLine() throws {
        defer { LanguageManager.shared.useForTesting(nil) }
        for language in ["en", "cs", "es", "fr", "sv"] {
            LanguageManager.shared.useForTesting(language)
            let controller = SettingsWindowController()
            let window = try XCTUnwrap(controller.window), tabs = try XCTUnwrap(window.toolbar).items
            defer { window.close() }
            XCTAssertEqual(tabs.count, BuildVariant.isOffline ? 7 : 8, "without Uploads offline")
            func check(_ view: NSView, in tab: NSToolbarItem) {
                guard !view.isHidden else { return }
                if let hint = view as? NSTextField, !hint.isEditable, let cell = hint.cell, cell.wraps, !hint.stringValue.isEmpty {
                    let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: hint.bounds.width, height: 10_000)).height
                    XCTAssertLessThanOrEqual(needed, hint.bounds.height + 2, "\(language), \(tab.label): \(hint.stringValue)")
                }
                view.subviews.forEach { check($0, in: tab) }
            }
            for tab in tabs {
                _ = (tab.target as? NSObject)?.perform(try XCTUnwrap(tab.action), with: tab)
                let content = try XCTUnwrap(window.contentView)
                content.superview?.layoutSubtreeIfNeeded()
                check(content, in: tab)
            }
        }
    }
}
