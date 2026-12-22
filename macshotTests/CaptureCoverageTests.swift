import CoreGraphics
import XCTest

/// On some macOS 26+ setups `SCScreenshotManager.captureScreenshot(rect:)`
/// returns a buffer of the requested Retina size with only the 1x content
/// painted in the top-left quadrant and the rest transparent. Such a capture
/// must be rejected so the content-filter path takes over.
final class CaptureCoverageTests: XCTestCase {

    /// An image whose top-left `paintedWidth` x `paintedHeight` pixels (image
    /// space, y down) are opaque and the rest left transparent.
    private func capture(width: Int, height: Int, paintedWidth: Int, paintedHeight: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        // CGContext has a bottom-left origin: the image's top rows are the high y.
        context.fill(CGRect(x: 0, y: height - paintedHeight, width: paintedWidth, height: paintedHeight))
        return try XCTUnwrap(context.makeImage())
    }

    func testAFullyPaintedCaptureIsAccepted() throws {
        let image = try capture(width: 512, height: 288, paintedWidth: 512, paintedHeight: 288)
        XCTAssertFalse(ScreenCaptureManager.isUnderPaintedCapture(image))
    }

    func testOneXContentInATwoXBufferIsRejected() throws {
        // 5120x2880 requested, 2560x1440 painted — scaled down to keep the test fast.
        let image = try capture(width: 512, height: 288, paintedWidth: 256, paintedHeight: 144)
        XCTAssertTrue(ScreenCaptureManager.isUnderPaintedCapture(image))
    }

    func testAShortPaintedHeightIsStillRejected() throws {
        // The reported file: 5120x2820 canvas, content about 2560x1410.
        let image = try capture(width: 512, height: 282, paintedWidth: 256, paintedHeight: 141)
        XCTAssertTrue(ScreenCaptureManager.isUnderPaintedCapture(image))
    }

    func testClearCornersAloneDoNotRejectACapture() throws {
        // A fully painted display whose four corner pixels came back clear,
        // as a rounded-corner mask would leave them.
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 512, height: 288,
            bitsPerComponent: 8, bytesPerRow: 512 * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 288))
        for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 504, y: 0), CGPoint(x: 0, y: 280), CGPoint(x: 504, y: 280)] {
            context.clear(CGRect(origin: corner, size: CGSize(width: 8, height: 8)))
        }
        let image = try XCTUnwrap(context.makeImage())
        XCTAssertFalse(ScreenCaptureManager.isUnderPaintedCapture(image))
    }

    func testAnEmptyCaptureIsRejected() throws {
        let image = try capture(width: 64, height: 36, paintedWidth: 0, paintedHeight: 0)
        XCTAssertTrue(ScreenCaptureManager.isUnderPaintedCapture(image))
    }

    func testASinglePixelCaptureIsJudgedByThatPixel() throws {
        XCTAssertFalse(ScreenCaptureManager.isUnderPaintedCapture(
            try capture(width: 1, height: 1, paintedWidth: 1, paintedHeight: 1)))
        XCTAssertTrue(ScreenCaptureManager.isUnderPaintedCapture(
            try capture(width: 1, height: 1, paintedWidth: 0, paintedHeight: 0)))
    }
}

/// Displays are captured one at a time, the one under the pointer first
/// (replayd serializes concurrent requests and charges far more for each
/// queued one). When the rect path gives up part way, the content-filter path
/// captures only the displays not handed over yet, in the same order.
final class CaptureOrderTests: XCTestCase {
    private let displays = ["left", "main", "right", "above"]

    func testThePointerDisplayComesFirstAndTheOthersKeepTheirOrder() {
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "right"), [2, 0, 1, 3])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "above"), [3, 0, 1, 2])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "left"), [0, 1, 2, 3])
    }

    func testWithoutAKnownPointerDisplayTheGivenOrderIsKept() {
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: nil), [0, 1, 2, 3])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "unplugged"), [0, 1, 2, 3])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: [String](), pointerDisplay: "main"), [])
    }

    func testDisplaysAlreadyHandedOverAreSkipped() {
        // The rect path showed the pointer's display, then gave up on the next.
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "right",
                                                         delivered: ["right"]), [0, 1, 3])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "right",
                                                         delivered: ["right", "left"]), [1, 3])
        // It failed on the pointer's display but showed another one: the
        // pointer's display still comes first.
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "right",
                                                         delivered: ["main"]), [2, 0, 3])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: "main",
                                                         delivered: displays), [])
        // A display handed over and since unplugged changes nothing.
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: nil,
                                                         delivered: ["unplugged"]), [0, 1, 2, 3])
    }

    func testOnlyTheDisplaysACaptureNeedsAreCaptured() {
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, only: ["right"], pointerDisplay: nil), [2])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, only: ["above", "left"],
                                                         pointerDisplay: "above"), [3, 0])
        // The rect path delivered it already, or it was unplugged meanwhile.
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, only: ["right"], pointerDisplay: nil,
                                                         delivered: ["right"]), [])
        XCTAssertEqual(ScreenCaptureManager.captureOrder(of: displays, only: ["unplugged"], pointerDisplay: nil), [])
    }

    /// Whatever was handed over and wherever the pointer is, every other
    /// display is captured exactly once: the pointer's first, the rest in
    /// their given order.
    func testEveryDisplayNotHandedOverIsCapturedOnceInOrder() {
        let pointers: [String?] = [nil, "left", "main", "right", "above", "unplugged"]
        for pointer in pointers {
            for mask in 0..<(1 << displays.count) {
                let delivered = displays.indices.filter { (mask & (1 << $0)) != 0 }.map { displays[$0] }
                let order = ScreenCaptureManager.captureOrder(of: displays, pointerDisplay: pointer,
                                                              delivered: delivered)
                let remaining = displays.indices.filter { !delivered.contains(displays[$0]) }
                let label = "pointer \(pointer ?? "none"), handed over \(delivered)"
                XCTAssertEqual(order.sorted(), remaining, label)
                if let pointer, let first = displays.firstIndex(of: pointer), !delivered.contains(pointer) {
                    XCTAssertEqual(order, [first] + remaining.filter { $0 != first }, label)
                } else {
                    XCTAssertEqual(order, remaining, label)
                }
            }
        }
    }
}
