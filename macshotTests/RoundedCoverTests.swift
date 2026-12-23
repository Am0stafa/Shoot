import Cocoa
import XCTest

/// Censors and spotlights with round corners. What the rounded shape touches is hidden like
/// under a square one, and only what is past it stays visible.
@MainActor
final class RoundedCoverTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests

    private let settings: [String: Any?] = Secrecy.settings.merging([
        "censorMode": CensorMode.solid.rawValue, "censorTextOnly": false, "censorCornerRadius": nil,
        "highlightCornerRadius": nil, "highlightDimOpacity": 0.5, "highlightBorderDashed": nil, "snapGuidesEnabled": false,
    ]) { $1 }

    /// The part of every row of pixels that the rounded rectangle touches.
    private func rows(of rect: NSRect, radius: CGFloat, scale: Int) -> [NSRect] {
        let radius = min(radius, rect.width / 2, rect.height / 2), scale = CGFloat(scale)
        return (Int((rect.minY * scale).rounded(.down))..<Int((rect.maxY * scale).rounded(.up))).map { row in
            let bottom = max(rect.minY, CGFloat(row) / scale), top = min(rect.maxY, CGFloat(row + 1) / scale)
            // It is widest where the row is closest to the middle.
            let y = min(max(rect.midY, bottom), top)
            let past = max(rect.minY + radius - y, y - (rect.maxY - radius), 0)
            let inset = radius - (radius * radius - past * past).squareRoot()
            return NSRect(x: rect.minX + inset, y: (CGFloat(row) + 0.25) / scale, width: rect.width - 2 * inset, height: 0.5 / scale)
        }
    }

    private func censor(_ mode: CensorMode, _ rect: NSRect, radius: CGFloat) -> Annotation {
        let censor = Secrecy.censor(mode, rect)
        censor.rectCornerRadius = radius
        return censor
    }

    private func output(_ annotations: [Annotation], on image: NSImage, _ view: OverlayView = EditorView()) throws -> PixelGrid {
        let view = Secrecy.canvas(view, image)
        view.setAnnotations(annotations)
        return try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    // MARK: - Censors

    /// Whatever the radius and wherever the pixels are: none that the shape touches is covered only in part.
    func testEveryPixelTheRoundedShapeTouchesIsCovered() throws {
        for (name, rect) in Secrecy.places {
            for scale in [1, 2, 3] {
                for radius: CGFloat in [0.4, 2, 7.3, 13.75, 30] {
                    let width = Int(Secrecy.size.width) * scale, height = Int(Secrecy.size.height) * scale
                    let context = try XCTUnwrap(CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                    let cover = context.wholePixels(touchedBy: rect)
                    context.clip(to: cover, roundingCornersOf: rect, by: radius)
                    context.setShouldAntialias(false)
                    context.fill(cover)
                    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                    var missing = 0
                    for row in rows(of: rect, radius: radius, scale: scale) {
                        let y = height - 1 - Int((row.midY * CGFloat(scale)).rounded(.down))
                        let first = max(0, Int((row.minX * CGFloat(scale) + 1e-6).rounded(.down)))
                        let last = min(width, Int((row.maxX * CGFloat(scale) - 1e-6).rounded(.up)))
                        guard (0..<height).contains(y), first < last else { continue }
                        missing += (first..<last).filter { pixels[(y * width + $0) * 4 + 3] < 255 }.count
                    }
                    XCTAssertEqual(missing, 0, "\(name) at \(scale)x, radius \(radius)")
                }
            }
        }
    }

    func testOutputsCannotTellWhatTheRoundedShapeTouches() throws {
        try withDefaults(settings) {
            for (index, (name, rect)) in Secrecy.places.enumerated() {
                for scale in [1, 2] {
                    let radius = [2, 7.3, 30][(index + scale) % 3] as CGFloat, isEditor = index % 2 == 0
                    let captures = [7, 8].map {
                        Secrecy.capture(scale: scale, seed: $0, underAnyOf: rows(of: rect, radius: radius, scale: scale))
                    }
                    XCTAssertGreaterThan(try PixelGrid(captures[0]).differences(from: PixelGrid(captures[1])), 0)
                    for mode in Secrecy.secretive {
                        let outputs = try captures.map {
                            try output([censor(mode, rect, radius: radius)], on: $0, isEditor ? EditorView() : OverlayView())
                        }
                        XCTAssertEqual(outputs[0].differences(from: outputs[1]), 0,
                                       "\(mode.label) \(name) at \(scale)x, radius \(radius), \(isEditor ? "editor" : "overlay")")
                    }
                }
            }
        }
    }

    func testOnlyTheCornersShowTheOriginal() throws {
        let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
        let image = Secrecy.capture(scale: 2, seed: 7, under: rect), original = try PixelGrid(image)
        // At 2x, from the top left.
        let corners = [(40, 40), (119, 40), (40, 99), (119, 99)], sides = [(80, 40), (80, 99), (40, 70), (119, 70)]
        try withDefaults(settings) {
            for mode in CensorMode.allCases {
                let square = try output([censor(mode, rect, radius: 0)], on: image)
                let round = try output([censor(mode, rect, radius: 12)], on: image)
                let roundest = try output([censor(mode, rect, radius: 400)], on: image)
                for (x, y) in corners {
                    XCTAssertNotEqual(square.rgba(x, y), original.rgba(x, y), "\(mode.label) \(x), \(y)")
                    XCTAssertEqual(round.rgba(x, y), original.rgba(x, y), "\(mode.label) \(x), \(y)")
                    XCTAssertEqual(roundest.rgba(x, y), original.rgba(x, y), "\(mode.label) \(x), \(y)")
                }
                for (x, y) in sides + [(80, 70)] {
                    XCTAssertEqual(round.rgba(x, y), square.rgba(x, y), "\(mode.label) \(x), \(y)")
                }
                // No more than half of the shorter side: the longer ones keep a straight part.
                for (x, y) in [(72, 40), (88, 99), (40, 70)] {
                    XCTAssertEqual(roundest.rgba(x, y), square.rgba(x, y), "\(mode.label) \(x), \(y)")
                }
            }
        }
    }

    /// What is saved and opened again is what was seen.
    func testRoundCornersAreStoredAndScaled() throws {
        let rect = NSRect(x: 20, y: 20, width: 40, height: 30), image = Secrecy.capture(scale: 2, seed: 7, under: rect)
        try withDefaults(settings) {
            for mode in Secrecy.secretive {
                let first = try output([censor(mode, rect, radius: 12)], on: image)
                let data = try XCTUnwrap(AnnotationSerializer.encode([censor(mode, rect, radius: 12)]))
                let second = try output(try XCTUnwrap(AnnotationSerializer.decode(data)), on: image)
                XCTAssertEqual(first.differences(from: second), 0, mode.label)
            }
            let view = Secrecy.canvas(EditorView(), image)
            view.setAnnotations([censor(.solid, rect, radius: 12)])
            XCTAssertTrue(view.resizePicture(to: PictureSize(width: 100, height: 70)))
            XCTAssertEqual(view.annotations.first?.rectCornerRadius ?? 0, 6, accuracy: 0.01)
        }
    }

    // MARK: - Spotlight

    func testTheDimFollowsTheRoundedSpotlight() throws {
        let white = ImageProbe.solidImage(width: 200, height: 140, color: .white)
        white.size = Secrecy.size
        func spotlight(_ rect: NSRect, radius: CGFloat) -> Annotation {
            let spotlight = Annotation(tool: .highlight, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                       color: .black, strokeWidth: 2)
            spotlight.dimOpacity = 0.5
            spotlight.rectCornerRadius = radius
            return spotlight
        }
        try withDefaults(settings) {
            let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
            // Three pixels in from the corner of the square, clear of the border.
            for (radius, corner) in [(CGFloat(0), UInt8(255)), (16, 128)] {
                let grid = try output([spotlight(rect, radius: radius)], on: white)
                XCTAssertEqual(grid.rgba(5, 5)[0], 128, accuracy: 1)
                XCTAssertEqual(grid.rgba(80, 70)[0], 255)
                XCTAssertEqual(grid.rgba(80, 43)[0], 255, "bright up to its side")
                XCTAssertEqual(grid.rgba(43, 43)[0], corner, accuracy: 1, "radius \(radius)")
            }
            // One over the corner of another keeps that corner bright.
            let both = try output([spotlight(rect, radius: 16), spotlight(NSRect(x: 10, y: 40, width: 20, height: 20), radius: 0)], on: white)
            XCTAssertEqual(both.rgba(43, 43)[0], 255)
        }
    }

    // MARK: - Options

    private func radiusSlider(of view: OverlayView) throws -> NSSlider {
        let row = try XCTUnwrap(view.subviews.compactMap { $0 as? ToolOptionsRowView }.first)
        return try XCTUnwrap(row.subviews.compactMap { $0 as? NSSlider }
            .first { $0.action == NSSelectorFromString("cornerRadiusChanged:") })
    }

    private func setRadius(_ radius: Double, in view: OverlayView) throws {
        let slider = try radiusSlider(of: view)
        slider.doubleValue = radius
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
    }

    /// Drags out a new annotation with the current tool.
    private func draw(_ tool: AnnotationTool, in view: OverlayView) throws -> Annotation {
        view.currentTool = tool
        let handler: AnnotationToolHandler = tool == .highlight ? HighlightToolHandler() : PixelateToolHandler()
        let annotation = try XCTUnwrap(handler.start(at: NSPoint(x: 20, y: 20), canvas: view))
        annotation.endPoint = NSPoint(x: 60, y: 50)
        return annotation
    }

    func testTheSliderRoundsTheSelectedCensorAndTheNextOnes() throws {
        try withDefaults(settings) {
            for tool in [AnnotationTool.pixelate, .highlight] {
                let view = EditorRotationTests.makeEditor(width: 300, height: 200)
                let first = try draw(tool, in: view)
                XCTAssertEqual(first.rectCornerRadius, 0, "square unless asked for")
                view.annotations = [first]
                view.undoStack = [.added(first)]
                view.selectAnnotations([first])
                try setRadius(12, in: view)
                XCTAssertEqual(first.rectCornerRadius, 12)
                XCTAssertEqual(view.overlayErrorMessage, tool == .highlight ? nil : L("Outside the rounded corners, the original stays visible."))
                XCTAssertEqual(try draw(tool, in: view).rectCornerRadius, 12)
                view.undo()
                XCTAssertEqual(first.rectCornerRadius, 0)
                XCTAssertEqual(view.annotations.count, 1)
                XCTAssertEqual(try radiusSlider(of: view).doubleValue, 0)
            }
        }
    }

    /// Text that is searched for in a new censor is covered to its ends, whatever the slider said last.
    func testFoundTextHasSquareCorners() throws {
        try withDefaults(settings.merging(["censorCornerRadius": 20.0, "censorTextOnly": true]) { $1 }) {
            let view = EditorRotationTests.makeEditor(width: 300, height: 200)
            let censor = try draw(.pixelate, in: view)
            XCTAssertEqual(censor.rectCornerRadius, 0)
            view.rebuildToolbarLayout()
            XCTAssertFalse(try radiusSlider(of: view).isEnabled)
            view.annotations = [censor]
            view.selectAnnotations([censor])
            XCTAssertTrue(try radiusSlider(of: view).isEnabled, "a censor that is there already can be rounded")
        }
    }

    /// With none selected the options change every spotlight, which is one step to undo.
    func testChangingAllSpotlightsIsOneUndoStep() throws {
        try withDefaults(settings) {
            let view = EditorRotationTests.makeEditor(width: 300, height: 200)
            let spotlights = try [draw(.highlight, in: view), draw(.highlight, in: view)]
            view.annotations = spotlights
            view.undoStack = spotlights.map { .added($0) }
            view.rebuildToolbarLayout()
            try setRadius(5, in: view)
            try setRadius(9, in: view)
            XCTAssertEqual(spotlights.map(\.rectCornerRadius), [9, 9])
            view.undo()
            XCTAssertEqual(spotlights.map(\.rectCornerRadius), [0, 0])
            XCTAssertEqual(view.annotations.count, 2)
            view.redo()
            XCTAssertEqual(spotlights.map(\.rectCornerRadius), [9, 9])
        }
    }

    func testAnUnusableStoredRadiusIsNone() {
        for (stored, radius) in [(-4.0, CGFloat(0)), (.nan, 0), (900, 30), (12.5, 12.5)] {
            withDefaults(["censorCornerRadius": stored]) {
                XCTAssertEqual(Annotation.savedCornerRadius("censorCornerRadius"), radius)
            }
        }
    }
}
