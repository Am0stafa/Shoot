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
    /// Made in the real Application Support by the Google Drive uploader as
    /// soon as it looks for its token, here without anything to put in it.
    private let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.sw33tlie.macshot", isDirectory: true)
    private var hadSupportFolder = true

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        hadSupportFolder = FileManager.default.fileExists(atPath: supportFolder.path)
        guard let domain = Bundle.main.bundleIdentifier else { return }
        self.domain = domain
        snapshot = UserDefaults.standard.persistentDomain(forName: domain)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        // rmdir takes only an empty folder.
        if !hadSupportFolder { rmdir(supportFolder.path) }
        guard let domain else { return }
        if let snapshot {
            UserDefaults.standard.setPersistentDomain(snapshot, forName: domain)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        CFPreferencesAppSynchronize(domain as CFString)
    }
}

/// A throwaway preferences suite for tests that need their own defaults. A
/// suite named by a path is kept there, in the temporary folder: emptying one
/// in ~/Library/Preferences leaves its plist behind, and cfprefsd can write a
/// deleted one again after the run.
nonisolated enum ScratchDefaults {

    static func make(prefix: String) throws -> (defaults: UserDefaults, name: String) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = folder.appendingPathComponent("defaults").path
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    static func discard(_ name: String) {
        UserDefaults.standard.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: name).deletingLastPathComponent())
    }
}
