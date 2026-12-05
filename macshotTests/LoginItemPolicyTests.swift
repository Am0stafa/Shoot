import Foundation
import ServiceManagement
import XCTest

/// "Launch at login" used to show the stored preference while a reinstall
/// signed differently left macshot unregistered, so it quietly stopped
/// starting at login and every global hotkey was dead after a reboot.
/// Repairing that at launch must not undo the user removing macshot in
/// System Settings, and the checkbox must always be able to turn it off.
@available(macOS 13.0, *)
final class LoginItemPolicyTests: XCTestCase {

    private typealias Copy = LoginItemPolicy.Copy
    private typealias State = LoginItemPolicy.State
    private typealias Presentation = LoginItemPolicy.Presentation

    private let everyStatus: [SMAppService.Status] = [.notRegistered, .enabled, .requiresApproval, .notFound]
    /// A status a future macOS might add.
    private let unknownStatus = SMAppService.Status(rawValue: 99)!

    private let installed = Copy(identity: "/Applications/macshot.app|cdhash:aa", isInstalled: true)
    /// The same app rebuilt or reinstalled with another signature.
    private let reinstalled = Copy(identity: "/Applications/macshot.app|cdhash:bb", isInstalled: true)
    private let derivedData = Copy(
        identity: "/Users/someone/Library/Developer/Xcode/DerivedData/macshot-abc/Build/Products/Debug/macshot.app|cdhash:cc",
        isInstalled: false)

    private func state(_ wants: Bool, registered copy: Copy? = nil) -> State {
        State(wants: wants, registeredCopy: copy?.identity)
    }

    /// What launch does: reconcile with System Settings, then act.
    private func launch(_ stored: State, _ status: SMAppService.Status, _ copy: Copy)
        -> (state: State, action: LoginItemPolicy.Action) {
        let reconciled = LoginItemPolicy.reconcile(stored, status: status, copy: copy)
        return (reconciled, LoginItemPolicy.action(reconciled, status: status, copy: copy))
    }

    // MARK: - Launch

    func testAReinstallRegistersAWantedItemAgain() {
        for status in [SMAppService.Status.notRegistered, .notFound] {
            // Registered by the copy this one replaced, or by a build that
            // kept no record.
            for previous in [installed, nil] as [Copy?] {
                let result = launch(state(true, registered: previous), status, reinstalled)
                XCTAssertEqual(result.action, .register, "status \(status.rawValue)")
                XCTAssertTrue(result.state.wants)
            }
        }
    }

    /// The review scenario: Launch at login on, macshot removed under
    /// System Settings > General > Login Items, macshot opened again.
    func testAnItemTheUserRemovedStaysRemoved() {
        for status in [SMAppService.Status.notRegistered, .notFound] {
            let result = launch(state(true, registered: installed), status, installed)
            XCTAssertEqual(result.action, .none, "registering would undo the user's choice")
            XCTAssertEqual(result.state, state(false), "the preference follows System Settings")
            XCTAssertEqual(LoginItemPolicy.presentation(wants: result.state.wants, status: status),
                           Presentation(isOn: false, note: nil), "Settings shows it off, without a note")
            XCTAssertEqual(launch(result.state, status, reinstalled).action, .none,
                           "a later reinstall doesn't bring it back either")
        }
    }

    func testLaunchLeavesARegisteredOrPendingItemAlone() {
        XCTAssertEqual(launch(state(true, registered: installed), .enabled, reinstalled).action, .none)
        XCTAssertEqual(launch(state(true, registered: installed), .requiresApproval, installed).action, .needsApproval,
                       "registering again can't approve it; only the user can, in Login Items")
        XCTAssertEqual(launch(state(true, registered: installed), unknownStatus, reinstalled).action, .none)
    }

    func testLaunchNeverUnregistersOrRegistersAnUnwantedItem() {
        for status in everyStatus + [unknownStatus] {
            for copy in [installed, reinstalled, derivedData] {
                XCTAssertNotEqual(launch(state(false), status, copy).action, .register,
                                  "status \(status.rawValue), \(copy.identity)")
            }
        }
    }

    func testABuildOutsideApplicationsNeitherRegistersNorDecidesForTheUser() {
        for status in [SMAppService.Status.notRegistered, .notFound] {
            for record in [derivedData, installed, nil] as [Copy?] {
                let result = launch(state(true, registered: record), status, derivedData)
                XCTAssertEqual(result.action, .none, "it would take the login item over")
                XCTAssertEqual(result.state, state(true, registered: record))
            }
        }
        XCTAssertEqual(LoginItemPolicy.reconcile(state(true, registered: installed), status: .enabled, copy: derivedData),
                       state(true, registered: installed),
                       "macOS may report the installed copy's item for it, so it records nothing")
    }

    // MARK: - Following System Settings

    func testAnItemThatIsRegisteredIsRecordedAndOneThatOpensAtLoginIsWanted() {
        // Added in System Settings while the setting was off.
        XCTAssertEqual(LoginItemPolicy.reconcile(state(false), status: .enabled, copy: installed),
                       state(true, registered: installed))
        // An update that kept the item moves the record to the new copy.
        XCTAssertEqual(LoginItemPolicy.reconcile(state(true, registered: installed), status: .enabled, copy: reinstalled),
                       state(true, registered: reinstalled))
        // Waiting for approval: registered, but not opening at login yet.
        XCTAssertEqual(LoginItemPolicy.reconcile(state(false), status: .requiresApproval, copy: installed),
                       state(false, registered: installed))
        XCTAssertEqual(LoginItemPolicy.reconcile(state(true), status: .requiresApproval, copy: installed),
                       state(true, registered: installed))
        XCTAssertEqual(LoginItemPolicy.reconcile(state(true, registered: installed), status: unknownStatus, copy: reinstalled),
                       state(true, registered: installed))
        XCTAssertEqual(LoginItemPolicy.reconcile(state(false, registered: installed), status: .notRegistered, copy: installed),
                       state(false, registered: installed), "nothing wanted, nothing to follow")
    }

    // MARK: - Settings checkbox

    func testTheCheckboxShowsWhatTheUserWantsWithANoteWhenMacOSWontDoIt() {
        XCTAssertEqual(LoginItemPolicy.presentation(wants: true, status: .enabled), Presentation(isOn: true, note: nil))
        XCTAssertEqual(LoginItemPolicy.presentation(wants: true, status: .requiresApproval),
                       Presentation(isOn: true, note: .needsApproval))
        XCTAssertEqual(LoginItemPolicy.presentation(wants: true, status: .notRegistered),
                       Presentation(isOn: true, note: .notInLoginItems))
        XCTAssertEqual(LoginItemPolicy.presentation(wants: true, status: .notFound),
                       Presentation(isOn: true, note: .notInLoginItems))
        XCTAssertEqual(LoginItemPolicy.presentation(wants: true, status: unknownStatus), Presentation(isOn: true, note: nil))
        for status in everyStatus + [unknownStatus] {
            XCTAssertEqual(LoginItemPolicy.presentation(wants: false, status: status), Presentation(isOn: false, note: nil),
                           "status \(status.rawValue)")
        }
    }

    /// The checkbox used to show the status, so it read "off" whenever the
    /// item wasn't enabled and every click turned the setting on.
    func testUncheckingTurnsItOffAndRemovesWhateverIsRegistered() {
        for status in everyStatus {
            XCTAssertTrue(LoginItemPolicy.presentation(wants: true, status: status).isOn, "status \(status.rawValue)")
            let expected: LoginItemPolicy.Change = [.enabled, .requiresApproval].contains(status) ? .unregister : .none
            XCTAssertEqual(LoginItemPolicy.change(wants: false, status: status), expected, "status \(status.rawValue)")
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

    func testTheNotesSayWhatIsWrong() {
        XCTAssertEqual(LoginItemPolicy.Note.needsApproval.message, "Allow macshot in Login Items so it opens at login.")
        XCTAssertEqual(LoginItemPolicy.Note.notInLoginItems.message,
                       "macshot isn't in Login Items, so it won't open at login.")
    }

    // MARK: - Stored state

    func testTheStateRoundTripsThroughDefaults() {
        withDefaults([LoginItemPolicy.wantsKey: nil, LoginItemPolicy.registeredCopyKey: nil]) {
            let defaults = UserDefaults.standard
            XCTAssertEqual(LoginItemPolicy.storedState(defaults), state(false))
            LoginItemPolicy.store(state(true, registered: installed), in: defaults)
            XCTAssertEqual(LoginItemPolicy.storedState(defaults), state(true, registered: installed))
            LoginItemPolicy.store(state(false), in: defaults)
            XCTAssertEqual(LoginItemPolicy.storedState(defaults), state(false))
            XCTAssertNil(defaults.object(forKey: LoginItemPolicy.registeredCopyKey))
        }
    }

    /// A removal made in System Settings while this copy runs is recorded
    /// when it quits. A rebuild from source is signed differently, so it took
    /// the missing item for a reinstall's and added it back.
    func testARemovalMadeWhileRunningIsRecordedAtQuit() {
        withDefaults([LoginItemPolicy.wantsKey: true, LoginItemPolicy.registeredCopyKey: installed.identity]) {
            let defaults = UserDefaults.standard
            LoginItemPolicy.reconcileBeforeQuit(defaults: defaults, copy: installed, status: .notRegistered,
                                                now: .distantFuture)
            XCTAssertEqual(LoginItemPolicy.storedState(defaults), state(false))
            XCTAssertEqual(launch(LoginItemPolicy.storedState(defaults), .notRegistered, reinstalled).action, .none,
                           "the rebuild leaves it removed")
        }
        withDefaults([LoginItemPolicy.wantsKey: true, LoginItemPolicy.registeredCopyKey: installed.identity]) {
            let defaults = UserDefaults.standard
            LoginItemPolicy.reconcileBeforeQuit(defaults: defaults, copy: installed, status: .enabled,
                                                now: .distantFuture)
            XCTAssertEqual(LoginItemPolicy.storedState(defaults), state(true, registered: installed),
                           "an item still in Login Items stays wanted")
        }
    }

    func testTheRecordedCopyNeverLeavesThisMac() {
        XCTAssertFalse(SettingsPortability.isPortable(LoginItemPolicy.registeredCopyKey),
                       "a path and signature from another Mac would read as a removal")
        XCTAssertTrue(SettingsPortability.isPortable(LoginItemPolicy.wantsKey))
    }

    // MARK: - Telling copies apart

    func testACopyIsItsPathAndItsSignature() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let signature = try XCTUnwrap(LoginItemPolicy.signature(of: calculator))
        XCTAssertTrue(signature.hasPrefix("cdhash:") || signature.hasPrefix("team:"), signature)
        XCTAssertEqual(LoginItemPolicy.signature(of: calculator), signature, "the same build reads the same")
        XCTAssertNotEqual(LoginItemPolicy.signature(of: URL(fileURLWithPath: "/System/Applications/TextEdit.app")),
                          signature)
        let copy = LoginItemPolicy.copy(at: calculator)
        XCTAssertEqual(copy, Copy(identity: "/System/Applications/Calculator.app|" + signature, isInstalled: true))

        XCTAssertEqual(LoginItemPolicy.copyIdentity(bundleURL: URL(fileURLWithPath: "/Applications/./macshot.app"),
                                                    signature: "team:ABCDE12345"),
                       "/Applications/macshot.app|team:ABCDE12345")
    }

    func testAnUnsignedCopyFallsBackToItsVersion() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("LoginItemPolicyTests-\(UUID().uuidString)/macshot.app")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let info: NSDictionary = ["CFBundleIdentifier": "com.example.unsigned",
                                  "CFBundleShortVersionString": "3.9.0", "CFBundleVersion": "812"]
        XCTAssertTrue(info.write(to: contents.appendingPathComponent("Info.plist"), atomically: true))

        XCTAssertNil(LoginItemPolicy.signature(of: bundle))
        let copy = LoginItemPolicy.copy(at: bundle)
        XCTAssertTrue(copy.identity.hasSuffix("/macshot.app|version:3.9.0(812)"), copy.identity)
        XCTAssertFalse(copy.isInstalled)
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
