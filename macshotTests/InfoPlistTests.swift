import Foundation
import UniformTypeIdentifiers
import XCTest

/// The document types in Info.plist decide which app Finder opens a file with.
/// macshot belongs under "Open With" for images and videos, never as their
/// default app: on macOS 27, LaunchServices made macshot the default for every
/// .mp4 and .m4v because it was the only app claiming them as an Editor, even
/// at Alternate rank (#546). Only the .macshot project type is macshot's own.
///
/// Reads the repository's Info.plist (via `#filePath`): the tests have no host
/// app, so `Bundle.main` is the test runner.
final class InfoPlistTests: XCTestCase {

    private static let infoPlistURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // macshotTests
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("macshot/Info.plist")

    /// Uniform type identifiers macshot declares itself.
    private static let ownTypePrefix = "com.sw33tlie.macshot."

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.infoPlistURL)
        return try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            "\(Self.infoPlistURL.path) is not a dictionary")
    }

    private func documentTypes() throws -> [[String: Any]] {
        try XCTUnwrap(infoPlist()["CFBundleDocumentTypes"] as? [[String: Any]],
                      "Info.plist declares no document types")
    }

    private func contentTypes(of documentType: [String: Any]) -> [String] {
        documentType["LSItemContentTypes"] as? [String] ?? []
    }

    func testTypesOwnedByOtherAppsAreOnlyViewedAtAlternateRank() throws {
        var checked = 0
        for documentType in try documentTypes() {
            let name = documentType["CFBundleTypeName"] as? String ?? "unnamed"
            let foreign = contentTypes(of: documentType).filter { !$0.hasPrefix(Self.ownTypePrefix) }
            guard !foreign.isEmpty else { continue }
            checked += 1
            XCTAssertEqual(documentType["CFBundleTypeRole"] as? String, "Viewer", """
                "\(name)" claims \(foreign.joined(separator: ", ")) as an editor. LaunchServices then \
                prefers macshot over the apps that view those files, and double-clicking one opens macshot.
                """)
            XCTAssertEqual(documentType["LSHandlerRank"] as? String, "Alternate",
                           "\"\(name)\" must rank below the apps that own \(foreign.joined(separator: ", "))")
        }
        XCTAssertGreaterThanOrEqual(checked, 2, "expected the image and video types; did the plist change shape?")
    }

    func testEveryPublicAndAppleTypeIsClaimedAsAViewer() throws {
        // The narrower rule from #546, stated directly: system-defined types
        // (public.*, com.apple.*) are never claimed for editing.
        for documentType in try documentTypes() {
            let system = contentTypes(of: documentType).filter { $0.hasPrefix("public.") || $0.hasPrefix("com.apple.") }
            guard !system.isEmpty else { continue }
            XCTAssertEqual(documentType["CFBundleTypeRole"] as? String, "Viewer",
                           "\(system.joined(separator: ", ")) must be claimed with role Viewer")
        }
    }

    func testTheProjectTypeStaysMacshotsOwn() throws {
        let project = try XCTUnwrap(
            documentTypes().first { contentTypes(of: $0) == [MacshotProjectFile.typeIdentifier] },
            "no document type for \(MacshotProjectFile.typeIdentifier)")
        XCTAssertEqual(project["CFBundleTypeRole"] as? String, "Editor", "macshot edits and saves its projects")
        XCTAssertEqual(project["LSHandlerRank"] as? String, "Owner", "a .macshot file should open in macshot")

        let exported = try XCTUnwrap(infoPlist()["UTExportedTypeDeclarations"] as? [[String: Any]])
        let declaration = try XCTUnwrap(
            exported.first { $0["UTTypeIdentifier"] as? String == MacshotProjectFile.typeIdentifier },
            "the project type is claimed but never declared")
        let tags = declaration["UTTypeTagSpecification"] as? [String: Any]
        XCTAssertEqual(tags?["public.filename-extension"] as? [String], [MacshotProjectFile.fileExtension])
    }

    func testImagesAndVideosStillOfferMacshotUnderOpenWith() throws {
        // The fix changes how strongly macshot claims these types, not whether
        // it does: Open With and dropping on the Dock icon rely on the claims.
        let claimed = Set(try documentTypes().flatMap(contentTypes(of:)))
        for type in ["public.png", "public.jpeg", "public.heic", "public.mpeg-4",
                     "com.apple.quicktime-movie", "com.apple.m4v-video"] {
            XCTAssertTrue(claimed.contains(type), "\(type) is no longer offered to macshot")
        }
    }

    func testEveryClaimedTypeOpensInTheMatchingEditor() throws {
        // Finder offers macshot for these types, so a file of each one has to
        // reach the editor its document type names, not be dropped.
        let editors: [String: OpenedFileKind] = ["macshot Project": .project, "Image": .image, "Video": .video]
        for documentType in try documentTypes() {
            let name = documentType["CFBundleTypeName"] as? String ?? "unnamed"
            let editor = try XCTUnwrap(editors[name], "no editor is known for document type \"\(name)\"")
            for identifier in contentTypes(of: documentType) {
                // The project type is declared by this plist, which the test
                // runner hasn't registered, so its extension comes from the code.
                // Every other type is checked for each of its extensions, not
                // just the preferred one: Finder offers macshot for all of them.
                let fileExtensions = identifier == MacshotProjectFile.typeIdentifier
                    ? [MacshotProjectFile.fileExtension]
                    : UTType(identifier)?.tags[.filenameExtension] ?? []
                XCTAssertFalse(fileExtensions.isEmpty, "\(identifier) has no file extension")
                for fileExtension in fileExtensions {
                    XCTAssertEqual(OpenedFileKind(fileURL: URL(fileURLWithPath: "/tmp/file.\(fileExtension)")), editor,
                                   "a .\(fileExtension) file (\(identifier)) must open in the \(name) editor")
                }
            }
        }
    }
}
