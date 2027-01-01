import Cocoa
import XCTest

/// What the magnifier and the Color Sampler read off a capture has to be the
/// pixel under the pointer, as every output writes it.
@MainActor
final class MagnifierPixelsTests: XCTestCase {

    /// A capture whose colors say where each pixel is: red is its column,
    /// green its row from the top.
    private func makeOverlay(size: NSSize, scale: Int) throws -> OverlayView {
        let width = Int(size.width) * scale, height = Int(size.height) * scale
        let picture = ImageProbe.makeImage(width: width, height: height) { context in
            for y in 0..<height {
                for x in 0..<width {
                    context.setFillColor(CGColor(srgbRed: CGFloat(x) / 255, green: CGFloat(y) / 255, blue: 0, alpha: 1))
                    context.fill(CGRect(x: x, y: height - 1 - y, width: 1, height: 1))
                }
            }
        }
        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = NSImage(cgImage: try XCTUnwrap(picture.backingCGImage), size: size)
        return view
    }

    private func bytes(_ image: CGImage?) throws -> [UInt8] {
        let image = try XCTUnwrap(image)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    // MARK: - Color Sampler

    /// It used to read the row above the pointer, and nothing at all along the
    /// top of the display.
    func testTheColorSamplerReadsThePixelUnderThePointer() throws {
        for scale in [1, 2] {
            let view = try makeOverlay(size: NSSize(width: 100, height: 60), scale: scale)
            for (point, x, y) in [
                (NSPoint(x: 0, y: 60), 0, 0), (NSPoint(x: 30, y: 20), 30, 40), (NSPoint(x: 99, y: 1), 99, 59),
            ] {
                XCTAssertEqual(view.sampleCanvasColor(at: point)?.hex,
                               String(format: "#%02X%02X00", x * scale, y * scale), "\(point) at \(scale)x")
            }
            XCTAssertNil(view.sampleCanvasColor(at: NSPoint(x: 100, y: 30)))
            XCTAssertNil(view.sampleCanvasColor(at: NSPoint(x: 30, y: 0)), "the row below the last")
        }
    }

    // MARK: - Annotations

    /// Annotations are drawn into the crop itself, at the capture's own scale:
    /// the same pixels a copy has, on a 1x display next to a Retina one too.
    func testTheCropHasTheSamePixelsAsTheOutput() throws {
        for scale in [1, 2] {
            let size = NSSize(width: 100, height: 60)
            let view = try makeOverlay(size: size, scale: scale)
            view.applySelection(NSRect(origin: .zero, size: size))
            view.setAnnotations([
                Annotation(tool: .highlight, startPoint: NSPoint(x: 20, y: 10), endPoint: NSPoint(x: 70, y: 45),
                           color: .yellow, strokeWidth: 2),
                Annotation(tool: .line, startPoint: NSPoint(x: 5, y: 5), endPoint: NSPoint(x: 80, y: 50),
                           color: .red, strokeWidth: 3),
                Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 40, y: 20), endPoint: NSPoint(x: 55, y: 32),
                           color: .blue, strokeWidth: 1),
            ])
            let whole = CGRect(x: 0, y: 0, width: 100 * scale, height: 60 * scale)
            let output = try XCTUnwrap(view.captureSelectedRegion()?.backingCGImage)
            XCTAssertEqual(try bytes(view.capturedPixels(in: whole)), try bytes(output), "\(scale)x")

            let crop = CGRect(x: 41, y: 33, width: 15, height: 11)
            let expected = try bytes(output.cropping(to: crop)), pixels = try bytes(view.capturedPixels(in: crop))
            XCTAssertEqual(pixels.count, expected.count)
            // Antialiased edges may round differently from another origin.
            XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2, "\(scale)x")
        }
    }

    func testTheCropIsClearOutsideThePicture() throws {
        let view = try makeOverlay(size: NSSize(width: 100, height: 60), scale: 1)
        let corner = try XCTUnwrap(view.capturedPixels(in: CGRect(x: -7, y: -5, width: 15, height: 11)))
        XCTAssertEqual([corner.width, corner.height], [15, 11])
        XCTAssertNil(PixelColor(corner, x: 6, y: 5))
        XCTAssertNil(PixelColor(corner, x: 7, y: 4))
        XCTAssertEqual(PixelColor(corner, x: 7, y: 5).map { [$0.red, $0.green] }, [0, 0])
        XCTAssertEqual(PixelColor(corner, x: 14, y: 10).map { [$0.red, $0.green] }, [7, 5])
    }

    // MARK: - Panel

    private func render(_ content: MagnifierPanelView.Content) throws -> NSImage {
        let size = MagnifierRenderer.panelSize
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        MagnifierRenderer.draw(content, in: NSRect(origin: .zero, size: size), context: graphics)
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: size)
    }

    private func content(pixels: CGImage, selection: CGRect? = nil) -> MagnifierPanelView.Content {
        MagnifierPanelView.Content(pixels: pixels, selection: selection, colorText: "#000000", coordinates: "0, 0",
                                   hints: ["C"])
    }

    func testTheGridShowsEveryPixelWhereItIs() throws {
        let view = try makeOverlay(size: NSSize(width: 100, height: 60), scale: 1)
        let crop = MagnifierRenderer.cropRect(centerPixelX: 50, y: 30)
        let image = try render(content(pixels: try XCTUnwrap(view.capturedPixels(in: crop))))
        for column in 0..<MagnifierRenderer.cellsWide {
            for row in 0..<MagnifierRenderer.cellsHigh {
                let cell = Int(MagnifierRenderer.cellSize)
                let color = try XCTUnwrap(ImageProbe.pixelColor(
                    image, x: column * cell + cell / 2, y: row * cell + cell / 2))
                XCTAssertEqual(color.redComponent * 255, 43 + CGFloat(column), accuracy: 0.6)
                XCTAssertEqual(color.greenComponent * 255, 25 + CGFloat(row), accuracy: 0.6)
            }
        }
    }

    /// Boundary snapping can end a selection a few pixels from the pointer.
    func testTheSelectionsEdgeRunsAlongItsPixels() throws {
        try withDefaults(["toolbarAccentColor": nil, "hudAppearance": nil]) {
            let white = try XCTUnwrap(ImageProbe.solidImage(
                width: 15, height: 11, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)).backingCGImage)
            let image = try render(content(pixels: white, selection: CGRect(x: 3, y: 2, width: 40, height: 40)))
            let accent = try XCTUnwrap(ToolbarLayout.defaultAccentColor.usingColorSpace(.sRGB))
            func isEdge(_ x: Int, _ y: Int) throws -> Bool {
                let color = try XCTUnwrap(ImageProbe.pixelColor(image, x: x, y: y))
                return abs(color.redComponent - accent.redComponent) < 0.05
                    && abs(color.greenComponent - accent.greenComponent) < 0.05
            }
            let cell = Int(MagnifierRenderer.cellSize)
            XCTAssertTrue(try isEdge(3 * cell, 3 * cell + 7), "left of the fourth column")
            XCTAssertTrue(try isEdge(5 * cell + 7, 2 * cell), "above the third row")
            XCTAssertFalse(try isEdge(2 * cell + 7, 3 * cell + 7), "outside")
            XCTAssertFalse(try isEdge(5 * cell + 7, 4 * cell + 7), "inside")
        }
    }

    /// One line of small print under the grid, in 40 languages.
    func testTheHintsFitInEveryLanguage() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("macshot")
        let locales = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        var checked = 0
        for locale in locales {
            guard let strings = NSDictionary(
                contentsOf: locale.appendingPathComponent("Localizable.strings")) as? [String: String] else { continue }
            let hints = try ["C copy", "⇧ format", "⌥ close"].map { try XCTUnwrap(strings[$0], locale.lastPathComponent) }
            let line = hints.joined(separator: MagnifierRenderer.hintSeparator) as NSString
            let width = line.size(withAttributes: MagnifierRenderer.hintAttributes(color: .white)).width
            XCTAssertLessThanOrEqual(width, MagnifierRenderer.panelSize.width - 8, "\(locale.lastPathComponent): \(line)")
            checked += 1
        }
        XCTAssertEqual(checked, 40)
    }
}
