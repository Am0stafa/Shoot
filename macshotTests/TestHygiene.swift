import Foundation
import ObjectiveC
import XCTest

/// The test bundle has no host app, so code under test would write its
/// `UserDefaults.standard` keys (enabled tools, history size, …) into xctest's
/// own preferences, which every test process on this Mac shares: two runs at
/// once changed each other's settings, and values that a run left there made
/// tests fail in every checkout from then on. This principal class
/// (`NSPrincipalClass` of the test bundle) gives each process preferences of its
/// own before the first test and throws them away after the last one, so the
/// developer's preferences are never touched.
@objc(TestHygiene)
nonisolated final class TestHygiene: NSObject, XCTestObservation {

    /// What `UserDefaults.standard` is in this process.
    private static let preferences = try! ScratchDefaults.make(prefix: "macshot-test-preferences")

    /// Made in the real Application Support by the Google Drive uploader as
    /// soon as it looks for its token, here without anything to put in it.
    private let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.sw33tlie.macshot", isDirectory: true)
    private var hadSupportFolder = true

    override init() {
        super.init()
        Self.takeOverStandardPreferences()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    private static func takeOverStandardPreferences() {
        let standard = NSSelectorFromString("standardUserDefaults")
        guard let method = class_getClassMethod(UserDefaults.self, standard) else {
            fatalError("UserDefaults.standard can't be replaced: tests would write into shared preferences")
        }
        let own: @convention(block) (AnyObject) -> UserDefaults = { _ in preferences.defaults }
        method_setImplementation(method, imp_implementationWithBlock(own))
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        hadSupportFolder = FileManager.default.fileExists(atPath: supportFolder.path)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        // rmdir takes only an empty folder.
        if !hadSupportFolder { rmdir(supportFolder.path) }
        ScratchDefaults.discard(Self.preferences.name)
    }
}

final class TestHygieneTests: XCTestCase {

    func testSettingsStayInThisProcess() {
        let key = "macshotTestHygiene"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set("here", forKey: key)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "here")
        XCTAssertNil(CFPreferencesCopyAppValue(key as CFString, kCFPreferencesCurrentApplication),
                     "the preferences every test process on this Mac shares")
    }

    /// The system's settings and launch arguments still count.
    func testSystemSettingsAreStillRead() {
        XCTAssertNotNil(UserDefaults.standard.array(forKey: "AppleLanguages"))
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
