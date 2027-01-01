import Cocoa
import XCTest

/// A loupe magnifies the original image, so a redaction on its spot used to
/// come undone in its lens: twice the size, and in the output as well.
@MainActor
final class RedactedLoupeTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests
    private let secret = NSRect(x: 34, y: 28, width: 20, height: 14)

    // MARK: - Fixtures

    private var redactions: [(String, Annotation)] {
        // Large enough for its smooth edge to stay clear of the secret.
        let ellipse = shape(.ellipse, secret.insetBy(dx: -10, dy: -8))
        return Secrecy.secretive.map { ($0.label, Secrecy.censor($0, secret)) }
            + [("filled rectangle", shape(.filledRectangle, secret)), ("rectangle", shape(.rectangle, secret)),
               ("ellipse", ellipse)]
    }

    private func shape(_ tool: AnnotationTool, _ rect: NSRect) -> Annotation {
        let shape = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                               color: .black, strokeWidth: 0)
        shape.rectFillStyle = .fill
        return shape
    }

    /// A lens of 48 points that magnifies 24 around `spot`.
    private func loupe(on spot: NSPoint, lens center: NSPoint? = nil) -> Annotation {
        let lens = NSRect(origin: center ?? spot, size: .zero).insetBy(dx: -24, dy: -24)
        let loupe = Annotation(tool: .loupe, startPoint: lens.origin, endPoint: NSPoint(x: lens.maxX, y: lens.maxY),
                               color: .white, strokeWidth: 48)
        if center != nil { loupe.loupeSourceRect = NSRect(origin: spot, size: .zero).insetBy(dx: -12, dy: -12) }
        return loupe
    }

    /// A corner of the secret is in the middle of each lens.
    private var loupes: [(String, () -> Annotation)] {
        [("on it", { self.loupe(on: NSPoint(x: 54, y: 42)) }),
         ("pointing at it", { self.loupe(on: NSPoint(x: 54, y: 42), lens: NSPoint(x: 74, y: 30)) })]
    }

    private func place(_ loupe: Annotation, in view: OverlayView) -> Annotation {
        loupe.sourceImage = view.screenshotImage
        loupe.sourceImageBounds = view.captureDrawRect
        loupe.bakeLoupe()
        return loupe
    }

    private let kinds: [(String, () -> OverlayView)] = [("overlay", { OverlayView() }), ("editor", { EditorView() })]

    /// The canvas for each of two captures that differ only in the secret.
    private func canvases(_ make: () -> OverlayView, scale: Int = 2) -> [OverlayView] {
        [UInt64(7), 8].map { seed in
            let view = Secrecy.canvas(make(), Secrecy.capture(scale: scale, seed: seed, under: secret))
            // They would cover most of a canvas this small.
            view.showToolbars = false
            return view
        }
    }

    private func output(_ view: OverlayView) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    private func displayed(_ view: OverlayView) throws -> PixelGrid { try displayed(view, view.bounds) }

    private func displayed(_ view: OverlayView, _ rect: NSRect) throws -> PixelGrid {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return try PixelGrid(try XCTUnwrap(rep.cgImage))
    }

    /// How many pixels tell the two captures apart.
    private func differences(_ views: [OverlayView], _ picture: (OverlayView) throws -> PixelGrid) throws -> Int {
        try picture(views[0]).differences(from: try picture(views[1]))
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    // MARK: - Outputs

    func testAnOutputCannotTellWhatWasCovered() throws {
        try withDefaults(Secrecy.settings) {
            for (place, loupe) in loupes {
                for (kind, make) in kinds {
                    for scale in [1, 2] {
                        for (index, redaction) in redactions.enumerated() {
                            let views = canvases(make, scale: scale)
                            for view in views { view.annotations = [self.place(loupe(), in: view), redactions[index].1] }
                            XCTAssertEqual(try differences(views, output), 0,
                                           "\(redaction.0), a loupe \(place), \(kind) at \(scale)x")

                            for view in views { view.annotations.removeLast() }
                            XCTAssertGreaterThan(try differences(views, output), 100, "without it the original is back")
                        }
                    }
                }
            }
        }
    }

    /// A selection over two displays is drawn elsewhere, and so is a project
    /// that is saved flattened.
    func testAStitchedCaptureCannotTellEither() throws {
        for (place, loupe) in loupes {
            for (index, redaction) in redactions.enumerated() {
                let outputs = try [UInt64(7), 8].map { seed -> PixelGrid in
                    let image = Secrecy.capture(scale: 2, seed: seed, under: secret)
                    let remade = AnnotationCompositor.remade([loupe(), redactions[index].1], from: image)
                    return try PixelGrid(try XCTUnwrap(AnnotationCompositor.render(remade, over: image)))
                }
                XCTAssertEqual(outputs[0].differences(from: outputs[1]), 0, "\(redaction.0), a loupe \(place)")
            }
        }
    }

    /// The lens shows the redacted capture, at the right place and size. So it
    /// looks like a loupe that was put on a capture with the redactions in it.
    func testTheLensShowsTheRedactedCapture() throws {
        try withDefaults(Secrecy.settings) {
            let spots = loupes + [("past the image's corner", { self.loupe(on: NSPoint(x: 95, y: 66)) }),
                                  ("beside it", { self.loupe(on: NSPoint(x: 66, y: 44)) })]
            for scale in [1, 2] {
                for (spot, loupe) in spots {
                    for mode in CensorMode.allCases {
                        let covers = [Secrecy.censor(mode, secret),
                                      Secrecy.censor(mode, NSRect(x: 88, y: 60, width: 5, height: 4))]
                        let view = Secrecy.canvas(OverlayView(), Secrecy.capture(scale: scale, seed: 7, under: secret))
                        view.annotations = covers + [place(loupe(), in: view)]
                        let output = try output(view)

                        view.annotations = covers
                        let flat = Secrecy.canvas(OverlayView(), try XCTUnwrap(view.captureSelectedRegion()))
                        flat.annotations = [place(loupe(), in: flat)]
                        let expected = try self.output(flat)
                        let name = "a loupe \(spot), \(mode.label) at \(scale)x"
                        // Only the outermost pixels of the lens, where the scaled part ends, may
                        // be rounded a little differently. The slightest shift would change them all.
                        XCTAssertLessThan(output.differences(from: expected), 100, name)
                        XCTAssertEqual(output.differences(from: expected, by: 8), 0, name)
                    }
                }
            }
        }
    }

    // MARK: - On the canvas

    func testTheCanvasShowsWhatTheOutputWill() throws {
        let looks: [(String, [String: Any?])] = [
            ("plain", [:]), ("effects", ["effectsBrightness": 0.1]),
            // Not a mesh gradient: SwiftUI renders those anew for every draw, and their pixels
            // aren't always the same.
            ("beautify", ["beautifyEnabled": true, "beautifyStyleIndex": BeautifyRenderer.styles.count - 1]),
        ]
        for (look, changes) in looks {
            try withDefaults(Secrecy.settings.merging(changes) { $1 }) {
                for (place, loupe) in loupes {
                    for (kind, make) in kinds {
                        let name = "a loupe \(place), \(look) \(kind)"
                        let views = canvases(make)
                        for view in views { view.annotations = [self.place(loupe(), in: view)] }
                        XCTAssertGreaterThan(try differences(views, displayed), 0, name)

                        // Drawn onto what is on the canvas already.
                        for view in views { PixelateToolHandler().commitAnnotation(Secrecy.censor(.solid, secret), canvas: view) }
                        XCTAssertEqual(try differences(views, displayed), 0, name)

                        for view in views {
                            let loupe = view.annotations.removeFirst()
                            _ = try displayed(view)
                            view.activeAnnotation = loupe
                        }
                        XCTAssertEqual(try differences(views, displayed), 0, "\(name), being placed")

                        for view in views { LoupeToolHandler().commitAnnotation(view.activeAnnotation!, canvas: view) }
                        XCTAssertEqual(try differences(views, displayed), 0, "\(name), placed after it")
                    }
                }
            }
        }
    }

    func testALoupeDraggedOverARedactionStaysCovered() throws {
        try withDefaults(Secrecy.settings) {
            for (kind, make) in kinds {
                let views = canvases(make)
                for view in views {
                    let loupe = place(loupe(on: NSPoint(x: 80, y: 60), lens: NSPoint(x: 26, y: 26)), in: view)
                    loupe.loupeSourceRect = nil  // the lens is its own spot, and the secret is at its edge
                    view.annotations = [Secrecy.censor(.solid, secret), loupe]
                    view.currentTool = .select
                    view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 10, y: 26)))
                    view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 22, y: 32)))
                    XCTAssertNotEqual(loupe.boundingRect.midX, 26, "it is being dragged")
                }
                XCTAssertEqual(try differences(views, displayed), 0, kind)
            }
        }
    }

    /// While a censor is dragged, the overlay draws the rest from a picture
    /// that was made without it.
    func testALoupeStaysCoveredWhileItsRedactionIsDraggedAway() throws {
        try withDefaults(Secrecy.settings) {
            let views = canvases { OverlayView() }
            let inLens = { (view: OverlayView) in try self.displayed(view, NSRect(x: 62, y: 30, width: 28, height: 28)) }
            for view in views {
                view.annotations = [
                    Secrecy.censor(.solid, secret),
                    place(loupe(on: NSPoint(x: 54, y: 42), lens: NSPoint(x: 76, y: 44)), in: view),
                ]
                view.currentTool = .select
                view.mouseDown(with: mouse(.leftMouseDown, at: NSPoint(x: 36, y: 30)))
                view.mouseDragged(with: mouse(.leftMouseDragged, at: NSPoint(x: 18, y: 16)))
                XCTAssertNotEqual(view.annotations[0].boundingRect, secret, "it is being dragged")
            }
            XCTAssertEqual(try differences(views, inLens), 0)
            for view in views { view.mouseUp(with: mouse(.leftMouseUp, at: NSPoint(x: 18, y: 16))) }
            XCTAssertGreaterThan(try differences(views, inLens), 100, "nothing covers it any more")
        }
    }

    /// The preview under the pointer, before the click.
    func testThePreviewOfALoupeIsCovered() throws {
        try withDefaults(Secrecy.settings) {
            for (kind, make) in kinds {
                let views = canvases(make)
                for view in views {
                    view.annotations = [Secrecy.censor(.solid, secret)]
                    view.currentTool = .loupe
                    let before = try displayed(view)
                    view.mouseMoved(with: mouse(.mouseMoved, at: NSPoint(x: 54, y: 42)))
                    XCTAssertGreaterThan(before.differences(from: try displayed(view)), 100, "\(kind): the preview is there")
                }
                XCTAssertEqual(try differences(views, displayed), 0, kind)
            }
        }
    }

    // MARK: - Failing closed

    func testWithoutTheOriginalTheLensStaysEmpty() throws {
        let loupe = loupe(on: NSPoint(x: 54, y: 42))
        loupe.bakedBlurNSImage = Secrecy.capture(scale: 1, seed: 7, under: secret)  // but no image to redact
        let drawn = [Secrecy.censor(.solid, secret), loupe].asDrawn(loupe)
        XCTAssertNil(drawn.bakedBlurNSImage)
        XCTAssertNil(drawn.sourceImage)
        XCTAssertNotNil(loupe.bakedBlurNSImage, "the loupe itself isn't changed")
    }
}
