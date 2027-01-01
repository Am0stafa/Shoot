import PDFKit
import XCTest

/// A capture saved as a PDF: its own pixels on a page of its size, and the text in them to select,
/// but never what a censor covers.
@MainActor
final class PDFImageTests: XCTestCase {

    private func page(_ data: Data?) throws -> PDFPage {
        let document = try XCTUnwrap(data.flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(document.pageCount, 1)
        return try XCTUnwrap(document.page(at: 0))
    }

    /// The page as a printer or a viewer paints it, one pixel for every pixel of the picture.
    private func painted(_ page: PDFPage, width: Int, height: Int) throws -> PixelGrid {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let size = page.bounds(for: .mediaBox).size
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        context.interpolationQuality = .none
        context.drawPDFPage(try XCTUnwrap(page.pageRef))
        return try PixelGrid(try XCTUnwrap(context.makeImage()))
    }

    /// No two pixels beside each other are alike, so a lossy file would show.
    private func noise(_ width: Int, _ height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var state: UInt32 = 7
        for index in pixels.indices where index % 4 != 3 {
            state = state &* 1_664_525 &+ 1_013_904_223
            pixels[index] = UInt8(state >> 24)
        }
        return pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    private func prepared(_ image: CGImage, points: NSSize) throws -> ImageEncoder.PreparedImage {
        var prepared = try ImageEncoder.PreparedImage(NSImage(cgImage: image, size: points))
        prepared.format = .pdf
        return prepared
    }

    private let words = [
        PDFImage.Word(text: "Total", place: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.1)),
        PDFImage.Word(text: "amount", place: CGRect(x: 0.35, y: 0.7, width: 0.3, height: 0.1), endsLine: true),
        PDFImage.Word(text: "42,00", place: CGRect(x: 0.6, y: 0.3, width: 0.25, height: 0.15), endsLine: true),
    ]

    // MARK: - Page

    func testThePageIsAsLargeAsTheCaptureOnTheScreen() throws {
        try withDefaults(["downscaleRetina": nil]) {
            for (points, width, percent) in [(NSSize(width: 200, height: 150), 400, 100.0), (NSSize(width: 200, height: 150), 400, 50),
                                             (NSSize(width: 400, height: 300), 400, 100)] {
                var image = try prepared(Checkerboard.cgImage(width: width, height: width * 3 / 4), points: points)
                image.outputSize = image.size.scaled(toPercent: percent)
                XCTAssertEqual(try page(image.encode()).bounds(for: .mediaBox), NSRect(origin: .zero, size: points), "\(width) px, \(percent) %")
            }
        }
    }

    func testEveryPixelIsKept() throws {
        let picture = noise(120, 80)
        let grid = try painted(try page(try prepared(picture, points: NSSize(width: 60, height: 40)).encode(words: words)), width: 120, height: 80)
        XCTAssertEqual(grid.differences(from: try PixelGrid(picture), by: 0), 0, "nor does the text show")
    }

    func testWhatIsSeeThroughStaysSo() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        let file = try prepared(try XCTUnwrap(context.makeImage()), points: NSSize(width: 40, height: 40)).encode()
        let grid = try painted(try page(file), width: 40, height: 40)
        XCTAssertEqual([grid.rgba(10, 20), grid.rgba(30, 20)], [[255, 0, 0, 255], [0, 0, 0, 0]])
    }

    /// Some readers mix the colors of neighboring pixels without regard to their alpha, and black
    /// where nothing is seen became a dark line around it.
    func testNothingDarkIsHiddenWhereAPictureIsSeeThrough() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 30, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.4))
        context.fill(CGRect(x: 10, y: 0, width: 10, height: 10))
        let page = try page(try prepared(try XCTUnwrap(context.makeImage()), points: NSSize(width: 30, height: 10)).encode())
        let colors = try storedColors(page)
        XCTAssertEqual([5, 15, 25].map { Array(colors[$0 * 3..<$0 * 3 + 3]) }, [[255, 0, 0], [0, 0, 255], [255, 255, 255]])
        let grid = try painted(page, width: 30, height: 10)
        XCTAssertEqual([5, 15, 25].map { grid.rgba($0, 5)[3] }, [255, 102, 0])
    }

    /// The colors of the picture as the file has them, without their alpha.
    private func storedColors(_ page: PDFPage) throws -> [UInt8] {
        var resources: CGPDFDictionaryRef?, pictures: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        let dictionary = try XCTUnwrap(page.pageRef?.dictionary)
        XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &pictures))
        CGPDFDictionaryApplyBlock(try XCTUnwrap(pictures), { _, object, _ in !CGPDFObjectGetValue(object, .stream, &stream) }, nil)
        var format = CGPDFDataFormat.raw
        return [UInt8](try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data)
    }

    func testALongPictureFitsOnAPage() throws {
        let bounds = try page(PDFImage.data(Checkerboard.cgImage(width: 100, height: 28_800), dpi: 72)).bounds(for: .mediaBox)
        XCTAssertEqual(bounds.size, NSSize(width: 50, height: 14_400))
    }

    // MARK: - Text

    func testTheTextLiesWhereItIsInThePicture() throws {
        let page = try page(PDFImage.data(Checkerboard.cgImage(width: 400, height: 300), dpi: 144, words: words))
        XCTAssertEqual(page.string?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }, ["Total amount", "42,00"])
        for word in words {
            let place = word.place.applying(CGAffineTransform(scaleX: 200, y: 150))
            let selection = try XCTUnwrap(page.selection(for: place), word.text)
            XCTAssertEqual(selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), word.text)
            let bounds = selection.bounds(for: page)
            XCTAssertEqual(bounds.minX, place.minX, accuracy: 1.5, word.text)
            XCTAssertEqual(bounds.midY, place.midY, accuracy: place.height / 4, word.text)
            XCTAssertEqual(bounds.height, place.height, accuracy: place.height / 3, word.text)
        }
    }

    func testEveryScriptCanBeSelectedAndNothingOfItIsSeen() throws {
        let picture = noise(300, 200)
        let texts = ["Grüße", "你好世界", "سلام", "Привет", "🎉 done"]
        let words = texts.enumerated().map { index, text in
            PDFImage.Word(text: text, place: CGRect(x: 0.1, y: 0.8 - 0.15 * Double(index), width: 0.5, height: 0.1), endsLine: true)
        }
        let page = try page(PDFImage.data(picture, dpi: 72, words: words))
        for text in texts.dropLast() + ["done"] { XCTAssertTrue(page.string?.contains(text) == true, "\(text) in \(page.string ?? "nothing")") }
        XCTAssertEqual(try painted(page, width: 300, height: 200).differences(from: try PixelGrid(picture), by: 0), 0)
    }

    /// Letters of one width, on a line that is 0.1 high.
    private func line(_ text: String, x: CGFloat, y: CGFloat, hasBoxes: Bool = true) -> OCRTextObservation {
        OCRTextObservation(text: text, boundingBox: CGRect(x: x, y: y, width: 0.02 * CGFloat(text.count), height: 0.1)) { range in
            guard hasBoxes else { return nil }
            let start = text.distance(from: text.startIndex, to: range.lowerBound), length = text.distance(from: range.lowerBound, to: range.upperBound)
            return CGRect(x: x + 0.02 * CGFloat(start), y: y + 0.03, width: 0.02 * CGFloat(length), height: 0.05)
        }
    }

    func testAWordIsAsHighAsItsLine() {
        XCTAssertEqual(PDFImage.words(of: [line("Name:  Ann", x: 0.1, y: 0.5)], outside: []), [
            PDFImage.Word(text: "Name:", place: CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.1)),
            PDFImage.Word(text: "Ann", place: CGRect(x: 0.1 + 0.02 * 7, y: 0.5, width: 0.02 * 3, height: 0.1), endsLine: true),
        ])
        XCTAssertEqual(PDFImage.words(of: [line("Name: Ann", x: 0.1, y: 0.5, hasBoxes: false)], outside: []),
                       [PDFImage.Word(text: "Name: Ann", place: CGRect(x: 0.1, y: 0.5, width: 0.18, height: 0.1), endsLine: true)])
    }

    func testTextUnderACoverIsLeftOut() {
        let lines = [line("Code 493201 is yours", x: 0.1, y: 0.6), line("Thank you", x: 0.1, y: 0.4)]
        // Only a corner of the number.
        let cover = CGRect(x: 0.27, y: 0.69, width: 0.03, height: 0.2)
        let words = PDFImage.words(of: lines, outside: [cover])
        XCTAssertEqual(words.map(\.text), ["Code", "is", "yours", "Thank", "you"])
        XCTAssertEqual(words.map(\.endsLine), [false, false, true, false, true])
        // Where only the line's place is known, none of it is certain.
        XCTAssertEqual(PDFImage.words(of: [line("Code 493201", x: 0.1, y: 0.6, hasBoxes: false)], outside: [cover]), [])
        XCTAssertEqual(PDFImage.words(of: lines, outside: [CGRect(x: 0, y: 0, width: 1, height: 1)]), [])
    }

    // MARK: - Save panel

    private func choose(_ format: ImageEncoder.Format, in view: SaveOptionsView) {
        view.formats.selectItem(withTitle: format.displayName)
        _ = view.formats.sendAction(view.formats.action, to: view.formats.target)
    }

    func testThePanelAsksForTheChosenFormat() async throws {
        let picture = noise(100, 60)
        let view = SaveOptionsView(try ImageEncoder.PreparedImage(NSImage(cgImage: picture, size: NSSize(width: 50, height: 30))), faintCovers: [])
        XCTAssertEqual(view.formats.titleOfSelectedItem, ImageEncoder.format.displayName, "what Settings say")
        XCTAssertEqual(view.formats.itemTitles, ImageEncoder.availableFormats.map(\.displayName) + ["PDF"])
        XCTAssertFalse(ImageEncoder.availableFormats.contains(.pdf), "not for uploads and the clipboard")
        XCTAssertNil(view.reading)
        var asked: [ImageEncoder.Format] = []
        view.onFormat = { asked.append($0) }
        for format in [ImageEncoder.Format.jpeg, .pdf] {
            choose(format, in: view)
            XCTAssertEqual(view.output.format, format)
            await view.measuring?.value
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(try XCTUnwrap(view.output.encode()).count), countStyle: .file)
            XCTAssertEqual(view.result.stringValue, "100 × 60 px · \(bytes)")
        }
        XCTAssertEqual(asked, [.jpeg, .pdf])
        let reading = try XCTUnwrap(view.reading)
        XCTAssertFalse(reading.text.isCancelled)
        view.sizes.selectItem(withTitle: "50%")
        _ = view.sizes.sendAction(view.sizes.action, to: view.sizes.target)
        XCTAssertNotNil(view.reading)
        XCTAssertTrue(reading.text.isCancelled, "nobody needs the text of that size any more")
    }

    /// The text would come from anywhere on the picture.
    func testNoTextIsReadWhenNobodyKnowsWhatIsCovered() throws {
        let image = try ImageEncoder.PreparedImage(NSImage(cgImage: noise(100, 60), size: NSSize(width: 50, height: 30)))
        let view = SaveOptionsView(image)
        choose(.pdf, in: view)
        XCTAssertNil(view.reading)
        XCTAssertEqual(view.output.format, .pdf)
    }

    func testOnlyJPEGWarnsAboutTransparency() throws {
        let clear = ImageProbe.makeImage(width: 20, height: 20) { _ in }
        let view = SaveOptionsView(try ImageEncoder.PreparedImage(clear))
        for format in [ImageEncoder.Format.jpeg, .pdf, .jpeg, .png] {
            choose(format, in: view)
            XCTAssertEqual(view.notice.stringValue, format == .jpeg ? ImageEncoder.jpegTransparencyWarning : "", format.displayName)
            XCTAssertFalse(view.notice.isHidden, "nothing moves")
        }
        let opaque = SaveOptionsView(try ImageEncoder.PreparedImage(ImageProbe.solidImage(width: 20, height: 20)))
        choose(.jpeg, in: opaque)
        XCTAssertTrue(opaque.notice.isHidden)
    }

    func testItSaysWhichFormatIsTooSmallForThePicture() throws {
        try withDefaults(["imageFormat": "webp", "downscaleRetina": nil]) {
            let long = SaveOptionsView(try ImageEncoder.PreparedImage(ImageProbe.solidImage(width: 4, height: 20_000)))
            XCTAssertEqual(long.formats.titleOfSelectedItem, "PNG", "WebP can't hold it")
            XCTAssertEqual(long.notice.stringValue, "")
            XCTAssertFalse(long.notice.isHidden, "nothing moves")
            choose(.webp, in: long)
            XCTAssertTrue(long.notice.stringValue.contains("WebP") && long.notice.stringValue.contains("383"), long.notice.stringValue)
            long.layoutSubtreeIfNeeded()
            XCTAssertTrue(long.bounds.contains(long.notice.frame), "\(long.notice.frame) in \(long.bounds)")
            long.sizes.selectItem(withTitle: "50%")
            _ = long.sizes.sendAction(long.sizes.action, to: long.sizes.target)
            XCTAssertEqual(long.notice.stringValue, "", "half as long it fits")
            choose(.jpeg, in: long)
            XCTAssertEqual(long.notice.stringValue, "")

            let small = SaveOptionsView(try ImageEncoder.PreparedImage(ImageProbe.solidImage(width: 20, height: 20)))
            XCTAssertEqual(small.formats.titleOfSelectedItem, "WebP")
            XCTAssertTrue(small.notice.isHidden)
        }
    }

    /// How large the file gets is known a moment later, and JPEG says something below.
    func testNothingMovesInThePanel() async throws {
        let view = SaveOptionsView(try ImageEncoder.PreparedImage(ImageProbe.makeImage(width: 1800, height: 1120) { _ in }))
        func places() -> [NSRect] {
            view.layoutSubtreeIfNeeded()
            return [view.formats, view.sizes].map { $0.convert($0.bounds, to: view) }
        }
        let before = places()
        XCTAssertEqual(before[0].minX, before[1].minX)
        XCTAssertEqual(before[0].width, view.formats.fittingSize.width, accuracy: 1)
        await view.measuring?.value
        XCTAssertEqual(places(), before)
        for format in [ImageEncoder.Format.jpeg, .pdf, .png] {
            choose(format, in: view)
            XCTAssertEqual(places(), before, format.displayName)
            await view.measuring?.value
            XCTAssertEqual(places(), before, format.displayName)
            if format == .jpeg { XCTAssertTrue(view.bounds.contains(view.notice.frame), "\(view.notice.frame) in \(view.bounds)") }
        }
        view.sizes.selectItem(at: view.sizes.numberOfItems - 1)
        _ = view.sizes.sendAction(view.sizes.action, to: view.sizes.target)
        view.layoutSubtreeIfNeeded()
        let line = view.result.convert(view.result.bounds, to: view)
        XCTAssertTrue(view.bounds.contains(line), "\(line) in \(view.bounds)")
        XCTAssertGreaterThanOrEqual(line.width, view.result.fittingSize.width)
    }

    func testTheTextGoesIntoTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("capture.pdf"), image = try prepared(noise(100, 60), points: NSSize(width: 50, height: 30))
        let words = words
        defer { ImageSaveService.onNotice = nil }
        for isComplete in [true, false] {
            var notices: [String] = []
            ImageSaveService.onNotice = { notices.append($0) }
            let text = Task { PDFImage.Text(words: words, isComplete: isComplete) }
            let isSaved = await withCheckedContinuation { continuation in
                ImageSaveService.writePreparedImage(image, text: .init(text: text), to: file, chooseAvailableName: false) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(isSaved)
            XCTAssertTrue(try page(try Data(contentsOf: file)).string?.contains("Total amount") == true)
            XCTAssertEqual(notices.map { $0.contains("capture.pdf") }, isComplete ? [] : [true], "it says that some text is missing")
        }
    }

    func testAFileDoesNotWaitForSlowText() async {
        let text = PDFImage.Text(words: words)
        let slow = PDFImage.Reading(text: Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return text
        }, patience: 0.2)
        let started = Date()
        let late = await PDFImage.text(of: slow)
        XCTAssertEqual(late, PDFImage.Text(isComplete: false))
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        XCTAssertTrue(slow.text.isCancelled)
        let ready = await PDFImage.text(of: .init(text: Task { text }, patience: 30)), none = await PDFImage.text(of: nil)
        XCTAssertEqual(ready, text)
        XCTAssertEqual(none, PDFImage.Text(), "a picture has no text to miss")
    }
}
