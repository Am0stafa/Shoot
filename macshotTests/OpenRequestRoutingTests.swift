import Foundation
import XCTest

/// macshot:// links can be opened by any app, and by any web page after one
/// browser prompt; `capture-fullscreen` copies the whole screen without any
/// interaction. They stay off until the user turns them on.
final class URLSchemeAccessTests: XCTestCase {

    func testMacshotLinksAreIgnoredUntilTheUserTurnsThemOn() {
        withDefaults([URLSchemeAccess.enabledKey: nil]) {
            XCTAssertFalse(URLSchemeAccess.isEnabled, "a fresh install must not act on macshot:// links")
        }
    }

    func testTheSettingTurnsThemOnAndOffAgain() {
        withDefaults([URLSchemeAccess.enabledKey: true]) {
            XCTAssertTrue(URLSchemeAccess.isEnabled)
        }
        withDefaults([URLSchemeAccess.enabledKey: false]) {
            XCTAssertFalse(URLSchemeAccess.isEnabled)
        }
    }

    func testAValueOfTheWrongTypeKeepsThemOff() {
        withDefaults([URLSchemeAccess.enabledKey: "yes"]) {
            XCTAssertFalse(URLSchemeAccess.isEnabled, "only an explicit true turns them on")
        }
    }

    func testTheChoiceIsStoredWhereOlderBuildsStoredIt() {
        // Someone who turned links on keeps them on after the update, and the
        // Settings checkbox, the URL handler and settings export agree.
        XCTAssertEqual(URLSchemeAccess.enabledKey, "urlSchemeEnabled")
    }
}
