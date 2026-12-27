import Cocoa
import XCTest

/// Flipping the editor's picture: every pixel ends up where a mirror shows it, everything
/// drawn on it follows, and a cover still hides what it hid. The reference throughout is the
/// flattened picture, flipped.
@MainActor
final class PictureFlipTests: XCTestCase {
    private typealias Turns = EditorRotationTests

    /// The canvas of `EditorRotationTests.samples`.
    private let canvas = NSRect(x: 0, y: 0, width: 150, height: 100)

    private func flip(_ view: OverlayView, _ horizontally: Bool) {
        if horizontally { view.flipImageHorizontally() } else { view.flipImageVertically() }
    }

    private func mirrored(_ rect: NSRect, _ horizontally: Bool, in canvas: NSRect) -> NSRect {
        NSRect(x: horizontally ? canvas.maxX - rect.maxX : rect.minX, y: horizontally ? rect.minY : canvas.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    private func output(of view: OverlayView) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    /// A drawing without pixels, like an SVG file loaded as a stamp.
    private func vectorPicture() throws -> NSImage {
        let picture = try XCTUnwrap(NSImage(data: Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
        <rect width="40" height="20" fill="#ff0000"/><rect x="40" y="20" width="40" height="20" fill="#0000ff"/></svg>
        """.utf8)))
        XCTAssertNil(picture.ownPixels)
        return picture
    }

    // MARK: - Pixels

    func testEveryPixelMovesToItsPlaceAndNoneIsResampled() throws {
        for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            for scale in [1.0, 2.0, 300.0 / 72] {
                let source = Turns.bitmap(width: 333, height: 170, space: space) { x, y in
                    [UInt8(x & 255), UInt8(y), UInt8(x >> 8)]
                }
                let size = NSSize(width: 333 / scale, height: 170 / scale), before = try PixelGrid(source)
                for horizontally in [true, false] {
                    let editor = Turns.makeEditor(NSImage(cgImage: source, size: size))
                    flip(editor, horizontally)
                    let flipped = try XCTUnwrap(editor.screenshotImage), label = "\(horizontally), \(space), \(scale)x"
                    XCTAssertEqual(flipped.size, size, label)
                    let pixels = try XCTUnwrap(flipped.backingCGImage)
                    XCTAssertEqual(pixels.colorSpace?.name, space, label)
                    let after = try PixelGrid(pixels)
                    XCTAssertEqual([after.width, after.height], [333, 170], label)
                    let moved = (0..<170).allSatisfy { y in
                        (0..<333).allSatisfy { x in
                            after.rgba(horizontally ? 332 - x : x, horizontally ? y : 169 - y) == before.rgba(x, y)
                        }
                    }
                    XCTAssertTrue(moved, label)
                }
            }
        }
    }

    // MARK: - Everything drawn on it

    /// Also after the picture was turned or got another size. What is drawn has another angle or
    /// scale then.
    private func change(_ editor: EditorView, _ part: NSRect?, by step: String) throws -> NSRect? {
        switch step {
        case "turned":
            editor.rotateImage(.left)
            return part?.applying(QuarterTurn.left.transform(from: canvas.size))
        case "resized":
            let size = try XCTUnwrap(editor.pictureSize?.scaled(toPercent: 160))
            XCTAssertTrue(editor.resizePicture(to: size))
            return part?.applying(CGAffineTransform(scaleX: 1.6, y: 1.6))
        default: return part
        }
    }

    /// A tool without a sample could be left behind, and nobody would see it.
    func testThereIsASampleOfEveryToolThatDraws() {
        let others: Set<AnnotationTool> = [.select, .crop, .colorSampler]
        XCTAssertEqual(Set(Turns.samples().map(\.annotation.tool)), Set(AnnotationTool.allCases).subtracting(others))
    }

    func testEverythingDrawnOnItIsMirroredWithThePicture() throws {
        // Words stay readable. Shaky lines come from a seed, and a censor's tiles start at its
        // left edge again, whichever that is.
        let others: Set = ["text", "emoji", "number", "arrow sketchy", "censor scramble", "censor pixelate"]
        for step in ["as it is", "turned", "resized"] {
            for horizontally in [true, false] {
                let vector = Annotation(tool: .stamp, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 100, y: 60),
                                        color: .black, strokeWidth: 0)
                vector.stampImage = try vectorPicture()
                let samples = Turns.samples().filter { !others.contains($0.name) } + [Turns.Sample(name: "vector", annotation: vector)]
                for sample in samples {
                    let editor = Turns.editor(with: sample)
                    let part = try change(editor, sample.part, by: step)
                    let flattened = try XCTUnwrap(editor.captureSelectedRegion())
                    flip(editor, horizontally)
                    let difference = try Turns.difference(editor.captureSelectedRegion(), flattened.mirrored(horizontally: horizontally),
                                                          part: part.map { mirrored($0, horizontally, in: editor.selectionRect) })
                    // macOS puts each letter on a whole pixel, so it can be one off. Larger ones have longer edges.
                    XCTAssertLessThanOrEqual(difference, step == "resized" ? 1.5 * sample.tolerance : sample.tolerance,
                                             "\(sample.name) flipped \(horizontally ? "horizontally" : "vertically"), \(step)")
                }
            }
        }
    }

    func testWordsAndEmojiStayReadableAndMoveWithTheirPlace() throws {
        for horizontally in [true, false] {
            for sample in Turns.samples() where ["text", "emoji"].contains(sample.name) {
                let editor = Turns.makeEditor(ImageProbe.solidImage(width: 150, height: 100, color: .white))
                editor.setAnnotations([sample.annotation])
                let box = sample.annotation.boundingRect, before = try output(of: editor)
                flip(editor, horizontally)
                let place = sample.annotation.boundingRect, after = try output(of: editor)
                XCTAssertEqual(place, mirrored(box, horizontally, in: canvas), sample.name)
                let looksTheSame = (0..<Int(box.height)).allSatisfy { y in
                    (0..<Int(box.width)).allSatisfy { x in
                        after.rgba(Int(place.minX) + x, 99 - Int(place.minY) - y) == before.rgba(Int(box.minX) + x, 99 - Int(box.minY) - y)
                    }
                }
                XCTAssertTrue(looksTheSame, "\(sample.name) must not be mirrored itself")
            }
        }
    }

    func testANumberStaysReadableAndPointsToTheSamePlace() {
        let editor = Turns.makeEditor(width: 300, height: 200)
        let badge = Annotation(tool: .number, startPoint: NSPoint(x: 40, y: 50), endPoint: NSPoint(x: 120, y: 90), color: .red, strokeWidth: 3)
        badge.number = 1
        badge.numberRotation = 0.3
        editor.annotations = [badge]
        editor.flipImageHorizontally()
        XCTAssertEqual([badge.startPoint, badge.endPoint], [NSPoint(x: 260, y: 50), NSPoint(x: 180, y: 90)])
        XCTAssertEqual(badge.numberRotation, -0.3)
    }

    /// A line that points to the right has its label above it.
    func testTheLabelOfAMeasureLineIsOnTheMirroredSide() throws {
        for horizontally in [true, false] {
            let editor = Turns.makeEditor(ImageProbe.solidImage(width: 150, height: 100, color: .white))
            editor.setAnnotations([Annotation(tool: .measure, startPoint: NSPoint(x: 12, y: 50), endPoint: NSPoint(x: 138, y: 50),
                                              color: .white, strokeWidth: 2)])
            func darkPixels() throws -> (above: Int, below: Int) {
                let grid = try output(of: editor)
                func count(_ rows: Range<Int>) -> Int {
                    rows.reduce(0) { sum, y in sum + (0..<150).filter { grid.rgba($0, y)[0] < 100 }.count }
                }
                return (count(0..<50), count(50..<100))
            }
            let before = try darkPixels()
            XCTAssertGreaterThan(before.above, 200)
            XCTAssertLessThan(before.below, 50)
            flip(editor, horizontally)
            let after = try darkPixels()
            XCTAssertGreaterThan(horizontally ? after.above : after.below, 200, "horizontally: \(horizontally)")
            XCTAssertLessThan(horizontally ? after.below : after.above, 50, "horizontally: \(horizontally)")
        }
    }

    /// Reads every stored property, so a position or an angle added to `Annotation` later
    /// has to follow the picture too.
    func testNoPositionIsLeftBehind() {
        let followsTheCanvas = Set(["sourceImageBounds", "outlineGlowRect"])
        for horizontally in [true, false] {
            for tool in [AnnotationTool.line, .rectangle, .text, .loupe, .moveArea] {
                let annotation = Annotation(tool: tool, startPoint: NSPoint(x: 11, y: 12), endPoint: NSPoint(x: 53, y: 34),
                                            color: .red, strokeWidth: 3)
                annotation.rotation = 0.4
                annotation.numberRotation = 0.3
                if tool == .text {
                    annotation.textDrawRect = NSRect(x: 11, y: 12, width: 42, height: 22)
                } else {
                    annotation.points = [NSPoint(x: 11, y: 12), NSPoint(x: 53, y: 34)]
                    annotation.controlPoint = NSPoint(x: 21, y: 90)
                    annotation.anchorPoints = [NSPoint(x: 11, y: 12), NSPoint(x: 70, y: 80), NSPoint(x: 53, y: 34)]
                    annotation.loupeSourceRect = NSRect(x: 100, y: 5, width: 10, height: 10)
                    annotation.moveSourceRect = NSRect(x: 110, y: 5, width: 10, height: 10)
                }
                let before = Reflect.describedProperties(of: annotation)
                let places = Reflect.storedProperties(of: annotation).filter { property in
                    let isPosition = property.value is NSPoint || property.value is NSRect || property.value is [NSPoint]
                    return isPosition && !followsTheCanvas.contains(property.name) && (tool == .text || property.name != "textDrawRect")
                        || property.name.lowercased().hasSuffix("rotation")
                }.map(\.name)
                XCTAssertGreaterThan(places.count, 4)
                [annotation].mirror(horizontally: horizontally, in: canvas)
                let after = Reflect.describedProperties(of: annotation)
                for name in places {
                    XCTAssertNotEqual(before[name], after[name], "\(tool): \(name) stayed as it was")
                }
            }
        }
    }

    // MARK: - Covers

    /// Whether a point of the canvas lies well inside a shape in `box`, turned by `angle`.
    private func isHidden(_ point: NSPoint, by box: NSRect, turned angle: CGFloat, isRound: Bool) -> Bool {
        let x = point.x - box.midX, y = point.y - box.midY
        let along = abs(x * cos(angle) + y * sin(angle)) / (box.width / 2 - 1)
        let across = abs(y * cos(angle) - x * sin(angle)) / (box.height / 2 - 1)
        return isRound ? hypot(along, across) < 1 : max(along, across) < 1
    }

    /// Slanted text under a cover that was turned to lie on it.
    func testATurnedCoverStaysOnWhatItHides() throws {
        let box = NSRect(x: 20, y: 40, width: 80, height: 16), angle: CGFloat = 0.5
        for tool in [AnnotationTool.rectangle, .filledRectangle, .ellipse] {
            for horizontally in [true, false] {
                let outputs = try [UInt64(7), 8].map { seed -> PixelGrid in
                    var hidden = SeededGenerator(seed: seed)
                    let picture = NSImage(cgImage: Turns.bitmap(width: 300, height: 200) { x, y in
                        let gray = UInt8(truncatingIfNeeded: hidden.next() >> 20)
                        let point = NSPoint(x: (CGFloat(x) + 0.5) / 2, y: 100 - (CGFloat(y) + 0.5) / 2)
                        return self.isHidden(point, by: box, turned: angle, isRound: tool == .ellipse) ? [gray, gray, gray] : [240, 240, 240]
                    }, size: canvas.size)
                    let editor = Turns.makeEditor(picture)
                    let cover = Annotation(tool: tool, startPoint: box.origin, endPoint: NSPoint(x: box.maxX, y: box.maxY),
                                           color: .black, strokeWidth: 2)
                    cover.rectFillStyle = .fill
                    cover.rotation = angle
                    editor.setAnnotations([cover])
                    flip(editor, horizontally)
                    return try output(of: editor)
                }
                XCTAssertEqual(outputs[0].differences(from: outputs[1]), 0, "\(tool), horizontally: \(horizontally)")
            }
        }
    }

    /// Add Capture and the stamp tool put another picture on the canvas, with covers of its own.
    func testACoverOnAPlacedPictureStaysOnWhatItHides() throws {
        let secret = NSRect(x: 10, y: 12, width: 30, height: 14), corner = NSPoint(x: 30, y: 20)
        for isCapture in [true, false] {
            for horizontally in [true, false] {
                let outputs = try [UInt64(7), 8].map { seed -> PixelGrid in
                    let editor = Turns.makeEditor(ImageProbe.solidImage(width: 150, height: 100))
                    let picture = Annotation(tool: .stamp, startPoint: corner, endPoint: NSPoint(x: corner.x + 100, y: corner.y + 70),
                                             color: .clear, strokeWidth: 0)
                    picture.stampImage = CensorSecrecyTests.capture(scale: 1, seed: seed, under: secret)
                    picture.isCaptureStamp = isCapture
                    let place = secret.offsetBy(dx: corner.x, dy: corner.y)
                    let cover = Annotation(tool: .rectangle, startPoint: place.origin, endPoint: NSPoint(x: place.maxX, y: place.maxY),
                                           color: .black, strokeWidth: 2)
                    cover.rectFillStyle = .fill
                    editor.setAnnotations([picture, cover])
                    flip(editor, horizontally)
                    return try output(of: editor)
                }
                XCTAssertEqual(outputs[0].differences(from: outputs[1]), 0, "a capture: \(isCapture), horizontally: \(horizontally)")
            }
        }
    }

    /// Words that end with a secret, and something over it. The secret stands beside or below the
    /// rest: if the words stayed readable, a flip would take the cover off it.
    private func editorWithCoveredWords(_ secret: String, isTyped: Bool, below: Bool = false) throws -> EditorView {
        let editor = Turns.makeEditor(ImageProbe.solidImage(width: 150, height: 100, color: .white))
        let box = NSRect(x: 15, y: 20, width: 90, height: 40), text = (below ? "Key\n" : "Key ") + secret
        let words = Annotation(tool: isTyped ? .text : .translateOverlay, startPoint: box.origin,
                               endPoint: NSPoint(x: box.maxX, y: box.maxY), color: .yellow, strokeWidth: 0)
        words.fontSize = 13
        words.text = text
        if isTyped {
            words.attributedText = NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.black])
            words.textDrawRect = box
            XCTAssertTrue(words.reRenderTextImage())
        }
        let rest = ("Key" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
        // Typed words are drawn over censors: only a shape can cover them.
        let cover = Annotation(tool: isTyped ? .rectangle : .pixelate,
                               startPoint: NSPoint(x: below ? 9 : box.minX + 5 + rest.width, y: 14),
                               endPoint: NSPoint(x: 111, y: below ? box.maxY - 2 - rest.height : 66), color: .black, strokeWidth: 2)
        cover.rectFillStyle = .fill
        cover.censorMode = .solid
        editor.setAnnotations([words, cover])
        editor.undoStack = []
        return editor
    }

    func testACoverOnAPartOfSomeWordsStaysOnTheSameWords() throws {
        for isTyped in [true, false] {
            for horizontally in [true, false] {
                let label = "typed: \(isTyped), horizontally: \(horizontally)"
                let editors = try ["hunter2", "swordfi"].map { try editorWithCoveredWords($0, isTyped: isTyped, below: !horizontally) }
                func differences() throws -> Int { try output(of: editors[0]).differences(from: try output(of: editors[1])) }
                XCTAssertEqual(try differences(), 0, "\(label): the cover hides what differs")
                let before = try output(of: editors[0])
                for editor in editors { flip(editor, horizontally) }
                XCTAssertEqual(try differences(), 0, label)
                XCTAssertGreaterThan(try output(of: editors[0]).differences(from: before), 100, "\(label): the rest shows")

                // Neither a change of the look nor another flip brings them back.
                for editor in editors {
                    editor.annotations[0].fontSize = 14
                    editor.annotations[0].reRenderTextImage()
                    editor.editTextAnnotation(editor.annotations[0])
                    XCTAssertFalse(editor.textEditor.isEditing, "\(label): an empty box would open")
                }
                XCTAssertEqual(try differences(), 0, label)
                for editor in editors { flip(editor, !horizontally) }
                XCTAssertEqual(try differences(), 0, label)
                if isTyped {
                    for editor in editors {
                        let saved = try XCTUnwrap(AnnotationSerializer.encode(editor.annotations))
                        editor.setAnnotations(try XCTUnwrap(AnnotationSerializer.decode(saved, requireAll: true)))
                    }
                    XCTAssertEqual(try differences(), 0, "\(label): saved and opened again")
                }
            }
        }
    }

    func testUndoMakesCoveredWordsAsTheyWere() throws {
        let editor = try editorWithCoveredWords("hunter2", isTyped: true), before = try output(of: editor)
        editor.flipImageHorizontally()
        XCTAssertNil(editor.annotations[0].attributedText)
        XCTAssertNil(editor.annotations[0].text, "a project file would hold it")
        editor.undo()
        XCTAssertEqual(editor.annotations[0].attributedText?.string, "Key hunter2")
        XCTAssertEqual(try output(of: editor).differences(from: before), 0)
    }

    /// A box under a label is its background.
    func testWordsOnAShapeStayReadable() throws {
        let editor = try editorWithCoveredWords("hunter2", isTyped: true)
        editor.annotations.reverse()
        editor.flipImageHorizontally()
        XCTAssertEqual(editor.annotations[1].attributedText?.string, "Key hunter2")
    }

    /// Duplicate puts a copy of a moved area 15 points away, and at 300 dpi that is between two
    /// pixels. Rounded to the other side, a column of it would come out beside a cover.
    func testACopyBetweenTwoPixelsStaysOnTheOneWhereItIsDrawn() throws {
        let changes: [(name: String, change: (EditorView) -> Void, picture: (NSImage) -> NSImage?)] = [
            ("mirrored", { $0.flipImageHorizontally() }, { $0.mirrored(horizontally: true) }),
            ("upside down", { $0.flipImageVertically() }, { $0.mirrored(horizontally: false) }),
            ("turned left", { $0.rotateImage(.left) }, { $0.turned(.left) }),
            ("turned right", { $0.rotateImage(.right) }, { $0.turned(.right) }),
        ]
        for (name, change, picture) in changes {
            let copy = Annotation(tool: .moveArea, startPoint: NSPoint(x: 90.25, y: 50.25), endPoint: NSPoint(x: 130.25, y: 80.25),
                                  color: .clear, strokeWidth: 0)
            copy.stampImage = ImageProbe.quadrantImage(width: 80, height: 60)
            let editor = Turns.editor(with: Turns.Sample(name: name, annotation: copy))
            let flattened = try XCTUnwrap(editor.captureSelectedRegion())
            change(editor)
            let expected = try PixelGrid(try XCTUnwrap(picture(flattened)))
            XCTAssertEqual(try output(of: editor).differences(from: expected), 0, name)
        }
    }

    // MARK: - Undo

    /// A preview's picture was drawn again for the main display: beside one that isn't Retina it lost half its pixels.
    func testTheMenuOfAPreviewMovesPixels() throws {
        let opposites: [(ImageContextTransform, ImageContextTransform)] = [(.rotateLeft, .rotateRight), (.rotateRight, .rotateLeft),
                                                                           (.flipHorizontal, .flipHorizontal), (.flipVertical, .flipVertical)]
        for scale in [1, 2] as [CGFloat] {
            let image = ImageProbe.quadrantImage(width: 40, height: 28), corner = try PixelGrid(image)
            image.size = NSSize(width: 40 / scale, height: 28 / scale)
            for (transform, back) in opposites {
                let moved = try XCTUnwrap(image.macshotTransformed(transform)), pixels = try PixelGrid(moved)
                let isTurned = transform == .rotateLeft || transform == .rotateRight
                XCTAssertEqual([pixels.width, pixels.height], isTurned ? [28, 40] : [40, 28], transform.title)
                XCTAssertEqual(moved.size, isTurned ? NSSize(width: image.size.height, height: image.size.width) : image.size)
                XCTAssertEqual(try PixelGrid(XCTUnwrap(moved.macshotTransformed(back))).differences(from: corner), 0, transform.title)
                // What the top left corner shows now was in this one.
                let source = [.rotateLeft: (39, 0), .rotateRight: (0, 27), .flipHorizontal: (39, 0), .flipVertical: (0, 27)][transform]!
                XCTAssertEqual(pixels.rgba(0, 0), corner.rgba(source.0, source.1), transform.title)
            }
        }
    }

    func testOneUndoAndRedoCarryThePictureAndEverythingOnIt() throws {
        for horizontally in [true, false] {
            for sample in Turns.samples() {
                let editor = Turns.editor(with: sample)
                let picture = try XCTUnwrap(editor.screenshotImage?.backingCGImage), original = Turns.state(of: sample.annotation)
                let before = editor.captureSelectedRegion()
                flip(editor, horizontally)
                let flippedState = Turns.state(of: sample.annotation), after = editor.captureSelectedRegion()
                XCTAssertNotEqual(original, flippedState, sample.name)
                XCTAssertEqual(editor.undoStack.count, 1, "\(sample.name): a flip is one step")

                editor.undo()
                XCTAssertEqual(Turns.state(of: sample.annotation), original, "\(sample.name), undone")
                XCTAssertTrue(editor.screenshotImage?.backingCGImage === picture, "the picture itself, not a copy flipped back")
                XCTAssertEqual(try Turns.difference(editor.captureSelectedRegion(), before), 0, sample.name)
                editor.redo()
                XCTAssertEqual(Turns.state(of: sample.annotation), flippedState, "\(sample.name), redone")
                XCTAssertEqual(try Turns.difference(editor.captureSelectedRegion(), after), 0, sample.name)

                flip(editor, horizontally)
                XCTAssertEqual(try Turns.difference(editor.captureSelectedRegion(), before), 0, "\(sample.name): two flips are none")
            }
        }
    }
}
