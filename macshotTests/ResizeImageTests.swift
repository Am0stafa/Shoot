import Cocoa
import XCTest

/// The editor's picture gets another number of pixels: resampled cleanly, with everything drawn
/// on it, in one step, and without anything that a cover hides coming out beside it.
@MainActor
final class ResizeImageTests: XCTestCase {

    private func editor(_ image: NSImage, _ annotations: [Annotation] = []) -> EditorView {
        let view = EditorRotationTests.makeEditor(image)
        view.setAnnotations(annotations)
        view.undoStack = []
        return view
    }

    private func resize(_ view: EditorView, toPercent percent: Double, line: UInt = #line) throws {
        let size = try XCTUnwrap(view.pictureSize?.scaled(toPercent: percent), line: line)
        XCTAssertTrue(view.resizePicture(to: size), line: line)
        XCTAssertEqual(view.pictureSize, size, line: line)
    }

    private func resampled(_ image: NSImage?, as other: NSImage?) throws -> NSImage {
        let pixels = try XCTUnwrap(image?.backingCGImage), size = try XCTUnwrap(other?.backingCGImage)
        return NSImage(cgImage: try HistoryImageSnapshot.Image.render(pixels, width: size.width, height: size.height),
                       size: try XCTUnwrap(other).size)
    }

    // MARK: - The picture

    /// Lines of one pixel turn into an even gray. Skipping pixels would leave a pattern.
    func testFineDetailIsAveraged() throws {
        for scale in [1, 2] {
            let pixels = Checkerboard.cgImage(width: 320, height: 240)
            let view = editor(NSImage(cgImage: pixels, size: NSSize(width: 320 / scale, height: 240 / scale)))
            try resize(view, toPercent: 25)
            XCTAssertEqual(view.screenshotImage?.size, NSSize(width: 80 / scale, height: 60 / scale), "a pixel keeps its size")
            XCTAssertEqual(view.selectionRect, NSRect(x: 0, y: 0, width: 80 / scale, height: 60 / scale))
            let margin = 2 * OverlayView.editorDocumentMargin
            XCTAssertEqual(view.frame.size, NSSize(width: CGFloat(80 / scale) + margin, height: CGFloat(60 / scale) + margin))
            let grid = try PixelGrid(XCTUnwrap(view.captureSelectedRegion()))
            for y in 0..<60 {
                for x in 0..<80 {
                    let pixel = grid.rgba(x, y)
                    guard abs(Int(pixel[0]) - 128) > 12 || pixel[3] != 255 else { continue }
                    return XCTFail("\(pixel) at \(x), \(y)")
                }
            }
        }
    }

    func testAnOpaquePictureStaysOpaqueToItsEdges() throws {
        for percent in [160, 73, 50, 37, 3] as [Double] {
            let view = editor(ImageProbe.quadrantImage(width: 334, height: 172))
            try resize(view, toPercent: percent)
            let grid = try PixelGrid(XCTUnwrap(view.screenshotImage))
            let clear = (0..<grid.height).contains { y in (0..<grid.width).contains { grid.rgba($0, y)[3] != 255 } }
            XCTAssertFalse(clear, "\(percent)%")
        }
    }

    func testTheOverlayIsNotResized() {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 64, height: 48)
        view.screenshotImage = ImageProbe.quadrantImage()
        view.applySelection(NSRect(x: 5, y: 5, width: 40, height: 30))
        XCTAssertFalse(view.resizePicture(to: PictureSize(width: 32, height: 24)))
        XCTAssertEqual(view.pictureSize, PictureSize(width: 64, height: 48))
        XCTAssertTrue(view.undoStack.isEmpty)
    }

    // MARK: - What is drawn on it

    /// It looks as if the finished picture was resized, also after it was saved and opened again.
    func testEverythingDrawnOnItIsResizedWithIt() throws {
        for percent in [50, 160] as [Double] {
            for sample in EditorRotationTests.samples() {
                let view = EditorRotationTests.editor(with: sample)
                let flattened = view.captureSelectedRegion()
                try resize(view, toPercent: percent)
                let result = view.captureSelectedRegion()
                let factor = CGFloat(percent / 100)
                let part = sample.part.map {
                    NSRect(x: $0.minX * factor, y: $0.minY * factor, width: $0.width * factor, height: $0.height * factor)
                }
                let difference = try EditorRotationTests.difference(result, resampled(flattened, as: result), part: part)
                // Scramble picks its colors from the pixels beside it, and those are new ones.
                let tolerance = sample.annotation.censorMode == .scramble ? 0.05 : 0.004 + sample.tolerance * 2
                XCTAssertLessThanOrEqual(difference, tolerance, "\(sample.name) at \(percent)%")

                let saved = try XCTUnwrap(AnnotationSerializer.encode(view.annotations))
                let reopened = editor(try XCTUnwrap(view.screenshotImage), try XCTUnwrap(AnnotationSerializer.decode(saved)))
                XCTAssertLessThanOrEqual(try EditorRotationTests.difference(reopened.captureSelectedRegion(), result), 0.001,
                                         "\(sample.name) at \(percent)%, opened again")

                view.undo()
                XCTAssertEqual(try EditorRotationTests.difference(view.captureSelectedRegion(), flattened), 0,
                               "\(sample.name) at \(percent)%, undone")
                XCTAssertTrue(view.undoStack.isEmpty, "one step")
                view.redo()
                XCTAssertEqual(try EditorRotationTests.difference(view.captureSelectedRegion(), result), 0,
                               "\(sample.name) at \(percent)%, redone")
            }
        }
    }

    func testMeasuredLengthsStayWhatTheyAre() throws {
        let view = editor(ImageProbe.quadrantImage(width: 400, height: 300))
        let line = Annotation(tool: .measure, startPoint: NSPoint(x: 50, y: 50), endPoint: NSPoint(x: 250, y: 50),
                              color: .red, strokeWidth: 2)
        view.annotations = [line]
        view.setMeasureCalibration(MeasureCalibration(pointsPerUnit: 20, unit: .centimeters))
        try resize(view, toPercent: 50)
        XCTAssertEqual(line.endPoint, NSPoint(x: 125, y: 25))
        for calibration in [view.measureCalibration, line.measureCalibration] {
            XCTAssertEqual(try XCTUnwrap(calibration).length(ofPoints: 100), 10, accuracy: 1e-9)
        }
        view.undo()
        for calibration in [view.measureCalibration, line.measureCalibration] {
            XCTAssertEqual(calibration, MeasureCalibration(pointsPerUnit: 20, unit: .centimeters))
        }
        view.redo()
        XCTAssertEqual(try XCTUnwrap(view.measureCalibration).pointsPerUnit, 10, accuracy: 1e-9)
    }

    /// The letters of a small font are relatively wider. A label must not wrap for that when it
    /// is drawn again in another style, or typed in again.
    func testALabelKeepsItsLines() throws {
        let view = editor(ImageProbe.quadrantImage(width: 600, height: 300))
        view.textEditor.fontSize = 24
        view.textEditor.show(in: view, at: NSPoint(x: 100, y: 200), color: .red, canvas: view)
        view.textEditor.textView?.insertText("A label with some words on two lines", replacementRange: NSRange(location: 0, length: 0))
        let label = try XCTUnwrap(view.commitTextFieldIfNeeded())
        for percent in [30, 100 / 0.3 * 2.5] as [Double] {
            try resize(view, toPercent: percent)
            let box = label.textDrawRect, picture = view.captureSelectedRegion(), steps = view.undoStack.count
            XCTAssertTrue(label.reRenderTextImage())
            view.cachedCompositedImage = nil
            XCTAssertEqual(try EditorRotationTests.difference(view.captureSelectedRegion(), picture), 0, "\(percent)%, drawn again")

            view.editTextAnnotation(label)
            let typing = try XCTUnwrap(view.textEditor.scrollView?.frame)
            XCTAssertEqual(typing.height, box.height, accuracy: label.fontSize / 2, "\(percent)%")
            XCTAssertTrue(view.commitTextFieldIfNeeded() === label)
            XCTAssertEqual(label.textDrawRect, box, "\(percent)%, opened and closed")
            XCTAssertEqual(try EditorRotationTests.difference(view.captureSelectedRegion(), picture), 0, "\(percent)%, opened and closed")
            XCTAssertEqual(view.undoStack.count, steps, "nothing was typed")

            view.editTextAnnotation(label)
            view.textEditor.textView?.insertText("This is a ", replacementRange: NSRange(location: 0, length: 0))
            view.commitTextFieldIfNeeded()
            XCTAssertEqual(label.text, "This is a A label with some words on two lines")
            XCTAssertEqual(label.textDrawRect.maxY, box.maxY, accuracy: 0.01, "the first line stays where it is")
            XCTAssertGreaterThan(label.textDrawRect.height, box.height + label.fontSize / 2, "\(percent)%: one more line")
            view.undo()
            XCTAssertEqual(label.textDrawRect, box)
            XCTAssertEqual(try EditorRotationTests.difference(view.captureSelectedRegion(), picture), 0, "\(percent)%, undone")
        }
    }

    // MARK: - Secrets

    /// Two captures that differ only under a cover still give the same picture.
    func testWhatACoverHidesDoesNotComeOutBesideIt() throws {
        func shape(_ tool: AnnotationTool, _ rect: NSRect, _ setUp: (Annotation) -> Void = { _ in }) -> Annotation {
            let shape = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                   color: .black, strokeWidth: 3)
            shape.rectFillStyle = .fill
            setUp(shape)
            return shape
        }
        let hidden = NSRect(x: 20, y: 20, width: 40, height: 30)
        var covers: [(name: String, secret: NSRect, make: () -> Annotation)] = [
            ("filled rectangle", hidden, { shape(.filledRectangle, hidden) }),
            ("rounded rectangle", hidden.insetBy(dx: 3, dy: 3), { shape(.rectangle, hidden) { $0.rectCornerRadius = 8 } }),
            ("ellipse", hidden.insetBy(dx: 7, dy: 6), { shape(.ellipse, hidden) }),
            ("moved pixels", hidden, {
                let area = Annotation(tool: .moveArea, startPoint: NSPoint(x: 70, y: 5), endPoint: NSPoint(x: 90, y: 20),
                                      color: .clear, strokeWidth: 0)
                area.stampImage = ImageProbe.quadrantImage(width: 40, height: 30)
                area.moveSourceRect = hidden
                area.isCutFromRedaction = true
                return area
            }),
        ]
        for mode in CensorSecrecyTests.secretive {
            for (place, rect) in CensorSecrecyTests.places {
                covers.append(("\(mode), \(place)", rect, {
                    let censor = CensorSecrecyTests.censor(mode, rect)
                    censor.randomSeed = 7
                    return censor
                }))
            }
        }
        for cover in covers {
            for scale in [1, 2] {
                for percent in [50, 37, 160] as [Double] {
                    let outputs = try ([2, 3] as [UInt64]).map { seed -> PixelGrid in
                        let image = CensorSecrecyTests.capture(scale: scale, seed: seed, under: cover.secret)
                        let view = editor(image, [cover.make()])
                        try resize(view, toPercent: percent)
                        return try PixelGrid(XCTUnwrap(view.captureSelectedRegion()))
                    }
                    XCTAssertEqual(outputs[0].differences(from: outputs[1]), 0, "\(cover.name) at \(scale)x, \(percent)%")
                }
            }
        }
    }

    /// The picture under a cover is still there when it is taken away again.
    func testAnUncoveredPlaceShowsTheResizedPicture() throws {
        let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
        let image = CensorSecrecyTests.capture(scale: 2, seed: 5, under: rect)
        let covered = editor(image, [CensorSecrecyTests.censor(.solid, rect)]), plain = editor(image)
        try resize(covered, toPercent: 50)
        try resize(plain, toPercent: 50)
        let grids = try [covered, plain].map { try PixelGrid(XCTUnwrap($0.screenshotImage)) }
        // 100 × 70 pixels now. Counted from the top.
        for y in 20..<50 {
            for x in 20..<60 { XCTAssertEqual(grids[0].rgba(x, y), grids[1].rgba(x, y), "\(x), \(y)") }
        }
        XCTAssertEqual(grids[0].rgba(5, 5), grids[1].rgba(5, 5))
    }

    /// A censor gets no finer when the picture is enlarged, or it would show more of what it covers.
    func testBlocksGrowWithThePicture() throws {
        for mode in [CensorMode.pixelate, .blur] {
            let rect = NSRect(x: 10, y: 10, width: 80, height: 50)
            let image = CensorSecrecyTests.capture(scale: 1, seed: 5, under: rect)
            let view = editor(image, [CensorSecrecyTests.censor(mode, rect)])
            let before = view.captureSelectedRegion()
            try resize(view, toPercent: 400)
            let after = view.captureSelectedRegion()
            let part = rect.insetBy(dx: 12, dy: 12)
            let difference = try EditorRotationTests.difference(
                after, resampled(before, as: after),
                part: NSRect(x: part.minX * 4, y: part.minY * 4, width: part.width * 4, height: part.height * 4))
            XCTAssertLessThan(difference, 0.02, "\(mode)")
        }
    }

    // MARK: - The size

    func testSizesKeepTheProportions() throws {
        let size = PictureSize(width: 2560, height: 1440)
        XCTAssertEqual(size.scaled(toPercent: 50), PictureSize(width: 1280, height: 720))
        XCTAssertEqual(size.scaled(toWidth: 1001), PictureSize(width: 1001, height: 563))
        XCTAssertEqual(size.scaled(toHeight: 1001), PictureSize(width: 1780, height: 1001))
        XCTAssertEqual(size.scaled(toLongSide: 1920), PictureSize(width: 1920, height: 1080))
        XCTAssertEqual(PictureSize(width: 300, height: 4000).scaled(toLongSide: 1280), PictureSize(width: 96, height: 1280))
        XCTAssertEqual(PictureSize(width: 3000, height: 2).scaled(toPercent: 1), PictureSize(width: 30, height: 1))
        XCTAssertEqual(size.smallerLongSides, [1920, 1280])
        XCTAssertEqual(try XCTUnwrap(size.scaled(toWidth: 640)).percent(of: size), 25)
        for impossible in [0, -5, .infinity, .nan, 1e9] as [Double] { XCTAssertNil(size.scaled(toPercent: impossible)) }
        XCTAssertNil(size.scaled(toWidth: 100_000))
        // Larger than the limit already: it can only get smaller.
        let huge = PictureSize(width: 20_000, height: 10_000)
        XCTAssertNotNil(huge.scaled(toPercent: 99))
        XCTAssertNil(huge.scaled(toPercent: 101))
    }

    private func type(_ text: String, in field: NSTextField, of view: NSTextFieldDelegate) {
        field.stringValue = text
        view.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    func testEachFieldSetsTheOthers() {
        let view = ResizeImagePopoverView(PictureSize(width: 2560, height: 1440))
        var chosen: PictureSize?
        view.onResize = { chosen = $0 }
        XCTAssertEqual([view.widthField, view.heightField, view.percentField].map(\.stringValue), ["2560", "1440", "100"])
        XCTAssertFalse(view.resizeButton.isEnabled, "it has that size")

        type("1280", in: view.widthField, of: view)
        XCTAssertEqual([view.heightField, view.percentField].map(\.stringValue), ["720", "50"])
        type("360", in: view.heightField, of: view)
        XCTAssertEqual([view.widthField, view.percentField].map(\.stringValue), ["640", "25"])
        type("10 %", in: view.percentField, of: view)
        XCTAssertEqual([view.widthField, view.heightField].map(\.stringValue), ["256", "144"])
        XCTAssertEqual(view.percentField.stringValue, "10 %", "what is being typed stays")
        view.resizeButton.performClick(nil)
        XCTAssertEqual(chosen, PictureSize(width: 256, height: 144))

        for text in ["", "0", "-3", "12.5", "wide", "999999"] {
            type(text, in: view.widthField, of: view)
            XCTAssertNil(view.size, text)
            XCTAssertFalse(view.resizeButton.isEnabled, text)
        }
        XCTAssertEqual(view.frame.size, view.fittingSize, "an error must not change the size of the popover")
    }

    // MARK: - One saved file

    private func prepared(points: NSSize, scale: Int, downscale: Bool = false) throws -> ImageEncoder.PreparedImage {
        let pixels = Checkerboard.cgImage(width: Int(points.width) * scale, height: Int(points.height) * scale)
        var result: ImageEncoder.PreparedImage?
        try withDefaults(["imageFormat": "png", "downscaleRetina": downscale]) {
            result = try ImageEncoder.PreparedImage(NSImage(cgImage: pixels, size: points))
        }
        return try XCTUnwrap(result)
    }

    private func written(_ image: ImageEncoder.PreparedImage) throws -> (size: PictureSize, dpi: Double) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(XCTUnwrap(image.encode()) as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (PictureSize(width: try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int),
                            height: try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int)),
                try XCTUnwrap(properties[kCGImagePropertyDPIWidth] as? Double))
    }

    /// The capture keeps its size on paper: half of the pixels of a Retina capture are 72 per inch.
    func testASavedFileCanHaveAnotherSize() throws {
        let points = NSSize(width: 200, height: 120)
        for (scale, downscale, percent, width, dpi) in [
            (2, false, 100, 400, 144), (2, false, 50, 200, 72), (2, true, 100, 200, 72), (2, true, 50, 100, 72),
            (1, false, 100, 200, 72), (1, false, 50, 100, 72),
        ] as [(Int, Bool, Int, Int, Double)] {
            let view = SaveOptionsView(try prepared(points: points, scale: scale, downscale: downscale))
            view.sizes.selectItem(withTitle: "\(percent)%")
            _ = view.sizes.sendAction(view.sizes.action, to: view.sizes.target)
            let file = try written(view.output)
            let label = "\(scale)x, \(downscale), \(percent)%"
            XCTAssertEqual(file.size, PictureSize(width: width, height: width * 3 / 5), label)
            XCTAssertEqual(file.dpi, dpi, accuracy: 0.5, label)
        }
    }

    func testTheSavePanelSaysHowLargeTheFileGets() async throws {
        let image = try prepared(points: NSSize(width: 200, height: 120), scale: 2)
        let view = SaveOptionsView(image)
        await view.measuring?.value
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(try XCTUnwrap(image.encode()).count), countStyle: .file)
        XCTAssertEqual(view.result.stringValue, "400 × 240 px · \(bytes)")

        view.sizes.selectItem(at: view.sizes.numberOfItems - 1)
        _ = view.sizes.sendAction(view.sizes.action, to: view.sizes.target)
        XCTAssertEqual(view.widthField.stringValue, "400")
        type("150", in: view.widthField, of: view)
        await view.measuring?.value
        XCTAssertTrue(view.result.stringValue.hasPrefix("150 × 90 px · "), view.result.stringValue)
        type("nothing", in: view.widthField, of: view)
        XCTAssertEqual(try written(view.output).size, PictureSize(width: 150, height: 90), "as the line beside it says")
    }
}
