import XCTest

/// Whether something was copied since an output was asked for.
@MainActor
final class ClipboardMomentTests: XCTestCase {
    private let pasteboard = NSPasteboard(name: .init("ClipboardMomentTests-\(UUID().uuidString)"))

    override func tearDown() { pasteboard.releaseGlobally() }

    func testATextCopiedSinceIsNewer() {
        let moment = ClipboardMoment(pasteboard)
        XCTAssertTrue(moment.isCurrent)
        pasteboard.clearContents()
        pasteboard.setString("newer", forType: .string)
        XCTAssertFalse(moment.isCurrent)
        XCTAssertTrue(ClipboardMoment(pasteboard).isCurrent)
    }

    /// Its copy checks the clipboard too when it is encoded, and gives way: a
    /// recording that came in between left the screenshot nowhere.
    func testAScreenshotIsNewerWhileItIsStillBeingEncoded() async {
        let moment = ClipboardMoment(pasteboard)
        let before = pasteboard.changeCount
        let landed = await withCheckedContinuation { done in
            ImageEncoder.copyToClipboard(ImageProbe.quadrantImage(), pasteboard: pasteboard) { done.resume(returning: $0) }
            XCTAssertEqual(pasteboard.changeCount, before, "nothing is on the clipboard yet")
            XCTAssertFalse(moment.isCurrent)
        }
        XCTAssertTrue(landed)
        XCTAssertFalse(moment.isCurrent)
        XCTAssertNotNil(pasteboard.data(forType: .png))
    }
}
