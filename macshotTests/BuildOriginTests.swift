import Security
import XCTest

/// A build made from source must never start Sparkle: the feed ships the
/// upstream release, which would replace the local build. Only a Developer ID
/// signature counts as a distributed release.
final class BuildOriginTests: XCTestCase {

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
}
