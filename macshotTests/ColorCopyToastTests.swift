import Cocoa
import XCTest

/// Copying a color and capturing again right away is normal, and no toast may
/// be in a capture.
@MainActor
final class ColorCopyToastTests: XCTestCase {

    /// Ordering a stationary window out leaves it on the screen.
    func testItCanBeTakenOffTheScreen() {
        let panel = ColorCopyToastController.makePanel(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        defer { panel.close() }
        XCTAssertFalse(panel.collectionBehavior.contains(.stationary))
        XCTAssertFalse(panel.hidesOnDeactivate)
    }

    func testDismissingItDoesNotWaitForItsFade() {
        ColorCopyToastController.show(color: .red, text: "#FF0000")
        XCTAssertTrue(ColorCopyToastController.isShowing)
        ColorCopyToastController.dismiss()
        XCTAssertFalse(ColorCopyToastController.isShowing)
    }
}
