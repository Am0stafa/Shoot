import Cocoa
import XCTest

/// Redactions on a snapped window. Its outputs are rendered from the window's
/// own capture by code of its own, and hold the part of the window that hangs
/// off the display, which the overlay can't show.
@MainActor
final class RedactedWindowSnapTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue, "playCopySound": false, "beautifyEnabled": false,
        "effectsPreset": nil, "effectsBrightness": nil, "effectsContrast": nil, "effectsSaturation": nil,
        "effectsSharpness": nil, "censorMode": nil, "autoRedactCensorMode": nil,
    ]
    private let display = NSRect(x: 0, y: 0, width: 120, height: 90)
    /// 40 pt on the display, 40 pt past its right edge.
    private let window = NSRect(x: 80, y: 20, width: 80, height: 40)

    /// A checkerboard window snapped on a white display, prepared like the app does it.
    private func overlay() throws -> OverlayView {
        let view = OverlayView()
        view.frame = display
        view.screenshotImage = ImageProbe.solidImage(width: 120, height: 90, color: .white)
        view.applySelection(window.intersection(display))
        view.selectionIsWindowSnap = true
        let capture = ScreenCaptureManager.WindowCapture(
            image: Checkerboard.cgImage(width: 80, height: 40),
            frame: CGRect(x: window.minX, y: display.height - window.maxY, width: 80, height: 40),
            shadowInsets: .zero, scale: 1)
        view.adoptSnappedWindow(SnappedWindowCompositor.window(from: capture, attached: [], in: .init(
            origin: .zero, primaryHeight: display.height, bounds: display, selection: view.pixelSnappedSelectionRect,
            frozenScreen: try XCTUnwrap(view.screenshotImage?.backingCGImage))))
        XCTAssertTrue(view.exportsSnappedWindow)
        return view
    }

    private func annotation(_ tool: AnnotationTool, _ rect: NSRect, color: NSColor = .blue) -> Annotation {
        Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                   color: color, strokeWidth: 0)
    }

    /// The share of neighbouring pixels that differ clearly: 1 on the bare window,
    /// and still 1 under a tint. A cover changes only where its tiles meet.
    private func detail(_ grid: PixelGrid, columns: Range<Int>, rows: Range<Int>) -> Double {
        var steps = 0
        for y in rows {
            for x in columns.dropLast() where abs(Int(grid.rgba(x, y)[0]) - Int(grid.rgba(x + 1, y)[0])) > 60 {
                steps += 1
            }
        }
        return Double(steps) / Double((columns.count - 1) * rows.count)
    }

    /// Until it has its cover, a censor is only a tint.
    func testACensorIsFinishedBeforeTheWindowGoesOut() throws {
        try withDefaults(settings) {
            for mode in CensorMode.allCases {
                let view = try overlay()
                let censor = annotation(.pixelate, NSRect(x: 90, y: 30, width: 60, height: 20))
                censor.censorMode = mode
                view.annotations = [censor]
                let grid = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
                XCTAssertEqual(grid.width, 80, "the whole window")
                XCTAssertLessThan(detail(grid, columns: 11..<39, rows: 11..<29), 0.3, "\(mode.label) on the display")
                XCTAssertLessThan(detail(grid, columns: 41..<69, rows: 11..<29), 0.3, "\(mode.label) past its edge")
                XCTAssertEqual(detail(grid, columns: 0..<80, rows: 0..<9), 1, "the rest is as it was")
            }
        }
    }

    func testTranslatedTextLiesUnderACensor() throws {
        try withDefaults(settings) {
            let view = try overlay()
            let place = NSRect(x: 84, y: 30, width: 30, height: 20)
            let censor = annotation(.pixelate, place, color: .black)
            censor.censorMode = .solid
            let translation = annotation(.translateOverlay, place, color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            translation.text = "translated secret"
            translation.fontSize = 14
            view.annotations = [censor, translation]
            let grid = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
            for (x, y) in [(5, 11), (18, 20), (33, 28)] {
                XCTAssertEqual(grid.rgba(x, y), [0, 0, 0, 255], "(\(x), \(y))")
                // The magnifier and the Color Sampler show what would be saved.
                let place = NSPoint(x: window.minX + CGFloat(x) + 0.5, y: window.maxY - CGFloat(y) - 0.5)
                XCTAssertEqual(view.sampleCanvasColor(at: place)?.hex, "#000000", "(\(x), \(y)) magnified")
            }
        }
    }

    /// The window's own pixels replace the frozen screen's when it is snapped, which
    /// is no change the user has to hear about, and leave with it.
    func testASearchEndsWithTheWindowItRead() throws {
        try withDefaults(settings) {
            let view = try overlay()
            XCTAssertNil(view.overlayErrorMessage)

            view.redactions.redactor = { _, _ in nil }
            view.performAutoRedact()
            var isShared = false
            XCTAssertTrue(view.holdForRedactions { isShared = true })
            view.selectionIsWindowSnap = false
            XCTAssertFalse(view.redactions.isBusy, "what it finds would be about other pixels")
            XCTAssertFalse(isShared)
            XCTAssertTrue(view.overlayErrorMessage?.contains("The image changed") == true)
        }
    }

    /// The window's own capture can show what another window covers on the screen.
    /// A cover made from it must go when the frozen screen comes back.
    func testACoverGoesWithThePictureItWasMadeFrom() throws {
        try withDefaults(settings) {
            for mode in CensorMode.allCases {
                let pictures = try [true, false].map { try afterLettingGo(mode, coveredTheWindow: $0) }
                XCTAssertEqual(pictures[0].width, 40, "the selection on the white screen")
                XCTAssertEqual(pictures[0].differences(from: pictures[1]), 0, "\(mode.label) still shows the window")
            }
        }
    }

    /// The output with a censor from before the selection let go of the window, or from after it.
    private func afterLettingGo(_ mode: CensorMode, coveredTheWindow: Bool) throws -> PixelGrid {
        let view = try overlay()
        if !coveredTheWindow { view.selectionIsWindowSnap = false }
        let censor = annotation(.pixelate, NSRect(x: 90, y: 30, width: 20, height: 20))
        censor.censorMode = mode
        censor.randomSeed = 7
        view.annotations = [censor]
        view.sealCensors()
        // As resizing the selection does.
        view.selectionIsWindowSnap = false
        return try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }
}
