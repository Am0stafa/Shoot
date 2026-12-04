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

    /// The same through a file, as Open… loads it (a bitmap rep, not a
    /// wrapped CGImage).
    func testEditorExportsKeepEveryPixelOfAHighDpiFile() throws {
        let editor = EditorView()
        for pixels in [404, 407, 410, 1_001] {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, Checkerboard.cgImage(width: pixels, height: 9),
                                       [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let file = try XCTUnwrap(NSImage(data: data as Data))
            XCTAssertLessThan(file.size.width, CGFloat(pixels) / 2, "the file's 300 dpi sets its point size")

            editor.frame = NSRect(origin: .zero, size: file.size)
            editor.screenshotImage = file
            editor.applySelection(NSRect(origin: .zero, size: file.size))
            let grid = try PixelGrid(try XCTUnwrap(editor.captureSelectedRegion()))
            XCTAssertEqual(grid.width, pixels)
            XCTAssertEqual(grid.height, 9)
            try grid.assertCheckerboard(originX: 0, originY: 0)
        }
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

        // Drawn on demand: no pixels of its own, so it renders as before.
        let drawn = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }
        XCTAssertNotNil(drawn.backingCGImage)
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

// MARK: - Fixtures

/// A 1-px black and white checkerboard. Any resampling turns some of it
/// gray, and a shift by an odd number of pixels swaps every pixel.
enum Checkerboard {
    /// Pixel (x, y), counted from the top-left, is black when x + y is even.
    static func isBlack(x: Int, y: Int) -> Bool { (x + y) % 2 == 0 }

    static func cgImage(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where isBlack(x: x, y: y) {
                let i = (y * width + x) * 4
                bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// An overlay whose full-screen screenshot is a checkerboard at `scale`.
    @MainActor
    static func overlay(points size: NSSize, scale: Int) -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = NSImage(cgImage: cgImage(width: Int(size.width) * scale,
                                                        height: Int(size.height) * scale), size: size)
        return view
    }
}

/// The exact pixels of an image the app rendered.
struct PixelGrid {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// Reads the bitmap itself: asking the NSImage for a CGImage with no
    /// hints lets AppKit re-render it for the main screen's scale.
    init(_ image: NSImage) throws {
        let rep = try XCTUnwrap(image.representations.first)
        let cgImage = try XCTUnwrap((rep as? NSBitmapImageRep)?.cgImage
            ?? rep.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform()]))
        try self.init(cgImage)
    }

    init(_ cgImage: CGImage) throws {
        width = cgImage.width
        height = cgImage.height
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data)
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                          count: width * height * 4))
    }

    /// RGBA of the pixel `x` from the left and `y` from the top.
    func rgba(_ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * width + x) * 4
        return Array(bytes[i..<i + 4])
    }

    /// Every pixel in `columns` is the checkerboard pixel at
    /// (originX + x, originY + y): pure black or white, never shifted.
    func assertCheckerboard(originX: Int, originY: Int, columns: Range<Int>? = nil,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let mismatch = firstCheckerboardMismatch(originX: originX, originY: originY, columns: columns)
        XCTAssertNil(mismatch, "resampled or shifted pixels", file: file, line: line)
    }

    func isCheckerboard(originX: Int, originY: Int) -> Bool {
        firstCheckerboardMismatch(originX: originX, originY: originY, columns: nil) == nil
    }

    private func firstCheckerboardMismatch(originX: Int, originY: Int, columns: Range<Int>?) -> String? {
        for y in 0..<height {
            for x in columns ?? 0..<width {
                let expected: UInt8 = Checkerboard.isBlack(x: originX + x, y: originY + y) ? 0 : 255
                let pixel = rgba(x, y)
                if pixel != [expected, expected, expected, 255] {
                    return "(\(x), \(y)) is \(pixel), expected \(expected)"
                }
            }
        }
        return nil
    }
}
