import AppKit
import XCTest

/// Settings › Recording › Clean recording, against the options a take reads.
@MainActor
final class CleanRecordingSettingsTests: XCTestCase {
    private var folder: URL!

    private static let keys = [
        CleanRecordingOptions.hidesDesktopItemsKey, CleanRecordingOptions.hidesNotificationsKey,
        CleanRecordingOptions.hidesPreviewsAndPinsKey, CleanRecordingOptions.neverRecordedAppsKey,
    ]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("clean-recording-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.keys.forEach(UserDefaults.standard.removeObject)
    }

    override func tearDownWithError() throws {
        Self.keys.forEach(UserDefaults.standard.removeObject)
        try FileManager.default.removeItem(at: folder)
    }

    /// An app as it is on disk, with or without an ID.
    private func app(_ name: String, id: String?) throws -> URL {
        let url = folder.appendingPathComponent("\(name).app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info = ["CFBundlePackageType": "APPL", "CFBundleName": name]
        info["CFBundleIdentifier"] = id
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    private func names(in list: NeverRecordedAppsView) -> [String] {
        (0..<list.table.numberOfRows).map {
            (list.table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? ""
        }
    }

    // MARK: - Checkboxes

    func testTheCheckboxesChangeWhatATakeLeavesOut() {
        let settings = CleanRecordingSettingsView()
        XCTAssertEqual(settings.desktopItems.state, .off)
        XCTAssertEqual(settings.notifications.state, .on)
        XCTAssertEqual(settings.previewsAndPins.state, .on)

        settings.desktopItems.performClick(nil)
        XCTAssertEqual(CleanRecordingOptions.stored(), CleanRecordingOptions(hidesDesktopItems: true))
        settings.notifications.performClick(nil)
        XCTAssertEqual(CleanRecordingOptions.stored(), CleanRecordingOptions(hidesDesktopItems: true, hidesNotifications: false))
        settings.previewsAndPins.performClick(nil)
        XCTAssertEqual(CleanRecordingOptions.stored(), CleanRecordingOptions(hidesDesktopItems: true, hidesNotifications: false,
                                                                             hidesPreviewsAndPins: false))

        let reopened = CleanRecordingSettingsView()
        XCTAssertEqual([reopened.desktopItems, reopened.notifications, reopened.previewsAndPins].map(\.state), [.on, .off, .off])
    }

    // MARK: - Never record these apps

    func testAppsAreListedOnceInTheOrderTheyWereAdded() throws {
        let list = NeverRecordedAppsView()
        let mail = try app("Mail", id: "test.mail"), chat = try app("Chat", id: "test.chat")
        let otherMail = try app("Mail 2", id: "test.mail")
        XCTAssertEqual(list.add([mail, chat, otherMail]), [])
        XCTAssertEqual(CleanRecordingOptions.storedApps(), ["test.mail", "test.chat"])
        XCTAssertEqual(list.table.selectedRowIndexes, [0, 1])

        XCTAssertEqual(list.add([chat, try app("Notes", id: "test.notes")]), [])
        XCTAssertEqual(CleanRecordingOptions.storedApps(), ["test.mail", "test.chat", "test.notes"])
        XCTAssertEqual(list.table.selectedRowIndexes, [2], "the one that is new")
    }

    /// No filter could name them, or it would take the Dock or the wallpaper
    /// out of the picture. The user hears about it.
    func testAppsThatCannotBeLeftOutAreRefused() throws {
        let list = NeverRecordedAppsView()
        let nameless = try app("Nameless", id: nil), dock = try app("Dock", id: "com.apple.dock")
        XCTAssertEqual(list.add([nameless, try app("Mail", id: "test.mail"), dock]), [nameless, dock])
        XCTAssertEqual(CleanRecordingOptions.storedApps(), ["test.mail"])
    }

    func testRemoveTakesTheSelectedAppsOffTheList() {
        CleanRecordingOptions.store(apps: ["test.mail", "test.chat", "test.notes"])
        let list = NeverRecordedAppsView()
        XCTAssertFalse(list.removeButton.isEnabled, "nothing is selected")
        list.table.selectRowIndexes([0, 2], byExtendingSelection: false)
        XCTAssertTrue(list.removeButton.isEnabled)
        list.removeButton.performClick(nil)
        XCTAssertEqual(CleanRecordingOptions.storedApps(), ["test.chat"])
        XCTAssertEqual(list.table.numberOfRows, 1)

        list.table.selectRowIndexes([0], byExtendingSelection: false)
        list.table.keyDown(with: TestKeyEvent.keyDown(characters: "\u{7F}", keyCode: 51))
        XCTAssertEqual(CleanRecordingOptions.storedApps(), [])
        XCTAssertFalse(list.removeButton.isEnabled)
    }

    /// The list can come from another Mac. The app counts once it is here.
    func testAnAppThatIsNotInstalledStaysListed() {
        CleanRecordingOptions.store(apps: ["com.apple.finder", "test.not.installed"])
        let names = names(in: NeverRecordedAppsView())
        XCTAssertEqual(names.first, "Finder")
        XCTAssertEqual(names.last, String(format: L("%@ (not installed)"), "test.not.installed"))
    }

    // MARK: - Export

    func testTheChoicesMoveToAnotherMac() throws {
        let here = CleanRecordingOptions(hidesDesktopItems: true, hidesNotifications: false, hidesPreviewsAndPins: false,
                                         neverRecordedApps: ["test.mail", "test.chat"])
        let settings = CleanRecordingSettingsView()
        for checkbox in [settings.desktopItems, settings.notifications, settings.previewsAndPins] { checkbox.performClick(nil) }
        CleanRecordingOptions.store(apps: ["test.mail", "test.chat"])
        XCTAssertEqual(CleanRecordingOptions.stored(), here)
        let file = try SettingsPortability.exportData().data

        Self.keys.forEach(UserDefaults.standard.removeObject)
        XCTAssertEqual(CleanRecordingOptions.stored(), CleanRecordingOptions())
        try SettingsPortability.importData(file)
        XCTAssertEqual(CleanRecordingOptions.stored(), here)
        XCTAssertEqual(CleanRecordingOptions.storedApps(), ["test.mail", "test.chat"], "in the same order")
    }
}
