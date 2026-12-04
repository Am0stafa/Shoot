import Cocoa
import XCTest

/// A preview held for a take stays off screen until the take ends, even if
/// its editor closes meanwhile; otherwise it lands in the recording.
@MainActor
final class FloatingPreviewTakeHoldTests: XCTestCase {

    func testAHeldPreviewMayNotAppearUntilReleased() {
        let preview = FloatingThumbnailController(image: ImageProbe.solidImage())
        XCTAssertTrue(preview.mayAppearOnScreen)
        preview.holdOffScreen()
        XCTAssertTrue(preview.isHeldOffScreen)
        XCTAssertFalse(preview.mayAppearOnScreen)
        preview.releaseOffScreenHold()
        XCTAssertFalse(preview.isHeldOffScreen)
        XCTAssertTrue(preview.mayAppearOnScreen)
    }

    func testAPreviewWhoseEditorClosesDuringATakeStaysHidden() {
        withDefaults([ThumbnailEditBehavior.userDefaultsKey: ThumbnailEditBehavior.returnAfterClose.rawValue]) {
            let preview = FloatingThumbnailController(image: ImageProbe.solidImage())
            preview.openEditor()
            XCTAssertTrue(preview.isSuspended, "waiting for its editor")

            preview.holdOffScreen()
            preview.editorDidClose(returnTo: .zero)
            XCTAssertFalse(preview.isSuspended, "back on the stack")
            XCTAssertFalse(preview.mayAppearOnScreen, "but not on screen during the take")

            preview.releaseOffScreenHold()
            XCTAssertTrue(preview.mayAppearOnScreen)
        }
    }
}
