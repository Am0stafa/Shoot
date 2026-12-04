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

/// Every URL macshot is asked to open goes through `OpenRoute` before any
/// action runs, so these pin down what each request does.
final class OpenRouteTests: XCTestCase {

    private func link(_ string: String) -> URL { URL(string: string)! }
    private func file(_ path: String) -> URL { URL(fileURLWithPath: path) }

    func testALinkIsIgnoredWhenTheSettingWasNeverStored() {
        withDefaults([URLSchemeAccess.enabledKey: nil]) {
            // capture-fullscreen copies the whole screen without a click:
            // a fresh install must not do it for any app or web page.
            XCTAssertEqual(OpenRoute(url: link("macshot://capture-fullscreen")), .ignoredLink)
            XCTAssertEqual(OpenRoute(url: link("macshot://open?file=/Users/me/Movies/take.mp4")), .ignoredLink)
        }
    }

    func testALinkIsIgnoredWhenTheUserTurnedLinksOff() {
        withDefaults([URLSchemeAccess.enabledKey: false]) {
            XCTAssertEqual(OpenRoute(url: link("macshot://capture")), .ignoredLink)
            XCTAssertEqual(OpenRoute(url: link("macshot://history")), .ignoredLink)
        }
    }

    func testALinkRunsItsActionOnceTurnedOn() {
        withDefaults([URLSchemeAccess.enabledKey: true]) {
            XCTAssertEqual(OpenRoute(url: link("macshot://capture-fullscreen")), .linkAction("capture-fullscreen"))
            XCTAssertEqual(OpenRoute(url: link("macshot://ocr-translate?target=de")), .linkAction("ocr-translate"))
            XCTAssertEqual(OpenRoute(url: link("macshot://edit?id=1234")), .linkAction("edit"))
        }
    }

    func testTheSwitchIgnoresTheCaseOfTheScheme() {
        XCTAssertEqual(OpenRoute(url: link("MACSHOT://capture-fullscreen"), linksEnabled: false), .ignoredLink)
        XCTAssertEqual(OpenRoute(url: link("Macshot://capture"), linksEnabled: true), .linkAction("capture"))
    }

    func testOpenFileLinkOpensAVideoInTheVideoEditor() {
        XCTAssertEqual(OpenRoute(url: link("macshot://open?file=/Users/me/Movies/take.mp4"), linksEnabled: true),
                       .file(.video, file("/Users/me/Movies/take.mp4")))
        XCTAssertEqual(OpenRoute(url: link("macshot://open?file=/Users/me/Movies/My%20Demo.mov"), linksEnabled: true),
                       .file(.video, file("/Users/me/Movies/My Demo.mov")))
    }

    func testOpenFileLinkOpensProjectsAndImagesInTheirEditors() {
        XCTAssertEqual(OpenRoute(url: link("macshot://open?file=/Users/me/mockup.macshot"), linksEnabled: true),
                       .file(.project, file("/Users/me/mockup.macshot")))
        XCTAssertEqual(OpenRoute(url: link("macshot://open?file=/Users/me/shot.png"), linksEnabled: true),
                       .file(.image, file("/Users/me/shot.png")))
    }

    func testAnOpenLinkWithoutAFileDoesNothing() {
        XCTAssertEqual(OpenRoute(url: link("macshot://open"), linksEnabled: true), .unsupported)
        XCTAssertEqual(OpenRoute(url: link("macshot://open?file="), linksEnabled: true), .unsupported)
        XCTAssertEqual(OpenRoute(url: link("macshot:"), linksEnabled: true), .unsupported)
    }

    func testFilesFromFinderDoNotDependOnTheLinkSwitch() {
        for enabled in [false, true] {
            XCTAssertEqual(OpenRoute(url: file("/Users/me/Movies/take.mp4"), linksEnabled: enabled),
                           .file(.video, file("/Users/me/Movies/take.mp4")))
            XCTAssertEqual(OpenRoute(url: file("/Users/me/shot.png"), linksEnabled: enabled),
                           .file(.image, file("/Users/me/shot.png")))
            XCTAssertEqual(OpenRoute(url: file("/Users/me/notes.txt"), linksEnabled: enabled), .unsupported)
        }
    }
}
