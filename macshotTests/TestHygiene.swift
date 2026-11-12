import Foundation
import XCTest

/// The test bundle has no host app, so code under test writes its
/// `UserDefaults.standard` keys (enabled tools, toolbar actions, …) into
/// xctest's own preferences domain, and those keys outlived every run. This
/// principal class (`NSPrincipalClass` of the test bundle) snapshots that
/// domain before the first test and puts it back after the last one, so a
/// test run leaves the developer's preferences exactly as it found them.
@objc(TestHygiene)
nonisolated final class TestHygiene: NSObject, XCTestObservation {

    private var domain: String?
    private var snapshot: [String: Any]?

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        self.domain = domain
        snapshot = UserDefaults.standard.persistentDomain(forName: domain)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        // cfprefsd can flush an emptied suite's plist after `discard`
        // deleted it, so sweep every scratch suite once more at the end.
        ScratchDefaults.discardAll()
        guard let domain else { return }
        if let snapshot {
            UserDefaults.standard.setPersistentDomain(snapshot, forName: domain)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        CFPreferencesAppSynchronize(domain as CFString)
    }
}

/// A throwaway preferences suite for tests that need their own defaults.
/// `removePersistentDomain` empties a suite but leaves its plist behind in
/// ~/Library/Preferences, one file per test, so `discard` deletes the file too.
nonisolated enum ScratchDefaults {

    private static let lock = NSLock()
    private nonisolated(unsafe) static var created: Set<String> = []

    static func make(prefix: String) throws -> (defaults: UserDefaults, name: String) {
        let name = "\(prefix)-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        lock.lock(); created.insert(name); lock.unlock()
        return (defaults, name)
    }

    static func discard(_ name: String) {
        UserDefaults.standard.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        let file = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/\(name).plist")
        try? FileManager.default.removeItem(at: file)
    }

    static func discardAll() {
        lock.lock(); let names = created; lock.unlock()
        names.forEach(discard)
    }
}
