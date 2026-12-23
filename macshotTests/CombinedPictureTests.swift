import Cocoa
import XCTest

/// Several captures in one picture: every pixel of them is in it, where it belongs, and what
/// was covered in them stays covered.
@MainActor
final class CombinedPictureTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-combine-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func part(_ width: Int, _ height: Int, density: CGFloat = 1) -> CombinedPicture.Part {
        CombinedPicture.Part(size: PictureSize(width: width, height: height), density: density)
    }

    private func layout(_ parts: [CombinedPicture.Part], _ change: (inout CombinedPicture) -> Void = { _ in }) throws -> CombinedPicture.Layout {
        var picture = CombinedPicture()
        change(&picture)
        return try XCTUnwrap(picture.layout(of: parts))
    }

    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: - Layout

    func testWhereTheCapturesGo() throws {
        let parts = [part(100, 50), part(60, 80), part(40, 30)]
        let row = try layout(parts) { $0.spacing = 10 }
        XCTAssertEqual(row.size, PictureSize(width: 220, height: 80))
        XCTAssertEqual(row.places, [CGRect(x: 0, y: 30, width: 100, height: 50), CGRect(x: 110, y: 0, width: 60, height: 80),
                                    CGRect(x: 180, y: 50, width: 40, height: 30)])
        let column = try layout(parts) { $0.spacing = 10; $0.arrangement = .stacked }
        XCTAssertEqual(column.size, PictureSize(width: 100, height: 180))
        XCTAssertEqual(column.places, [CGRect(x: 0, y: 130, width: 100, height: 50), CGRect(x: 0, y: 40, width: 60, height: 80),
                                       CGRect(x: 0, y: 0, width: 40, height: 30)])
        let grid = try layout(parts) { $0.spacing = 10; $0.arrangement = .grid; $0.margin = 5 }
        XCTAssertEqual(grid.size, PictureSize(width: 180, height: 130))
        XCTAssertEqual(grid.places, [CGRect(x: 5, y: 75, width: 100, height: 50), CGRect(x: 115, y: 45, width: 60, height: 80),
                                     CGRect(x: 5, y: 5, width: 40, height: 30)])
        XCTAssertNil(CombinedPicture().layout(of: []))
    }

    func testAGridIsAsWideAsItIsHigh() throws {
        for (count, columns, rows) in [(1, 1, 1), (2, 2, 1), (4, 2, 2), (5, 3, 2), (9, 3, 3), (10, 4, 3)] {
            let grid = try layout(Array(repeating: part(10, 10), count: count)) { $0.spacing = 0; $0.arrangement = .grid }
            XCTAssertEqual(grid.size, PictureSize(width: columns * 10, height: rows * 10), "\(count) captures")
        }
    }

    /// A window on a 1x display and the same one on a Retina display are the same size.
    func testSizesAreTheOnesOnTheScreen() throws {
        let both = try layout([part(300, 200), part(600, 400, density: 2)]) { $0.spacing = 20 }
        XCTAssertEqual(both.density, 2)
        XCTAssertEqual(both.places.map(\.size), [CGSize(width: 600, height: 400), CGSize(width: 600, height: 400)])
        XCTAssertEqual(both.pointSize, CGSize(width: 620, height: 200))
    }

    func testMatchingSizesMakesTheLargerOnesSmaller() throws {
        let parts = [part(400, 200), part(300, 100), part(100, 300)]
        XCTAssertEqual(try layout(parts) { $0.matchesSizes = true }.places.map(\.size),
                       [CGSize(width: 200, height: 100), CGSize(width: 300, height: 100), CGSize(width: 33, height: 100)])
        for arrangement in [CombinedPicture.Arrangement.stacked, .grid] {
            XCTAssertEqual(try layout(parts) { $0.matchesSizes = true; $0.arrangement = arrangement }.places.map(\.size),
                           [CGSize(width: 100, height: 50), CGSize(width: 100, height: 33), CGSize(width: 100, height: 300)])
        }
    }

    func testAPictureThatIsTooLargeIsKnownBeforeItIsMade() throws {
        let limit = SavedCaptureValidation.maximumImagePixels
        let exact = try layout([part(limit / 1024 / 2, 1024), part(limit / 1024 / 2, 1024)]) { $0.spacing = 0 }
        XCTAssertTrue(exact.isSavable())
        XCTAssertFalse(exact.isSavable(margin: 1), "with a background around it")
        XCTAssertFalse(try layout([part(limit / 1024 / 2, 1024), part(limit / 1024 / 2, 1024)]).isSavable(), "with a gap")
        // The one with fewer pixels per point is enlarged, and that counts.
        XCTAssertFalse(try layout([part(limit / 1024 / 2, 1024), part(10, 10, density: 2)]).isSavable())
    }

    func testAPreviewHasTheSameShape() throws {
        let full = try layout([part(3000, 2000, density: 2), part(1000, 1000, density: 2)]) { $0.spacing = 100 }
        let small = full.reduced(to: 420)
        XCTAssertEqual(small.size, PictureSize(width: 420, height: 200))
        XCTAssertEqual(small.places, [CGRect(x: 0, y: 0, width: 300, height: 200), CGRect(x: 320, y: 100, width: 100, height: 100)])
        XCTAssertEqual(small.pointSize, full.pointSize)
        XCTAssertEqual(full.reduced(to: 5000), full)
    }

    // MARK: - Pixels

    func testEveryPixelIsInThePicture() throws {
        let pictures = [Checkerboard.cgImage(width: 31, height: 17), Checkerboard.cgImage(width: 40, height: 24)]
        let places = try layout([part(31, 17, density: 2), part(40, 24, density: 2)]) { $0.spacing = 4; $0.margin = 3 }
        for color in [nil, red] {
            let grid = try PixelGrid(try XCTUnwrap(CombinedPicture.render(places, color: color, in: space) { pictures[$0] }))
            XCTAssertEqual([grid.width, grid.height], [31 + 40 + 8 + 12, 24 + 12])
            var wrong = 0
            for y in 0..<grid.height {
                for x in 0..<grid.width {
                    let expected: [UInt8]
                    if (6..<37).contains(x), (6..<23).contains(y) {
                        expected = Checkerboard.isBlack(x: x - 6, y: y - 6) ? [0, 0, 0, 255] : [255, 255, 255, 255]
                    } else if (45..<85).contains(x), (6..<30).contains(y) {
                        expected = Checkerboard.isBlack(x: x - 45, y: y - 6) ? [0, 0, 0, 255] : [255, 255, 255, 255]
                    } else {
                        expected = color == nil ? [0, 0, 0, 0] : [255, 0, 0, 255]
                    }
                    if grid.rgba(x, y) != expected { wrong += 1 }
                }
            }
            XCTAssertEqual(wrong, 0, color == nil ? "see-through" : "red")
        }
    }

    /// Beside a Retina capture every pixel of a 1x display becomes four, and stays sharp.
    func testPixelsOfASimplerDisplayStaySharp() throws {
        let retina = ImageProbe.solidImage(width: 20, height: 20, color: red).backingCGImage
        let pictures = [Checkerboard.cgImage(width: 9, height: 7), try XCTUnwrap(retina)]
        let grid = try PixelGrid(try XCTUnwrap(CombinedPicture.render(
            try layout([part(9, 7), part(20, 20, density: 2)]) { $0.spacing = 0 }, in: space) { pictures[$0] }))
        for y in 0..<14 {
            for x in 0..<18 {
                XCTAssertEqual(grid.rgba(x, y)[0], Checkerboard.isBlack(x: x / 2, y: y / 2) ? 0 : 255, "(\(x), \(y))")
            }
        }
    }

    func testRoundCornersAreCutOff() throws {
        let picture = try XCTUnwrap(ImageProbe.solidImage(width: 100, height: 80, color: red).backingCGImage)
        let grid = try PixelGrid(try XCTUnwrap(CombinedPicture.render(
            try layout([part(100, 80, density: 2)]), cornerRadius: 10, in: space) { _ in picture }))
        for (x, y) in [(0, 0), (99, 0), (0, 79), (99, 79), (4, 4)] { XCTAssertEqual(grid.rgba(x, y), [0, 0, 0, 0], "(\(x), \(y))") }
        for (x, y) in [(50, 0), (0, 40), (8, 8), (50, 40)] { XCTAssertEqual(grid.rgba(x, y), [255, 0, 0, 255], "(\(x), \(y))") }
    }

    func testAMissingCaptureIsNotLeftOut() throws {
        let picture = Checkerboard.cgImage(width: 10, height: 10)
        XCTAssertNil(CombinedPicture.render(try layout([part(10, 10), part(10, 10)]), in: space) { $0 == 0 ? picture : nil })
    }

    func testTheColorsOfAWideDisplayAreKept() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), copy = try XCTUnwrap(p3.copyICCData().flatMap(CGColorSpace.init(iccData:)))
        XCTAssertEqual(CombinedPicture.commonSpace(of: [space, space]).name, CGColorSpace.sRGB)
        XCTAssertTrue(CFEqual(CombinedPicture.commonSpace(of: [copy, copy]), copy), "no conversion where none is needed")
        XCTAssertEqual(CombinedPicture.commonSpace(of: [space, p3]).name, CGColorSpace.displayP3)
        XCTAssertEqual(CombinedPicture.commonSpace(of: [CGColorSpace(name: CGColorSpace.genericRGBLinear)!, space]).name, CGColorSpace.sRGB)
    }

    // MARK: - Captures

    private func file(_ image: CGImage, dpi: Double?, named name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        let properties = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testTheSizeOfACaptureComesFromItsResolution() throws {
        let image = Checkerboard.cgImage(width: 80, height: 60)
        for (dpi, density) in [(144, 2), (72, 1), (108, 1.5), (nil, 1), (300, 2), (36, 1)] as [(Double?, CGFloat)] {
            let capture = try XCTUnwrap(CombinableCapture(file: try file(image, dpi: dpi, named: "capture.png")))
            XCTAssertEqual(capture.part.size, PictureSize(width: 80, height: 60))
            XCTAssertEqual(capture.part.density, density, accuracy: 0.01, "\(String(describing: dpi)) dpi")
        }
        let editors = try XCTUnwrap(CombinableCapture(image: NSImage(cgImage: image, size: NSSize(width: 40, height: 30))))
        XCTAssertEqual(editors.part, CombinedPicture.Part(size: PictureSize(width: 80, height: 60), density: 2))
        for preview in [editors.preview(20), try CombinableCapture(file: file(image, dpi: 144, named: "capture.png"))?.preview(20)] {
            XCTAssertEqual(preview.map { [$0.width, $0.height] }, [20, 15])
        }
    }

    /// The history can drop its oldest captures while the window with them is open.
    func testADeletedFileIsStillThere() throws {
        let url = try file(Checkerboard.cgImage(width: 80, height: 60), dpi: 144, named: "capture.png")
        let capture = try XCTUnwrap(CombinableCapture(file: url))
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(try PixelGrid(try XCTUnwrap(capture.pixels())).isCheckerboard(originX: 0, originY: 0))
    }

    func testADamagedFileIsNoCapture() throws {
        let url = directory.appendingPathComponent("damaged.png")
        try Data("not a picture".utf8).write(to: url)
        XCTAssertNil(CombinableCapture(file: url))
        XCTAssertNil(CombinableCapture(file: directory.appendingPathComponent("missing.png")))
    }

    /// Also when the history keeps the original for later edits.
    func testWhatIsCoveredStaysCovered() async throws {
        let secret = NSRect(x: 10, y: 10, width: 30, height: 20)
        let cover = Annotation(tool: .filledRectangle, startPoint: secret.origin, endPoint: NSPoint(x: secret.maxX, y: secret.maxY),
                               color: .black, strokeWidth: 0)
        let raw = ImageProbe.solidImage(width: 60, height: 40, color: red)
        let history = ScreenshotHistory(directory: directory)
        let covered = try XCTUnwrap(AnnotationCompositor.render([cover], over: raw))
        withDefaults(["historySize": 10, "historyUnlimited": false, RedactedCapturePolicy.keepsEditableKey: true]) {
            _ = history.add(image: covered, rawImage: raw, annotations: [cover])
        }
        await history.waitUntilIdle()
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertTrue(entry.hasAnnotations, "the original is there")

        let capture = try XCTUnwrap(CombineWindowController.captures([entry], in: history).first)
        for picture in [capture.pixels(), capture.preview(60)] {
            let grid = try PixelGrid(try XCTUnwrap(picture))
            XCTAssertEqual(grid.rgba(25, 20), [0, 0, 0, 255])
            XCTAssertEqual(grid.rgba(50, 35), [255, 0, 0, 255])
        }
    }
}
