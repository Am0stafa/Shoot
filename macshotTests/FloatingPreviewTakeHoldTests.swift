import Cocoa
import XCTest

/// A preview held for a take stays off screen until the take ends, even if
/// its editor closes meanwhile; otherwise it lands in the recording. These
/// tests put a real preview on screen and look at its window.
@MainActor
final class FloatingPreviewTakeHoldTests: XCTestCase {

    /// Runs `body` with a preview that is on screen. It opens just past the
    /// screen's edge, where every preview slides in from, and the test never
    /// runs the event loop that would slide it in.
    private func withShownPreview(whileEditing: ThumbnailEditBehavior = .dismiss, leavesAfter seconds: Int = 0,
                                  _ body: (FloatingThumbnailController) throws -> Void) throws {
        guard let screen = NSScreen.preferred else { throw XCTSkip("no screen in this environment") }
        try withDefaults([ThumbnailEditBehavior.userDefaultsKey: whileEditing.rawValue,
                          "thumbnailAutoDismiss": seconds]) {
            let preview = FloatingThumbnailController(image: ImageProbe.solidImage())
            preview.show(at: NSPoint(x: screen.visibleFrame.maxX, y: screen.visibleFrame.minY), corner: .bottomRight)
            defer { preview.dismiss() }
            try XCTSkipUnless(preview.isOnScreen, "windows can't be shown in this environment")
            try body(preview)
        }
    }

    func testAPreviewLeavesTheScreenForATakeAndComesBack() throws {
        try withShownPreview { preview in
            preview.holdOffScreen()
            XCTAssertTrue(preview.isHeldOffScreen)
            XCTAssertFalse(preview.isOnScreen, "it would be recorded")

            preview.releaseOffScreenHold()
            XCTAssertFalse(preview.isHeldOffScreen)
            XCTAssertTrue(preview.isOnScreen)
        }
    }

    /// It used to be gone after any take longer than its few seconds.
    func testAPreviewDoesNotExpireDuringATake() throws {
        try withShownPreview(leavesAfter: 60) { preview in
            XCTAssertTrue(preview.isCountingDown)
            preview.holdOffScreen()
            XCTAssertFalse(preview.isCountingDown)
            // An open editor's Copy gives the card its time again.
            preview.restartAutoDismiss()
            XCTAssertFalse(preview.isCountingDown)

            preview.releaseOffScreenHold()
            XCTAssertTrue(preview.isCountingDown, "it has its full time once it can be seen")
        }
    }

    /// The capture starts in the same moment. A card that fades out would
    /// still be in it.
    func testAPreviewLeavesTheScreenAtOnce() throws {
        try withShownPreview { preview in
            let id = try XCTUnwrap(preview.windowNumber)
            CATransaction.flush()
            try XCTSkipUnless(WindowServerProbe.shows(id), "windows can't be shown in this environment")
            preview.hideWindow()
            CATransaction.flush()
            XCTAssertFalse(WindowServerProbe.shows(id))
        }
    }

    /// The overlay's teardown shows the previews it hid for the capture.
    func testShowingThePreviewsAgainDoesNotShowAHeldOne() throws {
        try withShownPreview { preview in
            preview.holdOffScreen()
            preview.showWindow()
            XCTAssertFalse(preview.isOnScreen)
        }
    }

    func testAPreviewWhoseEditorClosesDuringATakeStaysHidden() throws {
        try withShownPreview(whileEditing: .returnAfterClose) { preview in
            preview.openEditor()
            XCTAssertTrue(preview.isSuspended, "waiting for its editor")
            XCTAssertFalse(preview.isOnScreen)

            preview.holdOffScreen()
            preview.editorDidClose(returnTo: nil)
            XCTAssertFalse(preview.isSuspended, "back on the stack")
            XCTAssertFalse(preview.isOnScreen, "but not on screen during the take")

            preview.releaseOffScreenHold()
            XCTAssertTrue(preview.isOnScreen)
        }
    }

    /// The end of a take is not the end of an edit.
    func testTheEndOfATakeLeavesAPreviewWaitingForItsEditorHidden() throws {
        try withShownPreview(whileEditing: .returnAfterClose) { preview in
            preview.openEditor()
            preview.holdOffScreen()
            preview.releaseOffScreenHold()
            XCTAssertFalse(preview.isOnScreen, "its editor is still open")

            preview.editorDidClose(returnTo: nil)
            XCTAssertTrue(preview.isOnScreen)
        }
    }
}
