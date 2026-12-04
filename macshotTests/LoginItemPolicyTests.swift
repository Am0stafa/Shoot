import Foundation
import ServiceManagement
import XCTest

/// "Launch at login" used to show the stored preference while a reinstall
/// signed differently left macshot unregistered, so it quietly stopped
/// starting at login and every global hotkey was dead after a reboot.
@available(macOS 13.0, *)
final class LoginItemPolicyTests: XCTestCase {

    private let everyStatus: [SMAppService.Status] = [.notRegistered, .enabled, .requiresApproval, .notFound]
    /// A status a future macOS might add.
    private let unknownStatus = SMAppService.Status(rawValue: 99)!

    func testLaunchRegistersAMissingWantedItemAgain() {
        XCTAssertEqual(LoginItemPolicy.action(wants: true, status: .notRegistered), .register)
        XCTAssertEqual(LoginItemPolicy.action(wants: true, status: .notFound), .register)
        XCTAssertEqual(LoginItemPolicy.action(wants: true, status: .enabled), .none)
        XCTAssertEqual(LoginItemPolicy.action(wants: true, status: .requiresApproval), .needsApproval,
                       "registering again can't approve it; only the user can, in Login Items")
        XCTAssertEqual(LoginItemPolicy.action(wants: true, status: unknownStatus), .none)
    }

    func testLaunchNeverUnregisters() {
        for status in everyStatus + [unknownStatus] {
            XCTAssertEqual(LoginItemPolicy.action(wants: false, status: status), .none,
                           "an item turned on in System Settings is the user's: \(status.rawValue)")
        }
    }

    func testTurningTheSettingOnOrOffChangesOnlyWhatExists() {
        let expected: [(Bool, SMAppService.Status, LoginItemPolicy.Change)] = [
            (true, .notRegistered, .register),
            (true, .notFound, .register),
            (true, .enabled, .none),
            (true, .requiresApproval, .openLoginItems),
            (true, unknownStatus, .register),
            (false, .enabled, .unregister),
            (false, .requiresApproval, .unregister),
            (false, .notRegistered, .none),
            (false, .notFound, .none),
            (false, unknownStatus, .none),
        ]
        for (wants, status, change) in expected {
            XCTAssertEqual(LoginItemPolicy.change(wants: wants, status: status), change,
                           "wants \(wants), status \(status.rawValue)")
        }
    }

    func testTheCheckboxShowsWhatHappensAtTheNextLogin() {
        XCTAssertTrue(LoginItemPolicy.isOn(.enabled))
        for status in [SMAppService.Status.notRegistered, .requiresApproval, .notFound, unknownStatus] {
            XCTAssertFalse(LoginItemPolicy.isOn(status), "\(status.rawValue) won't open macshot at login")
        }
    }

    func testOnlyAnInstalledCopyRepairsItsLoginItemAtLaunch() {
        for path in ["/Applications/macshot.app",
                     "/Applications/Utilities/macshot.app",
                     "/Users/someone/Applications/macshot Offline.app",
                     "/Volumes/External/Applications/macshot.app"] {
            XCTAssertTrue(LoginItemPolicy.mayRegisterAtLaunch(bundleURL: URL(fileURLWithPath: path)), path)
        }
        for path in ["/Users/someone/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Debug/macshot.app",
                     "/Users/someone/Developer/worktrees/macshot/main/build/dd/Build/Products/Release/macshot.app",
                     "/Volumes/macshot/macshot.app",
                     "/private/var/folders/xy/T/AppTranslocation/0A1B/d/macshot.app",
                     "/Users/someone/Applications Backup/macshot.app",
                     "/Applications/../tmp/macshot.app"] {
            XCTAssertFalse(LoginItemPolicy.mayRegisterAtLaunch(bundleURL: URL(fileURLWithPath: path)), path)
        }
    }

    func testFailuresNameTheSettingAndTheReason() {
        let error = NSError(domain: "SMAppServiceErrorDomain", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        XCTAssertEqual(LoginItemPolicy.failureMessage(error), "Launch at login failed: Operation not permitted")
    }
}
