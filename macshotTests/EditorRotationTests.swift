import Cocoa
import XCTest

/// Turning the editor's picture by 90°: every pixel lands where a real turn
/// puts it, everything drawn on it follows, and undo puts all of it back
/// together. The reference throughout is the flattened picture, turned.
@MainActor
final class EditorRotationTests: XCTestCase {

    static func makeEditor(_ image: NSImage) -> EditorView {
        let view = EditorView()
        view.frame = NSRect(origin: .zero, size: image.size)
        view.layoutEditorDocument(forImageSize: image.size)
        view.screenshotImage = image
        view.applySelection(NSRect(origin: .zero, size: image.size))
        return view
    }

    static func makeEditor(width: Int = 300, height: Int = 200) -> EditorView {
        makeEditor(ImageProbe.quadrantImage(width: width, height: height))
    }

    // MARK: - Pixels

    static func bitmap(width: Int, height: Int, space: CFString = CGColorSpace.sRGB,
                        color: (Int, Int) -> [UInt8]) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let rgb = color(x, y)
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (rgb[0], rgb[1], rgb[2])
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: space)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func testEveryPixelMovesToItsPlaceAndNoneIsResampled() throws {
        for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            for scale in [1.0, 2.0, 300.0 / 72] {
                // No two pixels are alike, so one that is mirrored, shifted
                // or blended with a neighbour can't pass for the right one.
                let source = Self.bitmap(width: 333, height: 170, space: space) { x, y in
                    [UInt8(x & 255), UInt8(y), UInt8(x >> 8)]
                }
                let size = NSSize(width: 333 / scale, height: 170 / scale)
                let before = try PixelGrid(source)
                for turn in QuarterTurn.allCases {
                    let turned = try XCTUnwrap(NSImage(cgImage: source, size: size).turned(turn))
                    let label = "\(turn), \(space), \(scale)x"
                    XCTAssertEqual(turned.size, NSSize(width: size.height, height: size.width), label)
                    let pixels = try XCTUnwrap(turned.backingCGImage)
                    XCTAssertEqual(pixels.colorSpace?.name, space, label)
                    let after = try PixelGrid(pixels)
                    XCTAssertEqual([after.width, after.height], [170, 333], label)
                    let moved = (0..<170).allSatisfy { y in
                        (0..<333).allSatisfy { x in
                            // Counted from the top left: turned right, the left
                            // column becomes the top row.
                            let (toX, toY) = turn == .right ? (169 - y, x) : (y, 332 - x)
                            return after.rgba(toX, toY) == before.rgba(x, y)
                        }
                    }
                    XCTAssertTrue(moved, label)
                }
            }
        }
    }

    func testTheCanvasSwapsItsSides() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let margin = 2 * OverlayView.editorDocumentMargin
        editor.rotateImage(.right)
        XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 200, height: 300))
        XCTAssertEqual(editor.selectionRect, NSRect(x: 0, y: 0, width: 200, height: 300))
        XCTAssertEqual(editor.frame.size, NSSize(width: 200 + margin, height: 300 + margin))
    }

    func testAPictureDrawnOnDemandStaysSharp() throws {
        let emoji = StampEmojis.renderEmoji("A", size: 40)
        let turned = try XCTUnwrap(emoji.turned(.left))
        XCTAssertNil(turned.ownPixels, "turning it must not fix its resolution")
        let image = try XCTUnwrap(turned.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertGreaterThan(image.width, 0)
    }

    func testTheOverlayIsNotTurned() {
        let overlay = OverlayView()
        overlay.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let image = ImageProbe.quadrantImage(width: 300, height: 200)
        overlay.screenshotImage = image
        overlay.applySelection(NSRect(x: 20, y: 20, width: 100, height: 80))
        overlay.rotateImage(.right)
        XCTAssertTrue(overlay.screenshotImage === image)
        XCTAssertTrue(overlay.undoStack.isEmpty)
    }

    // MARK: - Everything drawn on it

    struct Sample {
        let name: String
        let annotation: Annotation
        /// Share of the picture that may look different from the turned
        /// flattened one: glyph edges, dash phases.
        var tolerance = 0.002
        /// Compared part of the canvas before the turn; nil for all of it.
        var part: NSRect?
    }

    /// On a 150 × 100 canvas, away from its middle, so that a wrong pivot,
    /// a missed point or the opposite direction all show.
    static func samples() -> [Sample] {
        func make(_ tool: AnnotationTool, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                  width: CGFloat = 4, _ setUp: (Annotation) -> Void = { _ in }) -> Annotation {
            let ann = Annotation(tool: tool, startPoint: NSPoint(x: x1, y: y1), endPoint: NSPoint(x: x2, y: y2),
                                 color: NSColor(srgbRed: 0.1, green: 0, blue: 0.3, alpha: 1), strokeWidth: width)
            setUp(ann)
            return ann
        }
        let stroke = [NSPoint(x: 10, y: 80), NSPoint(x: 30, y: 60), NSPoint(x: 90, y: 85), NSPoint(x: 120, y: 20)]
        var samples: [Sample] = [
            Sample(name: "pencil", annotation: make(.pencil, 10, 80, 120, 20) {
                $0.points = stroke
                $0.pressures = [0.2, 1, 0.4, 0.8]
            }),
            Sample(name: "marker", annotation: make(.marker, 10, 80, 120, 20, width: 2) { $0.points = stroke }),
            Sample(name: "line", annotation: make(.line, 12, 15, 90, 40)),
            Sample(name: "bent line", annotation: make(.line, 12, 15, 90, 40) {
                $0.controlPoint = NSPoint(x: 40, y: 90)
            }),
            Sample(name: "line through points", annotation: make(.line, 12, 15, 130, 30) {
                $0.anchorPoints = [NSPoint(x: 12, y: 15), NSPoint(x: 50, y: 80), NSPoint(x: 80, y: 20), NSPoint(x: 130, y: 30)]
            }),
            Sample(name: "rectangle", annotation: make(.rectangle, 12, 20, 90, 60) { $0.rectCornerRadius = 8 }),
            Sample(name: "rotated rectangle", annotation: make(.rectangle, 30, 30, 100, 60) { $0.rotation = 0.4 }),
            Sample(name: "dashed rectangle", annotation: make(.rectangle, 12, 20, 90, 60) { $0.lineStyle = .dashed }),
            Sample(name: "filled rectangle", annotation: make(.filledRectangle, 12, 20, 90, 60)),
            Sample(name: "ellipse", annotation: make(.ellipse, 40, 20, 130, 70) { $0.rotation = -0.7 }),
            Sample(name: "highlight", annotation: make(.highlight, 12, 20, 90, 60)),
            Sample(name: "round highlight", annotation: make(.highlight, 12, 20, 90, 60) { $0.rectCornerRadius = 15 }),
            Sample(name: "round censor", annotation: make(.pixelate, 20, 20, 100, 60) {
                $0.censorMode = .solid
                $0.rectCornerRadius = 15
            }),
            Sample(name: "number", annotation: make(.number, 40, 40, 110, 80, width: 3) {
                $0.number = 14
                $0.outlineColor = .white
            }, tolerance: 0.004),
            Sample(name: "text", annotation: make(.text, 20, 30, 110, 60) {
                $0.attributedText = NSAttributedString(string: "Turned", attributes: [.foregroundColor: NSColor.black])
                $0.textDrawRect = NSRect(x: 20, y: 30, width: 90, height: 30)
                $0.textBgColor = .yellow
                XCTAssertTrue($0.reRenderTextImage())
            }, tolerance: 0.004),
            Sample(name: "translation", annotation: make(.translateOverlay, 20, 30, 110, 50) {
                $0.text = "Bonjour"
                $0.fontSize = 13
            }, tolerance: 0.004),
            Sample(name: "picture", annotation: make(.stamp, 20, 20, 100, 60) {
                $0.stampImage = ImageProbe.quadrantImage(width: 160, height: 80)
            }),
            Sample(name: "rotated picture", annotation: make(.stamp, 40, 20, 100, 60) {
                $0.stampImage = ImageProbe.quadrantImage(width: 120, height: 80)
                $0.rotation = 0.5
            }),
            Sample(name: "emoji", annotation: make(.stamp, 20, 15, 95, 90) {
                $0.stampImage = StampEmojis.renderEmoji("◣", size: 75)
            }, tolerance: 0.004),
            Sample(name: "moved area", annotation: make(.moveArea, 90, 50, 130, 80) {
                $0.stampImage = ImageProbe.quadrantImage(width: 80, height: 60)
                $0.moveSourceRect = NSRect(x: 15, y: 15, width: 40, height: 30)
            }),
            // The ring's shading and shadow stay lit from above.
            Sample(name: "loupe", annotation: make(.loupe, 70, 30, 130, 90) {
                $0.loupeSourceRect = NSRect(x: 15, y: 10, width: 30, height: 30)
            }, part: NSRect(x: 85, y: 45, width: 30, height: 30)),
            // Its label stays readable: the end left of it.
            Sample(name: "measure line", annotation: make(.measure, 12, 20, 140, 20),
                   part: NSRect(x: 5, y: 10, width: 30, height: 30)),
            Sample(name: "blur from an older version", annotation: make(.blur, 20, 20, 100, 60)),
        ]
        for style in ArrowStyle.allCases {
            samples.append(Sample(name: "arrow \(style)", annotation: make(.arrow, 20, 30, 120, 70) {
                $0.arrowStyle = style
                $0.randomSeed = 7
            }))
        }
        for mode in CensorMode.allCases {
            samples.append(Sample(name: "censor \(mode)", annotation: make(.pixelate, 20, 20, 100, 60) {
                $0.censorMode = mode
            }))
        }
        return samples
    }

    /// Light and dark cells in no regular order: a marker or a censor over a
    /// smooth picture would hardly show.
    static func editor(with sample: Sample) -> EditorView {
        let cells = bitmap(width: 300, height: 200) { x, y in
            let gray = UInt8(truncatingIfNeeded: ((x / 5) &* 73_856_093 ^ (y / 5) &* 19_349_663) >> 7)
            return [gray, gray, gray]
        }
        let picture = NSImage(cgImage: cells, size: NSSize(width: 150, height: 100))
        let editor = makeEditor(picture)
        editor.setAnnotations([sample.annotation])
        editor.remakeCovers()  // as the area is when it is cut
        editor.undoStack = []
        return editor
    }

    private static func pixels(_ image: CGImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (image.width, image.height, bytes)
    }

    /// Share of pixels that clearly differ, inside `part` (canvas points).
    static func difference(_ a: NSImage?, _ b: NSImage?, part: NSRect? = nil) throws -> Double {
        let first = try pixels(XCTUnwrap(a?.backingCGImage))
        let second = try pixels(XCTUnwrap(b?.backingCGImage))
        guard first.width == second.width, first.height == second.height else { return 1 }
        if first.bytes == second.bytes { return 0 }
        let scale = CGFloat(first.width) / (a?.size.width ?? 1)
        let area = part ?? NSRect(origin: .zero, size: a?.size ?? .zero)
        let rows = Int(CGFloat(first.height) - area.maxY * scale)..<Int(CGFloat(first.height) - area.minY * scale)
        let columns = Int(area.minX * scale)..<Int(area.maxX * scale)
        var different = 0
        first.bytes.withUnsafeBufferPointer { one in
            second.bytes.withUnsafeBufferPointer { other in
                for y in rows {
                    for x in columns {
                        let i = (y * first.width + x) * 4
                        for c in i..<i + 4 where abs(Int(one[c]) - Int(other[c])) > 80 {
                            different += 1
                            break
                        }
                    }
                }
            }
        }
        return Double(different) / Double(max(1, rows.count * columns.count))
    }

    func testEverythingDrawnOnItTurnsWithThePicture() throws {
        for turn in QuarterTurn.allCases {
            for sample in Self.samples() {
                let editor = Self.editor(with: sample)
                let flattened = try XCTUnwrap(editor.captureSelectedRegion())
                let plain = try XCTUnwrap(editor.screenshotImage)
                XCTAssertGreaterThan(try Self.difference(flattened, plain, part: sample.part), max(0.005, 2 * sample.tolerance),
                                     "\(sample.name): the sample hardly shows")
                editor.rotateImage(turn)
                let expected = flattened.turned(turn)
                let part = sample.part?.applying(turn.transform(from: plain.size))
                let difference = try Self.difference(editor.captureSelectedRegion(), expected, part: part)
                XCTAssertLessThanOrEqual(difference, sample.tolerance, "\(sample.name) turned \(turn)")
            }
        }
    }

    /// Reads every stored property, so a position added to `Annotation` later
    /// has to follow the picture too.
    func testNoPositionIsLeftBehind() {
        let canvas = NSSize(width: 150, height: 100)
        let followsTheCanvas = Set(["sourceImageBounds", "outlineGlowRect"])
        for tool in [AnnotationTool.line, .text, .loupe] {
            let annotation = Annotation(tool: tool, startPoint: NSPoint(x: 11, y: 12), endPoint: NSPoint(x: 53, y: 34),
                                        color: .red, strokeWidth: 3)
            annotation.textDrawRect = NSRect(x: 11, y: 12, width: 42, height: 22)
            if tool != .text {
                annotation.points = [NSPoint(x: 11, y: 12), NSPoint(x: 53, y: 34)]
                annotation.controlPoint = NSPoint(x: 21, y: 90)
                annotation.anchorPoints = [NSPoint(x: 11, y: 12), NSPoint(x: 70, y: 80), NSPoint(x: 53, y: 34)]
                annotation.loupeSourceRect = NSRect(x: 100, y: 5, width: 10, height: 10)
            }
            let before = Reflect.describedProperties(of: annotation)
            let positions = Reflect.storedProperties(of: annotation).filter { property in
                let isPosition = property.value is NSPoint || property.value is NSRect || property.value is [NSPoint]
                return isPosition && !followsTheCanvas.contains(property.name)
                    && (tool == .text || property.name != "textDrawRect")
            }.map(\.name)
            XCTAssertGreaterThan(positions.count, 2)
            annotation.turn(.right, on: canvas)
            let after = Reflect.describedProperties(of: annotation)
            for name in positions {
                XCTAssertNotEqual(before[name], after[name], "\(tool): \(name) stayed where it was")
            }
        }
    }

    func testANumberBadgeKeepsItsHandlesOnItsCircleAndPointer() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let badge = Annotation(tool: .number, startPoint: NSPoint(x: 40, y: 50), endPoint: NSPoint(x: 120, y: 90),
                               color: .red, strokeWidth: 3)
        badge.number = 1
        editor.annotations = [badge]
        editor.rotateImage(.right)
        // The handles sit on these two points and drag them directly.
        XCTAssertEqual(badge.startPoint, NSPoint(x: 50, y: 260))
        XCTAssertEqual(badge.endPoint, NSPoint(x: 90, y: 180))
        XCTAssertEqual(badge.rotation, 0)
        XCTAssertEqual(badge.numberRotation, -.pi / 2, accuracy: 1e-9)
    }

    func testALabelOnItsSideIsFoundWhereItIsDrawn() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let label = Annotation(tool: .text, startPoint: NSPoint(x: 100, y: 90), endPoint: NSPoint(x: 280, y: 110),
                               color: .red, strokeWidth: 3)
        label.textDrawRect = NSRect(x: 100, y: 90, width: 180, height: 20)
        editor.annotations = [label]
        editor.rotateImage(.right)
        XCTAssertEqual(label.textDrawRect.size, NSSize(width: 180, height: 20), "a turned label must not reflow")
        XCTAssertEqual(label.boxOnCanvas, NSRect(x: 90, y: 20, width: 20, height: 180))
        XCTAssertTrue(label.hitTest(point: NSPoint(x: 100, y: 25)), "one end of the label")
        XCTAssertFalse(label.hitTest(point: NSPoint(x: 180, y: 110)), "where it would be if it wasn't turned")
    }

    /// With a picture placed on the canvas, the canvas grows to hold
    /// everything on it. A turned label must count as the area it covers.
    func testALabelOnItsSideDoesNotGrowTheCanvas() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let label = Annotation(tool: .text, startPoint: NSPoint(x: 5, y: 5), endPoint: NSPoint(x: 185, y: 25),
                               color: .red, strokeWidth: 3)
        label.textDrawRect = NSRect(x: 5, y: 5, width: 180, height: 20)
        let picture = Annotation(tool: .stamp, startPoint: NSPoint(x: 200, y: 100), endPoint: NSPoint(x: 240, y: 140),
                                 color: .clear, strokeWidth: 0)
        picture.stampImage = ImageProbe.solidImage(width: 40, height: 40)
        editor.annotations = [label, picture]
        editor.rotateImage(.right)
        editor.expandCanvasToFitAnnotations()
        XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 200, height: 300))
        XCTAssertEqual(editor.undoStack.count, 1)
    }

    /// Reopened from history or a project it has a bake but no picture to
    /// bake again from, and unbaked it would show what it hides.
    func testACensorWithoutASourceStaysBaked() throws {
        let editor = Self.makeEditor(width: 300, height: 200)
        let censor = Annotation(tool: .pixelate, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 80),
                                color: .black, strokeWidth: 2)
        let bake = ImageProbe.quadrantImage(width: 100, height: 60)
        censor.bakedBlurNSImage = bake
        editor.annotations = [censor]
        editor.rotateImage(.left)
        XCTAssertNil(censor.sourceImage)
        let turned = try XCTUnwrap(censor.bakedBlurNSImage)
        XCTAssertEqual(turned.size, NSSize(width: 60, height: 100))
        editor.undo()
        XCTAssertTrue(censor.bakedBlurNSImage === bake)
    }

    /// Their covers turn with everything else, those that leave each other out
    /// and those at the edge too, and nothing they hide comes back.
    func testRedactionsTurnWithThePicture() throws {
        typealias Secrecy = CensorSecrecyTests
        let places = [NSRect(x: 20, y: 20, width: 30, height: 10), NSRect(x: 20, y: 30, width: 30, height: 12.5),
                      NSRect(x: 75, y: 40, width: 40, height: 20)]
        try withDefaults(Secrecy.settings) {
            for mode in CensorMode.allCases {
                for turn in QuarterTurn.allCases {
                    let label = "\(mode.label), \(turn)"
                    let pictures = try [UInt64(7), 8].map { seed -> PixelGrid in
                        let view = Secrecy.canvas(EditorView(), Secrecy.capture(scale: 2, seed: seed, underAnyOf: places))
                        for place in places { PixelateToolHandler().commitAnnotation(Secrecy.censor(mode, place), canvas: view) }
                        let before = try XCTUnwrap(view.captureSelectedRegion())
                        view.rotateImage(turn)
                        let after = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
                        XCTAssertEqual(after.differences(from: try PixelGrid(try XCTUnwrap(before.turned(turn)))), 0, label)
                        view.undo()
                        let undone = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
                        XCTAssertEqual(undone.differences(from: try PixelGrid(before)), 0, "\(label), undone")
                        return after
                    }
                    guard Secrecy.secretive.contains(mode) else { continue }
                    XCTAssertEqual(pictures[0].differences(from: pictures[1]), 0, "\(label): two pictures that differ only under them")
                }
            }
        }
    }

    func testMovedCensorsAndLoupesReadTheTurnedPicture() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let censor = Annotation(tool: .pixelate, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 80),
                                color: .black, strokeWidth: 2)
        let loupe = Annotation(tool: .loupe, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 160, y: 160),
                               color: .red, strokeWidth: 2)
        editor.setAnnotations([censor, loupe])
        editor.rotateImage(.right)
        for annotation in [censor, loupe] {
            XCTAssertTrue(annotation.sourceImage === editor.screenshotImage)
            XCTAssertEqual(annotation.sourceImageBounds, NSRect(x: 0, y: 0, width: 200, height: 300))
            XCTAssertNotNil(annotation.bakedBlurNSImage)
        }
    }

    func testTheMeasureScaleIsKept() {
        let editor = Self.makeEditor(width: 300, height: 200)
        let scale = MeasureCalibration(pointsPerUnit: 4, unit: .centimeters)
        editor.setMeasureCalibration(scale)
        let ruler = Annotation(tool: .measure, startPoint: NSPoint(x: 20, y: 30), endPoint: NSPoint(x: 100, y: 30),
                               color: .red, strokeWidth: 2)
        ruler.measureCalibration = scale
        editor.annotations = [ruler]
        editor.rotateImage(.right)
        XCTAssertEqual(editor.measureCalibration, scale)
        XCTAssertEqual(ruler.measureCalibration, scale)
        XCTAssertEqual([ruler.startPoint, ruler.endPoint], [NSPoint(x: 30, y: 280), NSPoint(x: 30, y: 200)])
    }

    // MARK: - Undo

    /// Every property but the picture references, which undo swaps as a whole.
    static func state(of annotation: Annotation) -> [String: String] {
        Reflect.describedProperties(of: annotation).filter {
            !["sourceImage", "sourceImageBounds", "outlineGlowImage", "outlineGlowRect"].contains($0.key)
        }
    }

    func testOneUndoAndRedoCarryThePictureAndEverythingOnIt() throws {
        for turn in QuarterTurn.allCases {
            for sample in Self.samples() {
                let editor = Self.editor(with: sample)
                let picture = try XCTUnwrap(editor.screenshotImage?.backingCGImage)
                let original = Self.state(of: sample.annotation)
                let before = editor.captureSelectedRegion()

                editor.rotateImage(turn)
                let turnedState = Self.state(of: sample.annotation)
                let after = editor.captureSelectedRegion()
                XCTAssertNotEqual(original, turnedState, sample.name)
                XCTAssertEqual(editor.undoStack.count, 1, "\(sample.name): a turn is one step")

                for _ in 0..<2 {
                    editor.undo()
                    XCTAssertEqual(Self.state(of: sample.annotation), original, "\(sample.name), undone")
                    XCTAssertEqual(editor.selectionRect.size, NSSize(width: 150, height: 100))
                    XCTAssertTrue(editor.screenshotImage?.backingCGImage === picture, "the picture itself, not a copy turned back")
                    XCTAssertEqual(try Self.difference(editor.captureSelectedRegion(), before), 0, sample.name)
                    XCTAssertTrue(editor.undoStack.isEmpty)

                    editor.redo()
                    XCTAssertEqual(Self.state(of: sample.annotation), turnedState, "\(sample.name), redone")
                    XCTAssertEqual(editor.selectionRect.size, NSSize(width: 100, height: 150))
                    XCTAssertEqual(try Self.difference(editor.captureSelectedRegion(), after), 0, sample.name)
                    XCTAssertTrue(editor.redoStack.isEmpty)
                }
            }
        }
    }

    func testFourTurnsAreNone() throws {
        for sample in Self.samples() {
            let editor = Self.editor(with: sample)
            let before = try XCTUnwrap(editor.captureSelectedRegion())
            for _ in 0..<4 { editor.rotateImage(.right) }
            XCTAssertEqual(try Self.difference(editor.captureSelectedRegion(), before), 0, sample.name)
            if sample.annotation.tool == .text || sample.annotation.tool == .number {
                XCTAssertEqual([sample.annotation.rotation, sample.annotation.numberRotation], [0, 0],
                               "a full turn leaves nothing rotated")
            }
        }
    }

    func testAnOpenLabelIsPlacedBeforeTheTurn() throws {
        let editor = Self.makeEditor(width: 300, height: 200)
        let label = Annotation(tool: .text, startPoint: NSPoint(x: 20, y: 30), endPoint: NSPoint(x: 110, y: 60),
                               color: .red, strokeWidth: 3)
        label.attributedText = NSAttributedString(string: "Open")
        label.text = "Open"
        label.textDrawRect = NSRect(x: 20, y: 30, width: 90, height: 30)
        editor.annotations = [label]
        editor.editTextAnnotation(label)
        XCTAssertTrue(editor.annotations.isEmpty, "precondition: the open box took it off the canvas")
        editor.rotateImage(.right)
        XCTAssertTrue(editor.annotations.first === label)
        XCTAssertEqual(label.rotation, -.pi / 2, accuracy: 1e-9)
    }

    // MARK: - The window

    func testTheTopBarButtonsTurnThePicture() throws {
        let editor = Self.makeEditor(width: 300, height: 200)
        let bar = EditorTopBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
        bar.overlayView = editor
        let quarter = try XCTUnwrap(editor.screenshotImage)
        for (title, turn) in [("Rotate Right", QuarterTurn.right), ("Rotate Left", .left)] {
            let button = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == L(title) })
            XCTAssertNotNil(button.image, "\(title) has no icon")
            button.performClick(nil)
            XCTAssertEqual(try Self.difference(editor.screenshotImage, quarter.turned(turn)), 0, title)
            editor.undo()
        }
    }

    /// Turned, the long side may not fit where the short one did.
    func testAPictureThatFitTheWindowStillDoes() throws {
        let editor = Self.makeEditor(width: 600, height: 300)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 8
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 84, right: 50)
        scrollView.contentView = CenteringClipView(frame: scrollView.contentView.frame)
        scrollView.documentView = editor

        editor.rotateImage(.right)
        XCTAssertLessThan(scrollView.magnification, 1)
        let height = 600 * scrollView.magnification
        XCTAssertLessThanOrEqual(height, 500 - 84, "all of it is above the toolbars")
        XCTAssertGreaterThan(height, 300, "but no smaller than it has to be")
        XCTAssertTrue(scrollView.documentVisibleRect.contains(editor.selectionRect))

        // Zoomed in on a detail, the zoom is the user's.
        scrollView.magnification = 4
        editor.rotateImage(.left)
        XCTAssertEqual(scrollView.magnification, 4)
    }
}
