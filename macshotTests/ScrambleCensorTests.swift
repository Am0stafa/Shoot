import Cocoa
import XCTest

/// The Scramble censor: tiles in the colors around it. That its output doesn't
/// depend on what it covers is in CensorSecrecyTests, with Solid and Erase.
@MainActor
final class ScrambleCensorTests: XCTestCase {

    private func censor(_ rect: NSRect, on image: NSImage? = nil, seed: UInt32? = nil) -> Annotation {
        let censor = Annotation(tool: .pixelate, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                color: NSColor.black.withAlphaComponent(0.2), strokeWidth: 2)
        censor.censorMode = .scramble
        if let seed { censor.randomSeed = seed }
        if let image {
            censor.sourceImage = image
            censor.sourceImageBounds = NSRect(origin: .zero, size: image.size)
            censor.bakePixelate()
        }
        return censor
    }

    private func gray(_ level: CGFloat) -> CGColor {
        CGColor(srgbRed: level / 255, green: level / 255, blue: level / 255, alpha: 1)
    }

    /// A gray image with a saturated secret in it. Scramble covers it in grays,
    /// so any color left is the secret showing through.
    private func image(_ size: NSSize, scale: Int, background: CGFloat = 236, secret: NSRect) -> NSImage {
        let image = ImageProbe.makeImage(width: Int(size.width) * scale, height: Int(size.height) * scale) { context in
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.setFillColor(self.gray(background))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            context.fill(secret)
        }
        image.size = size
        return image
    }

    private func editor(on image: NSImage, _ annotations: [Annotation] = []) -> EditorView {
        let editor = EditorView(frame: NSRect(origin: .zero, size: image.size))
        editor.screenshotImage = image
        editor.applySelection(editor.bounds)
        editor.setAnnotations(annotations)
        return editor
    }

    private func cover(_ censor: Annotation) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(censor.bakedBlurNSImage?.backingCGImage))
    }

    private func png(_ censor: Annotation) throws -> Data {
        let cover = try XCTUnwrap(censor.bakedBlurNSImage?.backingCGImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: cover).representation(using: .png, properties: [:]))
    }

    // MARK: - The pattern

    func testACensorKeepsItsPatternAndOthersHaveTheirOwn() throws {
        let source = ImageProbe.solidImage(width: 120, height: 80, color: gray(238))
        let rect = NSRect(x: 16, y: 16, width: 80, height: 40)
        let first = censor(rect, on: source)
        let pattern = try png(first)

        first.bakedBlurNSImage = nil
        first.bakePixelate()
        XCTAssertEqual(try png(first), pattern, "made again, as after a move")
        let copy = first.clone()
        copy.bakedBlurNSImage = nil
        copy.sourceImage = source
        copy.sourceImageBounds = NSRect(origin: .zero, size: source.size)
        copy.bakePixelate()
        XCTAssertEqual(try png(copy), pattern)
        XCTAssertNotEqual(try png(censor(rect, on: source)), pattern, "another censor")
    }

    func testTilesAreEightPointsWideOnEveryDisplay() throws {
        for scale in [1, 2] {
            let source = image(NSSize(width: 400, height: 60), scale: scale, secret: .zero)
            let grid = try cover(censor(NSRect(x: 0, y: 10, width: 400, height: 40), on: source, seed: 77_777))
            let row = grid.height / 2
            let steps = (1..<grid.width).filter { grid.rgba($0, row) != grid.rgba($0 - 1, row) }
            // 50 tiles. A few neighbours can come out in the same shade.
            XCTAssertGreaterThanOrEqual(steps.count, 42, "at \(scale)x")
            XCTAssertLessThanOrEqual(steps.count, 49, "at \(scale)x")
            XCTAssertTrue(steps.allSatisfy { $0 % (8 * scale) == 0 }, "at \(scale)x")
        }
    }

    // MARK: - Outputs

    func testScrambleCoversEveryPixelInEveryOutputAndAfterReopening() throws {
        try withDefaults(["imageFormat": "png", "downscaleRetina": false]) {
            let secret = NSRect(x: 10, y: 12, width: 40, height: 20)
            for (scale, margin) in [(1, CGFloat.zero), (2, 0), (1, 0.25), (2, 0.25)] {
                let raw = image(NSSize(width: 80, height: 60), scale: scale, secret: secret)
                let mark = censor(secret.insetBy(dx: -margin, dy: -margin), seed: 583)
                let flat = try XCTUnwrap(editor(on: raw, [mark]).captureSelectedRegion())

                let snapshot = try MacshotProjectFile.Snapshot(
                    rawImage: raw, flattenedImage: flat, annotations: [mark], editState: nil)
                guard case .editable(let image, let marks, _) =
                        try MacshotProjectFile.contents(of: try MacshotProjectFile.decode(snapshot.encoded())) else {
                    return XCTFail("expected an editable project")
                }
                XCTAssertEqual(marks.first?.censorMode, .scramble)
                let reopened = try XCTUnwrap(editor(on: image, marks).captureSelectedRegion())
                marks.first?.bakedBlurNSImage = nil
                let remade = try XCTUnwrap(editor(on: image, marks).captureSelectedRegion())

                let prepared = try ImageEncoder.PreparedImage(flat)
                var outputs = ImageEncoder.clipboardRepresentations(for: prepared, includeConfiguredFormat: false)
                    .map { ($0.type.rawValue, $0.data) }
                outputs.append(("saved PNG", try XCTUnwrap(prepared.encode())))
                outputs.append(("reopened project", try XCTUnwrap(ImageEncoder.encode(reopened))))
                outputs.append(("project with its cover made again", try XCTUnwrap(ImageEncoder.encode(remade))))
                let expected = try PixelGrid(flat)
                for (name, data) in outputs {
                    let grid = try PixelGrid(try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage))
                    XCTAssertEqual([grid.width, grid.height], [80 * scale, 60 * scale])
                    XCTAssertEqual(grid.rgba(2, 2), [236, 236, 236, 255], "what isn't covered stays")
                    for y in (60 - 32) * scale..<(60 - 12) * scale {
                        for x in 10 * scale..<50 * scale {
                            let pixel = grid.rgba(x, y)
                            guard pixel[0] == pixel[1], pixel[1] == pixel[2], pixel[3] == 255, pixel == expected.rgba(x, y) else {
                                return XCTFail("\(name) at \(scale)x, margin \(margin): \(pixel) at (\(x), \(y))")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Drawn with the tool itself. A censor under 4 points used to cover nothing.
    func testNarrowStripsAreCovered() throws {
        try withDefaults(["censorMode": CensorMode.scramble.rawValue, "censorTextOnly": false]) {
            for size in [NSSize(width: 1, height: 150), NSSize(width: 4, height: 150), NSSize(width: 150, height: 3)] {
                for scale in [1, 2] {
                    let strip = NSRect(origin: NSPoint(x: 20, y: 20), size: size)
                    let editor = editor(on: image(NSSize(width: 200, height: 200), scale: scale, background: 255, secret: strip))
                    let handler = PixelateToolHandler()
                    editor.activeAnnotation = handler.start(at: strip.origin, canvas: editor)
                    handler.update(to: NSPoint(x: strip.maxX, y: strip.maxY), shiftHeld: false, canvas: editor)
                    handler.finish(canvas: editor)
                    XCTAssertEqual(editor.annotations.map(\.censorMode), [.scramble], "\(size)")

                    let grid = try PixelGrid(try XCTUnwrap(editor.captureSelectedRegion()))
                    for y in (200 - Int(strip.maxY)) * scale..<(200 - Int(strip.minY)) * scale {
                        for x in Int(strip.minX) * scale..<Int(strip.maxX) * scale {
                            let pixel = grid.rgba(x, y)
                            guard pixel[0] == pixel[1], pixel[1] == pixel[2], pixel[0] < 255 else {
                                return XCTFail("\(size) at \(scale)x: \(pixel) at (\(x), \(y))")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Beyond the image's edge there is only black, which would darken the tiles.
    func testNothingFromBeyondTheImageGetsIntoTheTiles() throws {
        let size = NSSize(width: 80, height: 60)
        let corner = NSRect(x: 0, y: 40, width: 36, height: 20)
        let grid = try cover(censor(corner, on: image(size, scale: 2, background: 248, secret: corner), seed: 12_345))
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let pixel = grid.rgba(x, y)
                guard pixel[0] == pixel[1], pixel[1] == pixel[2], pixel[0] > 130 else {
                    return XCTFail("\(pixel) at (\(x), \(y))")
                }
            }
        }
        let everything = NSRect(origin: .zero, size: size)
        let full = try cover(censor(everything, on: image(size, scale: 2, secret: everything), seed: 67_890)).rgba(10, 10)
        XCTAssertEqual(full[0], full[1])
        XCTAssertEqual(full[3], 255)
    }

    // MARK: - Files of other versions

    func testStoredModesKeepTheirMeaning() throws {
        XCTAssertEqual(CensorMode.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(CensorMode(rawValue: 4), .scramble)
        XCTAssertEqual(CensorMode(rawValue: 5), .transparent)
        let legacy = Data("""
        [{"tool":\(AnnotationTool.pixelate.rawValue),"startX":10,"startY":12,"endX":50,"endY":32,\
        "colorRGBA":[0,0,0,1],"strokeWidth":2}]
        """.utf8)
        XCTAssertEqual(try XCTUnwrap(AnnotationSerializer.decode(legacy)?.first).censorMode, .pixelate)
    }

    /// A version without Scramble takes it for Pixelate and shows the cover
    /// that is stored with it.
    func testAnOlderVersionStillShowsTheCover() throws {
        let secret = NSRect(x: 10, y: 12, width: 40, height: 20)
        let raw = image(NSSize(width: 80, height: 60), scale: 2, secret: secret)
        let stored = try XCTUnwrap(AnnotationSerializer.encode([censor(secret, on: raw)]))
        let mark = try XCTUnwrap(AnnotationSerializer.decode(stored)?.first)
        XCTAssertNotNil(mark.bakedBlurNSImage)
        mark.censorMode = .pixelate
        let pixel = try PixelGrid(try XCTUnwrap(editor(on: raw, [mark]).captureSelectedRegion())).rgba(60, 76)
        XCTAssertEqual(pixel[0], pixel[1])
        XCTAssertEqual(pixel[1], pixel[2])
    }
}
