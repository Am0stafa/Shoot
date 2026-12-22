import CoreGraphics
import XCTest

/// ScreenCaptureKit can hand over a picture of a window with nothing in most of
/// it. The overlay shows the frozen screen there, so only the file would have
/// the hole. Not every clear part is one.
final class WindowCaptureFillTests: XCTestCase {

    /// 200 × 120 pixels, drawn from the bottom left.
    private func isFilled(_ draw: (CGContext) -> Void) throws -> Bool {
        ScreenCaptureManager.isFilled(try XCTUnwrap(ImageProbe.makeImage(width: 200, height: 120) {
            $0.setFillColor(CGColor(srgbRed: 0.1, green: 0.6, blue: 0.9, alpha: 1))
            draw($0)
        }.backingCGImage))
    }

    func testAPictureWithAHoleIsNotUsed() throws {
        XCTAssertFalse(try isFilled { $0.fill(CGRect(x: 0, y: 60, width: 100, height: 60)) },
                       "the pixels of a 1x display in a picture for a 2x one")
        XCTAssertFalse(try isFilled { _ in }, "a window that keeps itself out of captures")
    }

    func testAWindowWithClearPartsIs() throws {
        XCTAssertTrue(try isFilled {
            $0.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 200, height: 120),
                              cornerWidth: 26, cornerHeight: 26, transform: nil))
            $0.fillPath()
        }, "round corners")
        XCTAssertTrue(try isFilled {
            $0.setAlpha(0.02)
            $0.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        }, "nearly clear all over")
        XCTAssertTrue(try isFilled { $0.fill(CGRect(x: 20, y: 20, width: 160, height: 30)) }, "a panel with a wide margin")
        XCTAssertTrue(try isFilled { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 120)) }, "one that is folded up")
    }
}
