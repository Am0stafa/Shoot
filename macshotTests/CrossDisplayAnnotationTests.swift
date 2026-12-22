import Cocoa
import XCTest

/// A selection that spans displays is stitched from their screenshots, which
/// carry no annotations. Copy, Save, Pin and Upload used that stitched image
/// as it was: every annotation was missing, and so was every censor.
@MainActor
final class CrossDisplayAnnotationTests: XCTestCase {

    private let settings: [String: Any?] = ["captureSnapMode": OverlayView.SnapMode.off.rawValue,
                                            "playCopySound": false, "beautifyEnabled": false,
                                            "effectsPreset": nil, "effectsBrightness": nil,
                                            "effectsContrast": nil, "effectsSaturation": nil,
                                            "effectsSharpness": nil]

    /// The display's own 120 pt, and 60 pt of the next one to its right.
    private let stitchedSize = NSSize(width: 180, height: 90)

    private func stitched(scale: Int) -> NSImage {
        NSImage(cgImage: Checkerboard.cgImage(width: Int(stitchedSize.width) * scale,
                                              height: Int(stitchedSize.height) * scale), size: stitchedSize)
    }

    private func overlay(scale: Int) -> OverlayView {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: scale)
        view.applySelection(NSRect(origin: .zero, size: stitchedSize))
        return view
    }

    private func censor(_ mode: CensorMode, _ rect: NSRect, in view: OverlayView) -> Annotation {
        let censor = Annotation(tool: .pixelate, startPoint: rect.origin,
                                endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 2)
        censor.censorMode = mode
        censor.randomSeed = 1  // Scramble's tiles, the same in every run
        view.rebakeEffect(of: censor)
        return censor
    }

    /// The strongest step between neighbouring pixels, 255 on a bare checkerboard.
    private func contrast(_ grid: PixelGrid, columns: Range<Int>, rows: Range<Int>) -> Int {
        var strongest = 0
        for y in rows {
            for x in columns.dropLast() {
                strongest = max(strongest, abs(Int(grid.rgba(x, y)[0]) - Int(grid.rgba(x + 1, y)[0])))
            }
        }
        return strongest
    }

    func testACensorReachingOverToTheNextDisplayCoversBoth() throws {
        try withDefaults(settings) {
            for scale in [1, 2] {
                for mode in CensorMode.allCases {
                    let view = overlay(scale: scale)
                    // 40 pt on this display, 40 pt on the next.
                    view.annotations = [censor(mode, NSRect(x: 80, y: 20, width: 80, height: 40), in: view)]
                    let image = try XCTUnwrap(OverlayWindowController.annotated(stitched(scale: scale), from: view))
                    XCTAssertEqual(image.size, stitchedSize)
                    let grid = try PixelGrid(image)
                    XCTAssertEqual(grid.width, Int(stitchedSize.width) * scale, "at the stitched image's own pixels")
                    let rows = 31 * scale..<69 * scale
                    XCTAssertLessThan(contrast(grid, columns: 81 * scale..<119 * scale, rows: rows), 150,
                                      "\(mode.label) at \(scale)x on this display")
                    XCTAssertLessThan(contrast(grid, columns: 121 * scale..<159 * scale, rows: rows), 150,
                                      "\(mode.label) at \(scale)x on the next display")
                    XCTAssertEqual(contrast(grid, columns: 0..<79 * scale, rows: rows), 255,
                                   "everything else is copied pixel for pixel")
                }
            }
        }
    }

    func testMakingTheOutputLeavesTheCanvasAlone() throws {
        try withDefaults(settings) {
            let view = overlay(scale: 1)
            let original = censor(.pixelate, NSRect(x: 80, y: 20, width: 80, height: 40), in: view)
            let cover = original.bakedBlurNSImage
            view.annotations = [original]
            _ = OverlayWindowController.annotated(stitched(scale: 1), from: view)
            XCTAssertEqual(original.startPoint, NSPoint(x: 80, y: 20))
            XCTAssertTrue(original.bakedBlurNSImage === cover)
            XCTAssertTrue(original.sourceImage === view.screenshotImage)
        }
    }

    /// Through the real controller, the way Pin asks for it.
    func testAPinOfTwoDisplaysHasItsCensorsAndEditsTheWholeImage() throws {
        let screen = try XCTUnwrap(NSScreen.main, "no main screen in this environment")
        try withDefaults(settings) {
            let controller = OverlayWindowController(screen: screen)
            defer { controller.tearDown() }
            controller.setScreenshot(Checkerboard.cgImage(width: Int(screen.frame.width), height: Int(screen.frame.height)))
            controller.applySelection(NSRect(origin: .zero, size: stitchedSize))
            let view = try XCTUnwrap(OverlayProbe.view(of: controller))
            view.annotations = [censor(.solid, NSRect(x: 100, y: 20, width: 60, height: 40), in: view)]
            let delegate = OverlayRequestRecorder()
            delegate.crossScreenImage = stitched(scale: 1)
            controller.overlayDelegate = delegate

            controller.overlayViewDidRequestPin()

            let pin = try PixelGrid(try XCTUnwrap(delegate.pinned))
            XCTAssertEqual(pin.width, 180)
            XCTAssertEqual(pin.rgba(110, 50), [0, 0, 0, 255])
            XCTAssertEqual(pin.rgba(111, 50), [0, 0, 0, 255])
            XCTAssertEqual(contrast(pin, columns: 101..<159, rows: 31..<69), 0, "the censor covers both displays")
            XCTAssertEqual(delegate.annotationData?.rawImage.size, stitchedSize,
                           "editing the pin again needs all of the image, not this display's part")
        }
    }
}
