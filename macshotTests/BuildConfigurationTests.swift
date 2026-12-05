import XCTest

/// Guards for project settings that building from source depends on. They
/// read the project file from the source tree, like the other source scans.
final class BuildConfigurationTests: XCTestCase {

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    private func lines(of relativePath: String) throws -> [Substring] {
        let text = try String(contentsOf: Self.repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    /// A pinned team makes every signed Debug build (Cmd+R) fail on a Mac
    /// without that team's certificate; with no team Xcode signs to run
    /// locally. The OCR service target arrived from upstream with the team
    /// still set, after the app target had been fixed, so check every target.
    func testNoTargetPinsADevelopmentTeam() throws {
        let project = try lines(of: "macshot.xcodeproj/project.pbxproj")
        var pinned: [String] = []
        var unpinned = 0
        for (index, line) in project.enumerated() where line.contains("DEVELOPMENT_TEAM = ") {
            if line.range(of: #"DEVELOPMENT_TEAM = [A-Z0-9]{10};"#, options: .regularExpression) != nil {
                pinned.append("project.pbxproj:\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            } else {
                unpinned += 1
            }
        }
        XCTAssertEqual(pinned, [], "Set DEVELOPMENT_TEAM to \"\" so the project builds on any Mac")
        // The app, its tests and the OCR service each have Debug and Release.
        XCTAssertGreaterThanOrEqual(unpinned, 6, "The scan no longer finds the team settings it guards")
    }

    /// Command-line build settings apply to every target, so a script that
    /// overrode the product name or bundle id for the offline variant also
    /// renamed the embedded OCR service; OCRServiceClient then can't find
    /// macshotOCR.xpc. Scripts pick a variant with MACSHOT_BUNDLE_ID and
    /// MACSHOT_PRODUCT_NAME instead.
    func testNoScriptOverridesTheProductIdentityForEveryTarget() throws {
        var offenders: [String] = []
        var scanned = 0
        for folder in ["scripts", ".github/workflows"] {
            let url = Self.repoRoot.appendingPathComponent(folder)
            for file in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            where file.hasSuffix(".sh") || file.hasSuffix(".yml") {
                scanned += 1
                for (index, line) in try lines(of: "\(folder)/\(file)").enumerated()
                where line.range(of: #"(^|[^A-Z_])PRODUCT_(BUNDLE_IDENTIFIER|NAME)="#,
                                 options: .regularExpression) != nil {
                    offenders.append("\(folder)/\(file):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 3, "The scan no longer finds the build scripts")
        XCTAssertEqual(offenders, [], "Use MACSHOT_BUNDLE_ID / MACSHOT_PRODUCT_NAME")
    }

    /// Releases find their updates through the feed in the source Info.plist,
    /// and BuildOrigin only treats a bundle with a feed as a release. Builds
    /// made from source lose the feed in scripts/build-local.sh, never here.
    func testTheSourceInfoPlistKeepsTheReleaseUpdateFeed() throws {
        let data = try Data(contentsOf: Self.repoRoot.appendingPathComponent("macshot/Info.plist"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let feed = try XCTUnwrap(plist["SUFeedURL"] as? String)
        XCTAssertTrue(feed.hasPrefix("https://"), feed)
        XCTAssertFalse((plist["SUPublicEDKey"] as? String ?? "").isEmpty)
        XCTAssertNil(plist[BuildOrigin.sourceRevisionKey], "Only scripts/build-local.sh stamps the revision")
    }

    /// scripts/build-local.sh trusts a running copy that is out of the Dock
    /// to have no image editor open only when its Info.plist declares the
    /// DockPresence rule; any other copy is asked about before it quits.
    /// An upstream sync that rewrites Info.plist must keep the key, and the
    /// script must read the same one, on running copies and in verify_bundle.
    func testTheSourceInfoPlistDeclaresTheDockRuleTheInstallScriptReads() throws {
        let data = try Data(contentsOf: Self.repoRoot.appendingPathComponent("macshot/Info.plist"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist[DockPresence.infoPlistKey] as? Bool, true)
        let readers = try lines(of: "scripts/build-local.sh").filter { line in
            line.contains(DockPresence.infoPlistKey) && !line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
        }
        XCTAssertFalse(readers.isEmpty, "scripts/build-local.sh no longer reads \(DockPresence.infoPlistKey)")
    }
}
