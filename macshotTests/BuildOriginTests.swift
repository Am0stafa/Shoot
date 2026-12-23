import Security
import XCTest

/// A build made from source must never start Sparkle: the feed ships the
/// upstream release, which would replace the local build. A distributed
/// release needs both a Developer ID signature and an update feed;
/// scripts/build-local.sh strips the feed from what it builds.
final class BuildOriginTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-build-origin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// An app bundle on disk with the given Info.plist entries. Each bundle
    /// gets its own path, so Bundle's per-path cache can't mix them up.
    private func makeBundle(_ info: [String: Any]) throws -> Bundle {
        let app = scratch.appendingPathComponent("Fake-\(UUID().uuidString).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleIdentifier": "com.example.build-origin-test",
                                    "CFBundlePackageType": "APPL"]
        plist.merge(info) { _, new in new }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(Bundle(url: app))
    }

    private let feed = "https://raw.githubusercontent.com/sw33tLie/macshot/main/appcast.xml"

    // MARK: - Signature

    func testTheDeveloperIDRequirementParses() {
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(
            BuildOrigin.developerIDRequirement as CFString, [], &requirement)
        XCTAssertEqual(status, errSecSuccess)
        XCTAssertNotNil(requirement)
    }

    func testAnAppleSignedAppIsNotADeveloperIDRelease() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: calculator.path))
        XCTAssertFalse(BuildOrigin.isDeveloperIDSigned(calculator))
    }

    func testTheLocallyBuiltTestBundleIsNotADeveloperIDRelease() {
        let bundle = Bundle(for: BuildOriginTests.self).bundleURL
        XCTAssertFalse(BuildOrigin.isDeveloperIDSigned(bundle))
    }

    func testAMissingBundleIsNotADeveloperIDRelease() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-missing-\(UUID().uuidString).app")
        XCTAssertFalse(BuildOrigin.isDeveloperIDSigned(missing))
    }

    /// Copy Diagnostics says how a copy is signed. Whether macOS keeps its
    /// permissions across an update depends on it.
    func testTheKindOfSignature() throws {
        XCTAssertEqual(BuildOrigin.signing(of: try makeBundle([:]).bundleURL), .unsigned)
        XCTAssertEqual(BuildOrigin.signing(of: scratch.appendingPathComponent("missing.app")), .unsigned)
        #if arch(arm64)
        // Apple silicon runs nothing without at least such a signature.
        XCTAssertEqual(BuildOrigin.signing(of: Bundle(for: BuildOriginTests.self).bundleURL), .adHoc)
        #endif
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: calculator.path))
        XCTAssertEqual(BuildOrigin.signing(of: calculator), .apple)
    }

    // MARK: - Update feed

    func testABuildWithoutAFeedIsNotAReleaseEvenWithADeveloperIDSignature() throws {
        // The case the feed check exists for: the user's own Developer ID
        // certificate signing a build made from source.
        let bundle = try makeBundle([:])
        XCTAssertFalse(BuildOrigin.hasUpdateFeed(bundle))
        XCTAssertFalse(BuildOrigin.isDistributedRelease(bundle, isDeveloperIDSigned: { _ in true }))
    }

    func testABlankFeedIsNoFeed() throws {
        let bundle = try makeBundle(["SUFeedURL": "  \n"])
        XCTAssertFalse(BuildOrigin.hasUpdateFeed(bundle))
        XCTAssertFalse(BuildOrigin.isDistributedRelease(bundle, isDeveloperIDSigned: { _ in true }))
    }

    func testADeveloperIDSignedBuildWithAFeedIsARelease() throws {
        let bundle = try makeBundle(["SUFeedURL": feed])
        var checkedURL: URL?
        XCTAssertTrue(BuildOrigin.isDistributedRelease(bundle, isDeveloperIDSigned: { url in
            checkedURL = url
            return true
        }))
        XCTAssertEqual(checkedURL?.standardizedFileURL, bundle.bundleURL.standardizedFileURL,
                       "The signature check must look at the bundle itself")
    }

    func testAFeedWithoutADeveloperIDSignatureIsNotARelease() throws {
        let bundle = try makeBundle(["SUFeedURL": feed])
        XCTAssertTrue(BuildOrigin.hasUpdateFeed(bundle))
        XCTAssertFalse(BuildOrigin.isDistributedRelease(bundle, isDeveloperIDSigned: { _ in false }))
        // The real signature check: this scratch bundle isn't signed at all.
        XCTAssertFalse(BuildOrigin.isDistributedRelease(bundle))
    }

    func testTheTestProcessIsNotADistributedRelease() {
        XCTAssertFalse(BuildOrigin.isDistributedRelease)
    }

    // MARK: - Source revision

    func testABuildFromSourceShowsItsRevisionAfterTheBuildNumber() throws {
        let bundle = try makeBundle(["CFBundleVersion": "1058",
                                     BuildOrigin.sourceRevisionKey: "production-ready@19fd309b2e-dirty"])
        XCTAssertEqual(BuildOrigin.sourceRevision(of: bundle), "production-ready@19fd309b2e-dirty")
        XCTAssertEqual(BuildOrigin.buildDescription(of: bundle), "1058, production-ready@19fd309b2e-dirty")
        // The About tab's existing format string takes it as its build part.
        XCTAssertEqual(String(format: "Version %@ (%@)", "4.5.0", BuildOrigin.buildDescription(of: bundle)),
                       "Version 4.5.0 (1058, production-ready@19fd309b2e-dirty)")
    }

    func testAReleaseShowsOnlyItsBuildNumber() throws {
        let bundle = try makeBundle(["CFBundleVersion": "121", "SUFeedURL": feed])
        XCTAssertNil(BuildOrigin.sourceRevision(of: bundle))
        XCTAssertEqual(BuildOrigin.buildDescription(of: bundle), "121")
    }

    func testABlankOrMissingStampIsIgnored() throws {
        let blank = try makeBundle(["CFBundleVersion": "7", BuildOrigin.sourceRevisionKey: " "])
        XCTAssertNil(BuildOrigin.sourceRevision(of: blank))
        XCTAssertEqual(BuildOrigin.buildDescription(of: blank), "7")
        let bare = try makeBundle([:])
        XCTAssertEqual(BuildOrigin.buildDescription(of: bare), "?")
    }

    /// What goes into a log or a report has the commit but not the branch,
    /// which can be named after a person or a customer.
    func testTheVersionTextNamesTheCommitAndNotTheBranch() throws {
        let built = try makeBundle(["CFBundleShortVersionString": "5.2.0", "CFBundleVersion": "1058",
                                    BuildOrigin.sourceRevisionKey: "anna/offer-for-acme@19fd309b2e-dirty"])
        XCTAssertEqual(BuildOrigin.versionText(of: built), "5.2.0 (1058, 19fd309b2e-dirty)")
        let release = try makeBundle(["CFBundleShortVersionString": "5.2.0", "CFBundleVersion": "121"])
        XCTAssertEqual(BuildOrigin.versionText(of: release), "5.2.0 (121)")
    }

    // MARK: - About panel

    /// AppKit shows "Version <.applicationVersion> (<.version>)". The marketing
    /// version must stay CFBundleShortVersionString; the revision belongs in
    /// the build slot.
    func testTheAboutPanelShowsTheRevisionInTheBuildSlotAndKeepsTheVersion() throws {
        let bundle = try makeBundle(["CFBundleShortVersionString": "4.5.0-beta.2", "CFBundleVersion": "1066",
                                     BuildOrigin.sourceRevisionKey: "production-ready@37ba6f4280"])
        let options = BuildOrigin.aboutPanelOptions(of: bundle)
        XCTAssertEqual(options[.version] as? String, "1066, production-ready@37ba6f4280")
        XCTAssertNil(options[.applicationVersion], "That slot is the marketing version, shown before the build")
        XCTAssertEqual(Set(options.keys), [.version], "Everything else keeps AppKit's defaults")
    }

    func testTheAboutPanelOfAReleaseShowsItsBuildNumber() throws {
        let bundle = try makeBundle(["CFBundleShortVersionString": "4.5.0", "CFBundleVersion": "121", "SUFeedURL": feed])
        let options = BuildOrigin.aboutPanelOptions(of: bundle)
        XCTAssertEqual(options[.version] as? String, "121")
        XCTAssertNil(options[.applicationVersion])
    }
}
