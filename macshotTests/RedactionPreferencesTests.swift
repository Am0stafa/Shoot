import Cocoa
import XCTest

/// What the menu beside PII shows has to be what redaction looks for. For a
/// while it was not: the menu wrote one key per type and nothing read them.
final class RedactionPreferencesTests: XCTestCase {
    private typealias Kind = SensitiveTextDetector.Kind

    private static let olderKeys = ["enabledRedactTypes", "email", "phone", "ssn", "credit_card", "cvv", "expiry", "ipv4",
                                    "aws_key", "secret_assignment", "hex_key", "bearer"]

    private func withChoices(_ values: [String: Any], _ body: () -> Void) {
        var all: [String: Any?] = [RedactionPreferences.typesKey: nil]
        for key in Self.olderKeys { all.updateValue(nil, forKey: key) }
        all.merge(values) { $1 }
        withDefaults(all, body)
    }

    func testTheMenuListsEveryKindOnceWithTheOptInOnesUnderAHeading() {
        let rows = RedactTypeMenu.rows
        XCTAssertEqual(rows.compactMap { $0 }.count, Kind.allCases.count)
        XCTAssertEqual(Set(rows.compactMap { $0 }), Set(Kind.allCases))
        let heading = rows.firstIndex(of: nil)
        XCTAssertEqual(rows.suffix(from: (heading ?? 0) + 1), [.url, .host, .domain])
        withChoices([:]) {
            let items = RedactTypeMenu.items
            XCTAssertEqual(items.filter { !$0.isEnabled }.count, 1)
            XCTAssertEqual(items.filter(\.isSelected).count, SensitiveTextDetector.defaultKinds.count)
        }
    }

    func testARowTurnsItsKindOffAndOnAgain() {
        withChoices([:]) {
            XCTAssertEqual(RedactionPreferences.enabledKinds, SensitiveTextDetector.defaultKinds)
            for (row, kind) in RedactTypeMenu.rows.enumerated() {
                let before = RedactionPreferences.enabledKinds
                RedactTypeMenu.toggle(row: row)
                guard let kind else { XCTAssertEqual(RedactionPreferences.enabledKinds, before); continue }
                XCTAssertEqual(RedactionPreferences.enabledKinds, before.symmetricDifference([kind]))
                XCTAssertEqual(RedactTypeMenu.items[row].isSelected, !before.contains(kind))
                RedactTypeMenu.toggle(row: row)
                XCTAssertEqual(RedactionPreferences.enabledKinds, before)
            }
        }
    }

    /// The toolbar and Studio's Privacy panel show the same list in a popover.
    func testTheListOpensAtItsTopAndTellsWhoShowsIt() {
        withChoices([:]) {
            var changes = 0
            let list = RedactTypeMenu.list { changes += 1 }, window = NSWindow(contentRect: list.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(list)
            window.contentView?.layoutSubtreeIfNeeded()
            guard let picker = list.documentView as? ListPickerView, let first = RedactTypeMenu.rows[0] else { return XCTFail("the rows") }
            XCTAssertLessThan(list.frame.height, picker.frame.height, "it scrolls")
            XCTAssertEqual(list.documentVisibleRect.maxY, picker.frame.height, accuracy: 0.5)
            picker.onSelect?(0)
            XCTAssertEqual(changes, 1)
            XCTAssertFalse(RedactionPreferences.isEnabled(first))
            XCTAssertEqual(picker.items[0].isSelected, false)
        }
    }

    func testChoicesMadeInOlderVersionsAreKept() {
        // A list of what was on; the kinds that came later have their default.
        withChoices(["enabledRedactTypes": ["email", "ipv4"]]) {
            XCTAssertEqual(RedactionPreferences.enabledKinds,
                           [.email, .ipv4, .serviceToken, .jwt, .privateKey, .randomString, .ipv6, .macAddress])
        }
        // One key per type, written after the list.
        withChoices(["enabledRedactTypes": ["email", "ipv4"], "email": false, "phone": true]) {
            XCTAssertFalse(RedactionPreferences.isEnabled(.email))
            XCTAssertTrue(RedactionPreferences.isEnabled(.phone))
            RedactionPreferences.setEnabled(true, for: .email)
            XCTAssertTrue(RedactionPreferences.isEnabled(.email), "a new choice wins over the older ones")
        }
    }

    func testOnlyWhatWasChangedIsStored() {
        withChoices([:]) {
            RedactionPreferences.setEnabled(false, for: .phone)
            RedactionPreferences.setEnabled(true, for: .url)
            XCTAssertEqual(UserDefaults.standard.dictionary(forKey: RedactionPreferences.typesKey) as? [String: Bool],
                           ["phone": false, "url": true])
        }
    }

    func testUnreadableChoicesFallBackToTheDefaults() {
        withChoices([RedactionPreferences.typesKey: "all"]) {
            XCTAssertEqual(RedactionPreferences.enabledKinds, SensitiveTextDetector.defaultKinds)
        }
        withChoices([RedactionPreferences.typesKey: ["email": "maybe", "phone": false, "retina_scan": true]]) {
            XCTAssertEqual(RedactionPreferences.enabledKinds, SensitiveTextDetector.defaultKinds.subtracting([.phone]))
        }
    }

    // MARK: - How to cover

    func testAutomaticRedactionIsSolidWhateverTheCensorToolDoes() {
        withDefaults([RedactionPreferences.coverKey: nil, "censorMode": CensorMode.pixelate.rawValue]) {
            XCTAssertEqual(CensorMode.current, .pixelate)
            XCTAssertEqual(RedactionPreferences.cover, .solid)
        }
        for unreadable in [99, "blur"] as [Any] {
            withDefaults([RedactionPreferences.coverKey: unreadable]) {
                XCTAssertEqual(RedactionPreferences.cover, .solid)
            }
        }
    }

    func testTheSettingsMenuShowsAndStoresTheStyle() throws {
        func menu() throws -> NSPopUpButton {
            try XCTUnwrap(settings.makeCoverRow().subviews.lazy.compactMap { $0 as? NSPopUpButton }.first)
        }
        let settings = RedactionSettings()
        withDefaults([RedactionPreferences.coverKey: nil]) {
            for mode in CensorMode.allCases {
                guard let popup = try? menu() else { return XCTFail("no menu") }
                popup.selectItem(withTag: mode.rawValue)
                popup.sendAction(popup.action, to: popup.target)
                XCTAssertEqual(RedactionPreferences.cover, mode)
                XCTAssertEqual(try? menu().selectedTag(), mode.rawValue)
            }
        }
    }

    func testTheChoicesAreInExportedSettings() {
        for key in [RedactionPreferences.typesKey, RedactionPreferences.coverKey, RedactedCapturePolicy.keepsEditableKey,
                    ScreenCaptureMetadata.userDefaultsKey] {
            XCTAssertTrue(SettingsPortability.isPortable(key), key)
        }
    }
}
