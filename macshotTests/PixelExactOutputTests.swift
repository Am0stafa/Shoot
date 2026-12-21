import Cocoa
import XCTest

/// A screenshot's pixels must reach every output unchanged: the right
/// number of them, on the source's own grid, never resampled.
@MainActor
final class PixelExactOutputTests: XCTestCase {

    // MARK: - Pixel counts

    func testPixelCountRoundsAwayFloatNoise() {
        // 1 px at this Mac's fixture scale comes out as 0.99999999999999989.
        let scale: CGFloat = 64.0 / 1496.0
        XCTAssertEqual(OverlayView.pixelCount(1 / scale, scale: scale), 1)
        XCTAssertEqual(OverlayView.pixelCount(2 / scale, scale: scale), 2)
        XCTAssertEqual(OverlayView.pixelCount(97.68, scale: 407 / 97.68), 407)
        XCTAssertEqual(OverlayView.pixelCount(0, scale: 2), 0)
        XCTAssertEqual(OverlayView.pixelCount(.infinity, scale: 2), 0)
        XCTAssertEqual(OverlayView.pixelCount(.nan, scale: 2), 0)
        XCTAssertEqual(OverlayView.pixelCount(-3, scale: 2), 0)
    }

    /// The OCR test stretches a 64x48-px fixture over the main display. At
    /// this Mac's 1496-pt width a 30-pt selection is 1 px, computed as
    /// 0.99999999999999989, which truncation turned into no image at all.
    func testASelectionStillRendersWhereItsPixelSizeIsAlmostWhole() throws {
        let fixture = try XCTUnwrap(ImageProbe.quadrantImage(width: 64, height: 48)
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        for (width, expected) in [(1496, (2, 1)), (1728, (1, 1)), (1512, (2, 1))] {
            let view = OverlayView()
            view.frame = NSRect(x: 0, y: 0, width: width, height: 967)
            view.screenshotImage = NSImage(cgImage: fixture, size: NSSize(width: width, height: 967))
            view.applySelection(NSRect(x: 10, y: 10, width: 40, height: 30))
            let image = try XCTUnwrap(view.captureSelectedRegion(), "\(width) pt: the selection rendered nothing")
            let grid = try PixelGrid(image)
            XCTAssertEqual(grid.width, expected.0, "\(width) pt")
            XCTAssertEqual(grid.height, expected.1, "\(width) pt")
        }
    }

    /// Images in the editor can keep a dpi-derived point size, so the pixel
    /// scale is 300/72, 150/72… Truncating the size dropped the last column
    /// or row of some of them, and AppKit's screen-matched copy of the image
    /// halved others (404 px came out 194 px).
    func testEditorExportsKeepEveryPixelOfHighDpiImages() throws {
        let editor = EditorView()
        var damaged: [String] = []
        for dpi in [300.0, 150.0, 110.0] {
            let pointsPerPixel = 72 / dpi
            for pixels in stride(from: 401, through: 1_400, by: 3) {
                let size = NSSize(width: Double(pixels) * pointsPerPixel, height: 7 * pointsPerPixel)
                let source = Checkerboard.cgImage(width: pixels, height: 7)
                editor.frame = NSRect(origin: .zero, size: size)
                editor.screenshotImage = NSImage(cgImage: source, size: size)
                editor.applySelection(NSRect(origin: .zero, size: size))
                let label = "\(pixels)x7 px @ \(Int(dpi)) dpi"
                guard let image = editor.captureSelectedRegion() else { damaged.append("\(label): nothing"); continue }
                let grid = try PixelGrid(image)
                if grid.width != pixels || grid.height != 7 {
                    damaged.append("\(label) -> \(grid.width)x\(grid.height)")
                } else if !grid.isCheckerboard(originX: 0, originY: 0) {
                    damaged.append("\(label) resampled")
                }
            }
        }
        XCTAssertEqual(damaged, [], "every pixel must reach the export unchanged")
    }

    /// A checkerboard PNG at 300 dpi, opened the way Open… opens it (a bitmap
    /// rep whose point size comes from the dpi, not a wrapped CGImage).
    private func highDpiFile(pixels: Int, height: Int) throws -> NSImage {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, Checkerboard.cgImage(width: pixels, height: height),
                                   [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let file = try XCTUnwrap(NSImage(data: data as Data))
        XCTAssertLessThan(file.size.width, CGFloat(pixels) / 2, "the file's 300 dpi sets its point size")
        return file
    }

    private func makeEditor(showing image: NSImage) -> EditorView {
        let editor = EditorView()
        editor.frame = NSRect(origin: .zero, size: image.size)
        editor.screenshotImage = image
        editor.applySelection(NSRect(origin: .zero, size: image.size))
        return editor
    }

    func testEditorExportsKeepEveryPixelOfAHighDpiFile() throws {
        for pixels in [404, 407, 410, 1_001] {
            let editor = makeEditor(showing: try highDpiFile(pixels: pixels, height: 9))
            let grid = try PixelGrid(try XCTUnwrap(editor.captureSelectedRegion()))
            XCTAssertEqual(grid.width, pixels)
            XCTAssertEqual(grid.height, 9)
            try grid.assertCheckerboard(originX: 0, originY: 0)
        }
    }

    /// Copy, Save, uploads, projects and history all encode through
    /// HistoryImageSnapshot.Image, which used to take AppKit's screen-matched
    /// copy of the export: a 300 dpi file still came out about half as wide.
    func testCopiedSavedAndHistoryOutputsKeepEveryPixelOfAHighDpiFile() throws {
        try withDefaults(["downscaleRetina": false, "imageFormat": "png"]) {
            for pixels in [404, 1_001] {
                let editor = makeEditor(showing: try highDpiFile(pixels: pixels, height: 9))
                let export = try XCTUnwrap(editor.captureSelectedRegion())

                let prepared = try ImageEncoder.PreparedImage(export)
                let encoded = try PixelGrid(try prepared.pixelsForEncoding())
                XCTAssertEqual(encoded.width, pixels, "saved and uploaded pixels")
                try encoded.assertCheckerboard(originX: 0, originY: 0)

                let clipboard = ImageEncoder.clipboardRepresentations(for: prepared, includeConfiguredFormat: false)
                let png = try XCTUnwrap(clipboard.first { $0.type == .png }?.data)
                let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
                let copied = try PixelGrid(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
                XCTAssertEqual(copied.width, pixels, "copied pixels")
                XCTAssertEqual(copied.height, 9)
                try copied.assertCheckerboard(originX: 0, originY: 0)

                let history = try HistoryImageSnapshot(image: export, rawImage: nil, annotations: nil, editState: nil)
                XCTAssertEqual(history.composited.pixels.width, pixels, "history pixels")
            }
        }
    }

    /// A 404x60-pixel checkerboard at 300 dpi (96.96x14.4 pt), held the way
    /// the editor holds its image after any change such as a flip: a CGImage
    /// at a point size that is neither 1x nor 2x. AppKit's screen-matched
    /// copy of this kind of image is about half its size. (A file just
    /// opened is a bitmap rep, which AppKit hands back whole.)
    private func highDpiEditedImage() -> NSImage {
        NSImage(cgImage: Checkerboard.cgImage(width: 404, height: 60), size: NSSize(width: 96.96, height: 14.4))
    }

    /// Inverting such an image in the editor used to replace it, for good,
    /// with AppKit's smaller copy.
    func testInvertKeepsEveryPixelOfAHighDpiImage() throws {
        let editor = makeEditor(showing: highDpiEditedImage())
        editor.handleToolbarAction(.invertColors)
        let grid = try PixelGrid(try XCTUnwrap(editor.screenshotImage))
        XCTAssertEqual(grid.width, 404)
        XCTAssertEqual(grid.height, 60)
        try grid.assertCheckerboard(originX: 1, originY: 0)  // black and white swapped
    }

    /// Every output with an effect on is filtered first, and the filter used
    /// to start from AppKit's smaller copy, so the effect halved the export.
    func testEffectsKeepEveryPixelOfAHighDpiImage() throws {
        let image = highDpiEditedImage()
        var config = ImageEffectsConfig()
        config.saturation = 0  // black and white stay what they are
        let result = ImageEffects.apply(to: image, config: config)
        XCTAssertEqual(result.size, image.size)
        let grid = try PixelGrid(result)
        XCTAssertEqual(grid.width, 404)
        XCTAssertEqual(grid.height, 60)
        try grid.assertCheckerboard(originX: 0, originY: 0)
    }

    func testTheBackingBitmapIsTheImagesOwnPixels() throws {
        let source = Checkerboard.cgImage(width: 404, height: 7)
        let image = NSImage(cgImage: source, size: NSSize(width: 96.96, height: 1.68))
        XCTAssertTrue(image.backingCGImage === source, "not a copy re-rendered for the screen")

        let rep = try XCTUnwrap(NSBitmapImageRep(cgImage: source))
        rep.size = NSSize(width: 96.96, height: 1.68)
        let bitmapImage = NSImage(size: rep.size)
        bitmapImage.addRepresentation(rep)
        XCTAssertEqual(bitmapImage.backingCGImage?.width, 404)
    }

    /// Drawn on demand (a beautified capture) or vector (PDF): no pixels of
    /// their own, so they render exactly as AppKit renders them for the
    /// screen. Rendering at the point size instead would halve a Retina
    /// export with beautify on.
    func testImagesWithoutABitmapRenderAsBefore() throws {
        let drawn = NSImage(size: NSSize(width: 30, height: 20), flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 30, height: 20)
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdfData))
        let pdfContext = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        pdfContext.fill(box)
        pdfContext.endPDFPage()
        pdfContext.closePDF()
        let pdf = try XCTUnwrap(NSImage(data: pdfData as Data))
        XCTAssertTrue(pdf.representations.first is NSPDFImageRep)

        for (name, image) in [("drawn", drawn), ("pdf", pdf)] {
            let screen = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let backing = try XCTUnwrap(image.backingCGImage, name)
            XCTAssertEqual(backing.width, screen.width, name)
            XCTAssertEqual(backing.height, screen.height, name)
            XCTAssertEqual(try ImageEncoder.PreparedImage(image).image.pixels.width, screen.width, name)
        }
    }

    // MARK: - Overlay crop

    func testCopyIsAnExactCropAtAFractionalSelection() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(NSRect(x: 10.3, y: 7.7, width: 50.6, height: 40.2))
        let snapped = view.pixelSnappedSelectionRect

        for image in [view.captureSelectedRegion(), view.captureSelectedRegionRaw()] {
            let grid = try PixelGrid(try XCTUnwrap(image))
            XCTAssertEqual(grid.width, Int(snapped.width * 2))
            XCTAssertEqual(grid.height, Int(snapped.height * 2))
            try grid.assertCheckerboard(originX: Int(snapped.minX * 2), originY: Int((90 - snapped.maxY) * 2))
        }
    }

    /// A plain capture of most of the screen is a crop of the screenshot,
    /// with no compositing. A crop keeps its whole source alive, so a small
    /// selection (a pin, say) gets pixels of its own instead.
    func testPlainCapturesCropMostOfTheScreenAndCopySmallSelections() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        let source = try XCTUnwrap(view.screenshotImage?.backingCGImage)

        view.applySelection(NSRect(x: 10.3, y: 7.7, width: 100.6, height: 70.2))
        let large = try XCTUnwrap(view.captureSelectedRegion())
        XCTAssertEqual(try bitmap(of: large).bytesPerRow, source.bytesPerRow, "a crop shares the screenshot's rows")
        var snapped = view.pixelSnappedSelectionRect
        try PixelGrid(large).assertCheckerboard(originX: Int(snapped.minX * 2), originY: Int((90 - snapped.maxY) * 2))

        view.applySelection(NSRect(x: 10.3, y: 7.7, width: 30.6, height: 20.2))
        let small = try XCTUnwrap(view.captureSelectedRegion())
        let smallBitmap = try bitmap(of: small)
        XCTAssertEqual(smallBitmap.bytesPerRow, smallBitmap.width * 4, "a small selection owns its pixels")
        snapped = view.pixelSnappedSelectionRect
        try PixelGrid(small).assertCheckerboard(originX: Int(snapped.minX * 2), originY: Int((90 - snapped.maxY) * 2))
    }

    func testAnAnnotatedCaptureIsStillComposited() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(NSRect(x: 0, y: 0, width: 120, height: 90))
        view.annotations = [Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 10, y: 10),
                                       endPoint: NSPoint(x: 40, y: 40), color: .red, strokeWidth: 2)]

        let pixel = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion())).rgba(50, 120)  // (25, 30) pt
        XCTAssertGreaterThan(pixel[0], 200, "the annotation is drawn: \(pixel)")
        XCTAssertLessThan(pixel[1], 60, "the annotation is drawn: \(pixel)")
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegionRaw())).assertCheckerboard(originX: 0, originY: 0)
    }

    private func bitmap(of image: NSImage) throws -> CGImage {
        let rep = try XCTUnwrap(image.representations.first)
        return try XCTUnwrap(rep.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform()]))
    }

    // MARK: - Editor canvas growth

    /// An image pasted off the canvas edge grows the canvas. The growth used
    /// to be fractional: the old image moved by part of a pixel and every
    /// pixel of it was resampled.
    func testCanvasGrowthMovesTheImageByWholePixels() throws {
        let editor = EditorView()
        editor.frame = NSRect(x: 0, y: 0, width: 100, height: 80)
        editor.layoutEditorDocument(forImageSize: NSSize(width: 100, height: 80))
        editor.screenshotImage = NSImage(cgImage: Checkerboard.cgImage(width: 200, height: 160),
                                         size: NSSize(width: 100, height: 80))
        editor.applySelection(NSRect(x: 0, y: 0, width: 100, height: 80))
        let stamp = Annotation(tool: .stamp, startPoint: NSPoint(x: -10.3, y: 10),
                               endPoint: NSPoint(x: 39.7, y: 60), color: .clear, strokeWidth: 0)
        stamp.stampImage = ImageProbe.solidImage(width: 50, height: 50)
        editor.annotations = [stamp]

        editor.expandCanvasToFitAnnotations()

        let image = try XCTUnwrap(editor.screenshotImage)
        let grid = try PixelGrid(image)
        XCTAssertEqual(grid.width, 221, "10.3 pt is 20.6 px: the canvas grows by 21 whole pixels")
        XCTAssertEqual(grid.height, 160)
        XCTAssertEqual(image.size.width * 2, CGFloat(grid.width), "the canvas keeps its 2x pixel scale")
        XCTAssertEqual(editor.selectionRect.size, image.size)
        XCTAssertEqual(stamp.startPoint.x, 0.2, accuracy: 0.0001, "annotations move by the same whole pixels")
        try grid.assertCheckerboard(originX: -21, originY: 0, columns: 21..<221)
        XCTAssertEqual(grid.rgba(0, 0)[3], 0, "the new column is empty")
    }

    /// Screen captures are BGRA: alpha is the last byte of each pixel. The
    /// scan for the image's opaque area read the first byte (blue) instead,
    /// so adding a capture to one whose top was black or red shrank the
    /// canvas and cut that part of the screenshot away.
    func testCanvasGrowthKeepsDarkEdgesOfABGRACapture() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 30))   // bottom half white
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 30, width: 80, height: 30))  // top half black: blue 0
        let capture = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 40, height: 30))
        let editor = makeEditor(showing: capture)
        editor.annotations = [belowTheCanvas()]

        editor.expandCanvasToFitAnnotations()

        XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 40, height: 40), "the black top is kept")
        let grid = try PixelGrid(try XCTUnwrap(editor.screenshotImage))
        XCTAssertEqual(grid.rgba(10, 0), [0, 0, 0, 255], "the black top is still there")
    }

    /// A 10x10-pt image stamp just below the canvas, as Add Capture places it.
    private func belowTheCanvas() -> Annotation {
        let stamp = Annotation(tool: .stamp, startPoint: NSPoint(x: 0, y: -10), endPoint: NSPoint(x: 10, y: 0),
                               color: .clear, strokeWidth: 0)
        stamp.stampImage = ImageProbe.solidImage(width: 10, height: 10)
        return stamp
    }

    // MARK: - Editor crop

    private func dragCrop(in editor: EditorView, from start: NSPoint, to end: NSPoint) {
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        editor.currentTool = .crop
        editor.mouseDown(with: mouse(.leftMouseDown, start))
        editor.mouseDragged(with: mouse(.leftMouseDragged, end))
        editor.mouseUp(with: mouse(.leftMouseUp, end))
    }

    private let cropSettings: [String: Any?] = ["lastUsedTool": nil, "doubleClickToCopy": false]

    /// A crop drag ends between pixels. The crop keeps whole pixels, and the
    /// annotations used to move by the drag's fractional corner instead, up
    /// to a pixel off the content they were drawn on.
    func testACropKeepsWholePixelsAndTheAnnotationsOnThem() throws {
        try withDefaults(cropSettings) {
            let editor = makeEditor(showing: NSImage(cgImage: Checkerboard.cgImage(width: 240, height: 180),
                                                     size: NSSize(width: 120, height: 90)))
            let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 20.5, y: 30.5), endPoint: NSPoint(x: 50, y: 40),
                                   color: .red, strokeWidth: 3)
            editor.annotations = [arrow]

            dragCrop(in: editor, from: NSPoint(x: 10.3, y: 7.7), to: NSPoint(x: 60.9, y: 47.9))

            let image = try XCTUnwrap(editor.screenshotImage)
            let grid = try PixelGrid(image)
            XCTAssertEqual(grid.width, 101, "20.6 to 121.8 px: whole pixels 21 to 122")
            XCTAssertEqual(grid.height, 81, "84.2 to 164.6 px from the top: whole pixels 84 to 165")
            XCTAssertEqual(image.size, NSSize(width: 50.5, height: 40.5), "the crop keeps its 2x pixel scale")
            try grid.assertCheckerboard(originX: 21, originY: 84)
            XCTAssertEqual(arrow.startPoint, NSPoint(x: 10, y: 23), "moved by the whole pixels cropped away")
            XCTAssertEqual(arrow.endPoint, NSPoint(x: 39.5, y: 32.5))
        }
    }

    /// Cropping a 300 dpi image used to keep AppKit's smaller screen-matched
    /// copy of it, for good.
    func testACropKeepsEveryPixelOfAHighDpiImage() throws {
        try withDefaults(cropSettings) {
            let editor = makeEditor(showing: highDpiEditedImage())
            dragCrop(in: editor, from: NSPoint(x: 10, y: 2), to: NSPoint(x: 50, y: 12))
            let image = try XCTUnwrap(editor.screenshotImage)
            let grid = try PixelGrid(image)
            XCTAssertEqual(grid.width, 166, "10 to 50 pt at 300 dpi: pixels 42 to 208")
            XCTAssertEqual(grid.height, 42, "pixels 10 to 52 from the top")
            XCTAssertEqual(CGFloat(grid.width) / image.size.width, 404 / 96.96, accuracy: 1e-9, "still 300 dpi")
            try grid.assertCheckerboard(originX: 42, originY: 10)
        }
    }

    // MARK: - Files that aren't RGB

    /// A file in a gray or CMYK space, as Open… loads it: its left half
    /// black, its right half white.
    private func file(in space: CGColorSpace, type: String, width: Int = 40, height: Int = 30) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let cmyk = space.model == .cmyk
        let black: [CGFloat] = cmyk ? [0, 0, 0, 1, 1] : [0, 1]
        let white: [CGFloat] = cmyk ? [0, 0, 0, 0, 1] : [1, 1]
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: black)))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: white)))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try XCTUnwrap(NSImage(data: data as Data))
    }

    private func nonRGBFiles() throws -> [(name: String, file: NSImage)] {
        let gray = try file(in: try XCTUnwrap(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)), type: "public.png")
        let cmyk = try file(in: try XCTUnwrap(CGColorSpace(name: CGColorSpace.genericCMYK)), type: "public.tiff")
        XCTAssertEqual(gray.backingCGImage?.colorSpace?.model, .monochrome, "the fixture is gray")
        XCTAssertEqual(cmyk.backingCGImage?.colorSpace?.model, .cmyk, "the fixture is CMYK")
        return [("gray", gray), ("cmyk", cmyk)]
    }

    /// Core Graphics has no RGBA bitmap format in a gray or CMYK space, so
    /// contexts made in the file's own space were nil: once annotated, the
    /// editor exported nothing.
    func testAnnotatedGrayAndCmykFilesExport() throws {
        for (name, file) in try nonRGBFiles() {
            let editor = makeEditor(showing: file)
            editor.annotations = [Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 2, y: 2),
                                             endPoint: NSPoint(x: 8, y: 8), color: .red, strokeWidth: 2)]

            let export = try PixelGrid(try XCTUnwrap(editor.captureSelectedRegion(), "\(name): an annotated export"))
            XCTAssertEqual(export.width, 40, name)
            XCTAssertEqual(export.height, 30, name)
            let red = export.rgba(5, 25)  // (5, 5) pt
            XCTAssertGreaterThan(red[0], 200, "\(name): the annotation is drawn: \(red)")
            XCTAssertLessThan(red[1], 60, "\(name): the annotation is drawn: \(red)")
            let white = export.rgba(35, 15)
            XCTAssertGreaterThan(white[1], 200, "\(name): the file is drawn: \(white)")
        }
    }

    /// Flips did nothing on these files but leave an undo step (pushed
    /// before the context failed) that cleared redo.
    func testGrayAndCmykFilesFlip() throws {
        for (name, file) in try nonRGBFiles() {
            let editor = makeEditor(showing: file)
            let before = try PixelGrid(try XCTUnwrap(editor.screenshotImage))
            editor.flipImageHorizontally()
            XCTAssertEqual(editor.undoStack.count, 1, "\(name): the flip is one undo step")
            let flipped = try PixelGrid(try XCTUnwrap(editor.screenshotImage))
            XCTAssertEqual(flipped.width, 40, name)
            XCTAssertEqual(flipped.rgba(0, 0), before.rgba(39, 0), "\(name): flipped left to right")
            XCTAssertEqual(flipped.rgba(39, 0), before.rgba(0, 0), name)

            let vertical = makeEditor(showing: file)
            vertical.flipImageVertically()
            XCTAssertEqual(vertical.undoStack.count, 1, "\(name): the flip is one undo step")
            XCTAssertEqual(try PixelGrid(try XCTUnwrap(vertical.screenshotImage)).height, 30, name)
        }
    }

    /// An added capture placed below the canvas has to grow it. On these
    /// files the growth failed, and the capture stayed outside the export.
    func testGrayAndCmykFilesGrowForAnAddedCapture() throws {
        for (name, file) in try nonRGBFiles() {
            let editor = makeEditor(showing: file)
            editor.annotations = [belowTheCanvas()]
            editor.expandCanvasToFitAnnotations()
            XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 40, height: 40), "\(name): the canvas grew")
            let grid = try PixelGrid(try XCTUnwrap(editor.screenshotImage))
            XCTAssertEqual(grid.rgba(35, 5)[1], grid.rgba(35, 25)[1], "\(name): all of the white half is kept")
        }
    }

    // MARK: - Cross-screen selections

    func testAStitchedSelectionIsExactOnTheDisplayItStartedOn() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let left = CrossScreenStitch.Screen(frame: NSRect(x: 0, y: 0, width: 100, height: 80),
            image: NSImage(cgImage: Checkerboard.cgImage(width: 200, height: 160), size: NSSize(width: 100, height: 80)))
        let right = CrossScreenStitch.Screen(frame: NSRect(x: 100, y: 0, width: 100, height: 80),
            image: NSImage(cgImage: Checkerboard.cgImage(width: 200, height: 160), size: NSSize(width: 100, height: 80)))
        // A trackpad drag across both displays: between pixels on every edge.
        let selection = NSRect(x: 50.3, y: 10.7, width: 100.45, height: 40.2)

        let image = try XCTUnwrap(CrossScreenStitch.render(selection: selection, scale: 2, colorSpace: space,
                                                           screens: [left, right]))
        XCTAssertEqual(image.size, NSSize(width: 100.5, height: 40), "the selection snapped to the 2x grid")
        let grid = try PixelGrid(image)
        XCTAssertEqual(grid.width, 201)
        XCTAssertEqual(grid.height, 80)
        // Both 200-px checkerboards line up, so the whole result is one
        // checkerboard starting at the snapped selection's pixel (50.5, 50.5).
        try grid.assertCheckerboard(originX: 101, originY: 59)
    }

    func testAStitchedSelectionKeepsTheStartingDisplaysGridNextToA1xDisplay() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let retina = CrossScreenStitch.Screen(frame: NSRect(x: 0, y: 0, width: 100, height: 80),
            image: NSImage(cgImage: Checkerboard.cgImage(width: 200, height: 160), size: NSSize(width: 100, height: 80)))
        let external = CrossScreenStitch.Screen(frame: NSRect(x: 100, y: 0, width: 100, height: 80),
            image: NSImage(cgImage: Checkerboard.cgImage(width: 100, height: 80), size: NSSize(width: 100, height: 80)))
        let selection = NSRect(x: 60, y: 20, width: 80, height: 30)

        let image = try XCTUnwrap(CrossScreenStitch.render(selection: selection, scale: 2, colorSpace: space,
                                                           screens: [retina, external]))
        let grid = try PixelGrid(image)
        XCTAssertEqual(grid.width, 160)
        XCTAssertEqual(grid.height, 60)
        try grid.assertCheckerboard(originX: 120, originY: 60, columns: 0..<80)
    }

    func testAStitchOfNothingIsNil() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertNil(CrossScreenStitch.render(selection: NSRect(x: 0, y: 0, width: 0.2, height: 10), scale: 2,
                                              colorSpace: space, screens: []))
    }
}
