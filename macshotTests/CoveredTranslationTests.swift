import Cocoa
import XCTest

/// Translate reads the text of the capture and sends it to a translation
/// service. It used to read the bare screenshot: what a censor covered was
/// sent all the same, and its translation was drawn on top of the censor.
@MainActor
final class CoveredTranslationTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue, "beautifyEnabled": false, "beautifyMode": nil,
        "beautifyStyleIndex": 0, "effectsPreset": nil, "effectsBrightness": nil, "effectsContrast": nil,
        "effectsSaturation": nil, "effectsSharpness": nil, "censorMode": nil,
    ]
    private let size = NSSize(width: 240, height: 160)
    private let secret = NSRect(x: 60, y: 60, width: 80, height: 24)

    private func canvas(_ view: OverlayView = OverlayView()) -> OverlayView {
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = ImageProbe.solidImage(width: Int(size.width), height: Int(size.height), color: .white)
        view.applySelection(NSRect(origin: .zero, size: size))
        return view
    }

    private func cover(_ tool: AnnotationTool, _ rect: NSRect, in view: OverlayView) -> Annotation {
        let cover = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                               color: .blue, strokeWidth: 0)
        cover.censorMode = .solid
        if cover.isCensor { view.rebakeEffect(of: cover) }
        return cover
    }

    /// Its background is green, a color nothing else in these tests has.
    private func translation(_ rect: NSRect) -> Annotation {
        let translation = Annotation(tool: .translateOverlay, startPoint: rect.origin,
                                     endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                     color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), strokeWidth: 0)
        translation.text = "translated secret"
        translation.fontSize = 14
        return translation
    }

    private func greenPixels(_ grid: PixelGrid) -> Int {
        var count = 0
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let pixel = grid.rgba(x, y)
                if pixel[1] > 150, pixel[0] < 100, pixel[2] < 100 { count += 1 }
            }
        }
        return count
    }

    // MARK: - What is sent

    func testCoveredTextIsNotSentForTranslation() throws {
        try withDefaults(settings) {
            for view in [canvas(), canvas(EditorView())] {
                for tool in [AnnotationTool.pixelate, .filledRectangle] {
                    view.annotations = [cover(tool, secret, in: view)]
                    var sent: NSImage?
                    view.translator = { image, _, _, _, _, _ in sent = image }
                    view.translateEnabled = true
                    view.performTranslate(targetLang: "de")

                    let grid = try PixelGrid(try XCTUnwrap(sent))
                    XCTAssertEqual(grid.width, Int(size.width))
                    for (x, y) in [(61, 77), (100, 88), (138, 98)] {
                        let pixel = grid.rgba(x, y)
                        XCTAssertLessThan(pixel[0], 100, "\(tool) must cover (\(x), \(y)) in what is read")
                    }
                    XCTAssertEqual(grid.rgba(20, 20), [255, 255, 255, 255], "the rest is read as before")
                }
            }
        }
    }

    func testATranslationWaitsForARunningRedaction() throws {
        try withDefaults(settings) {
            let view = canvas()
            var sent: [NSImage] = []
            view.translator = { image, _, _, _, _, _ in sent.append(image) }
            var answer: ((AutoRedactor.Outcome) -> Void)?
            view.redactions.redactor = { _, completion in
                answer = completion
                return nil
            }

            view.performAutoRedact()
            view.handleToolbarAction(.translate)
            XCTAssertTrue(sent.isEmpty)
            XCTAssertFalse(view.translateEnabled, "nothing is translated yet")
            view.cancelRedactions()
            XCTAssertTrue(sent.isEmpty)
            XCTAssertFalse(view.translateEnabled, "and now it won't be")

            view.performAutoRedact()
            view.handleToolbarAction(.translate)
            answer?(.found([cover(.pixelate, secret, in: view)]))
            XCTAssertTrue(view.translateEnabled)
            let pixel = try PixelGrid(try XCTUnwrap(sent.first)).rgba(100, 88)
            XCTAssertLessThan(pixel[0], 100, "with what was found covered")
        }
    }

    // MARK: - What is drawn

    /// The order in the list is the order they were made in: the translation last.
    func testNoOutputShowsATranslationThroughACensor() throws {
        try withDefaults(settings) {
            let view = canvas()
            let translated = translation(secret)
            view.annotations = [cover(.pixelate, secret.insetBy(dx: -4, dy: -4), in: view), translated]
            let outputs: [(String, NSImage?)] = [
                ("capture", view.captureSelectedRegion()), ("composite", view.compositedImage()),
                ("over two displays", OverlayWindowController.annotated(try XCTUnwrap(view.screenshotImage), from: view)),
            ]
            for (name, image) in outputs {
                XCTAssertEqual(greenPixels(try PixelGrid(try XCTUnwrap(image, name))), 0, name)
            }
            view.annotations = [translated]
            XCTAssertGreaterThan(greenPixels(try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))), 100,
                                 "a translation that nothing covers is there")
        }
    }

    func testTheCanvasNeverShowsATranslationThroughACensor() throws {
        let looks: [(String, [String: Any?])] = [
            ("plain", [:]), ("effects", ["effectsBrightness": 0.1]),
            ("beautify window", ["beautifyEnabled": true, "beautifyMode": BeautifyMode.window.rawValue]),
            ("beautify rounded", ["beautifyEnabled": true, "beautifyMode": BeautifyMode.rounded.rawValue]),
        ]
        for (name, changes) in looks {
            try withDefaults(settings.merging(changes) { $1 }) {
                for view in [canvas(), canvas(EditorView())] {
                    let kind = "\(name), \(view.isEditorMode ? "editor" : "overlay")"
                    // They would cover most of a canvas this small.
                    view.showToolbars = false
                    view.annotations = [translation(secret)]
                    XCTAssertGreaterThan(greenPixels(try displayed(view)), 100, "\(kind): it is there when nothing covers it")
                    view.annotations = [cover(.pixelate, secret.insetBy(dx: -4, dy: -4), in: view), translation(secret)]
                    XCTAssertEqual(greenPixels(try displayed(view)), 0, kind)
                    // While a highlight is being drawn the canvas takes another path.
                    let highlight = Annotation(tool: .highlight, startPoint: NSPoint(x: 10, y: 10),
                                               endPoint: NSPoint(x: 40, y: 30), color: .yellow, strokeWidth: 2)
                    view.activeAnnotation = highlight
                    XCTAssertEqual(greenPixels(try displayed(view)), 0, "\(kind), drawing a highlight")
                }
            }
        }
    }

    private func displayed(_ view: OverlayView) throws -> PixelGrid {
        view.cachedCompositedImage = nil
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return try PixelGrid(image)
    }
}
