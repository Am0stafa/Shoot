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

/// Finder's Open With, the Dock icon and macshot://open?file= pick the editor
/// for a file the same way.
final class OpenedFileKindTests: XCTestCase {

    private func kind(_ name: String) -> OpenedFileKind? {
        OpenedFileKind(fileURL: URL(fileURLWithPath: "/tmp/\(name)"))
    }

    func testVideosOpenInTheVideoEditor() {
        for name in ["take.mp4", "Demo.MOV", "clip.m4v"] {
            XCTAssertEqual(kind(name), .video, name)
        }
    }

    func testImagesOpenInTheImageEditorAndProjectsAsProjects() {
        for name in ["shot.png", "photo.JPG", "photo.jpeg", "scan.tiff", "live.heic", "web.webp", "icon.icns"] {
            XCTAssertEqual(kind(name), .image, name)
        }
        XCTAssertEqual(kind("loop.gif"), .image, "a GIF opens as an image; Open Video... trims one")
        XCTAssertEqual(kind("mockup.macshot"), .project)
        XCTAssertEqual(kind("MOCKUP.MACSHOT"), .project)
    }

    func testFilesMacshotDoesNotOpenAreLeftAlone() {
        for name in ["notes.txt", "paper.pdf", "archive.zip", "no-extension"] {
            XCTAssertNil(kind(name), name)
        }
    }

    func testALinkOpensAVideoInTheVideoEditor() {
        // Before, every file named by macshot://open?file= went to the image
        // editor, so a recording could not be reopened from Raycast or a script.
        let link = { (path: String) in OpenedFileKind(linkedFileURL: URL(fileURLWithPath: path)) }
        XCTAssertEqual(link("/Users/me/Movies/take.mp4"), .video)
        XCTAssertEqual(link("/Users/me/Movies/take.mov"), .video)
        XCTAssertEqual(link("/Users/me/Documents/mockup.macshot"), .project)
        XCTAssertEqual(link("/Users/me/Desktop/shot.png"), .image)
        XCTAssertEqual(link("/Users/me/Desktop/scan.pdf"), .image, "anything else is still tried as an image, as before")
    }
}
