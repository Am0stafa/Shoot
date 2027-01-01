import Cocoa
import Vision
import XCTest

/// Vision reads next to nothing in a wide or long capture that it gets as a whole. So the text of its
/// PDF is read in overlapping pieces, and nothing of it may be there twice, missing or cut in two.
@MainActor
final class PDFTextTests: XCTestCase {

    /// Text on a page as Vision would find it: letters of one width, and what a piece cuts off is
    /// read as far as it can be seen.
    private struct Sheet {
        struct Line { let text: String, x: CGFloat, y: CGFloat, height: CGFloat, letter: CGFloat, isRightToLeft: Bool }
        let size: CGSize
        var lines: [Line] = []

        mutating func write(_ text: String, x: CGFloat, y: CGFloat, height: CGFloat = 16, letter: CGFloat = 7, isRightToLeft: Bool = false) {
            lines.append(Line(text: text, x: x, y: y, height: height, letter: letter, isRightToLeft: isRightToLeft))
        }

        /// `jitter`: how far the boxes of two readings can be apart, in points.
        func piece(_ rect: CGRect, jitter: CGFloat = 0) -> PDFImage.Piece {
            var random = SeededGenerator(seed: UInt64(rect.minX + 3 * rect.minY) + 1)
            func off() -> CGFloat { jitter == 0 ? 0 : CGFloat.random(in: -jitter...jitter, using: &random) }
            let found = lines.compactMap { line -> OCRTextObservation? in
                guard line.y >= rect.minY, line.y + line.height <= rect.maxY else { return nil }
                let letters = Array(line.text)
                func place(_ index: Int) -> CGFloat {
                    line.x + line.letter * CGFloat(line.isRightToLeft ? letters.count - 1 - index : index)
                }
                let seen = letters.indices.filter { place($0) >= rect.minX && place($0) + line.letter <= rect.maxX }
                guard let first = seen.first, let last = seen.last else { return nil }
                let text = String(letters[first...last]), dx = off(), dy = off(), taller = off()
                func box(_ indexes: ClosedRange<Int>) -> CGRect {
                    let edges = [place(indexes.lowerBound), place(indexes.upperBound)]
                    let box = CGRect(x: edges.min()! + dx, y: line.y + dy, width: edges.max()! - edges.min()! + line.letter, height: line.height + taller)
                    return CGRect(x: (box.minX - rect.minX) / rect.width, y: (box.minY - rect.minY) / rect.height,
                                  width: box.width / rect.width, height: box.height / rect.height)
                }
                return OCRTextObservation(text: text, boundingBox: box(first...last)) { range in
                    let start = text.distance(from: text.startIndex, to: range.lowerBound), end = text.distance(from: text.startIndex, to: range.upperBound)
                    return start < end ? box(first + start...first + end - 1) : nil
                }
            }
            return PDFImage.Piece(rect: rect, lines: found)
        }

        func pieces(jitter: CGFloat = 0) -> [PDFImage.Piece] {
            AutoRedactor.Region.pieces(width: Int(size.width), height: Int(size.height), scale: 1).map {
                piece(CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height)
                    .intersection(CGRect(origin: .zero, size: size)), jitter: jitter)
            }
        }
    }

    /// What a reader finds in the file, line by line.
    private func grouped(_ words: [PDFImage.Word]) -> [[PDFImage.Word]] {
        words.reduce(into: [[]]) { lines, word in
            lines[lines.count - 1].append(word)
            if word.endsLine { lines.append([]) }
        }.filter { !$0.isEmpty }
    }

    private func lines(_ words: [PDFImage.Word]) -> [String] {
        XCTAssertNotEqual(words.last?.endsLine, false, "the last line has no end")
        return grouped(words).map { $0.map(\.text).joined(separator: " ") }
    }

    private func words(_ sheet: Sheet, jitter: CGFloat = 0, outside covers: [CGRect] = []) -> [PDFImage.Word] {
        PDFImage.words(in: sheet.pieces(jitter: jitter), of: sheet.size, outside: covers)
    }

    /// 1,728 points wide, as a MacBook's whole display, and four times as long as a piece.
    private func fullPage() -> Sheet {
        var sheet = Sheet(size: CGSize(width: 1728, height: 4000)), number = 0
        for y in stride(from: 3970, through: 12, by: -22) {
            number += 1
            // From one edge to the other, and two columns with a gap at every place.
            if number % 2 == 0 {
                let words = (0..<60).map { "w\(number)x\($0)" }
                let count = words.indices.first { words[...$0].joined(separator: " ").count > 235 } ?? 60
                sheet.write(words[..<count].joined(separator: " "), x: 12, y: CGFloat(y))
            } else {
                let gap = CGFloat(200 + 37 * number % 1200)
                sheet.write("left\(number) ends here", x: gap - 160, y: CGFloat(y))
                sheet.write("right\(number) begins", x: gap + 80, y: CGFloat(y))
            }
        }
        return sheet
    }

    func testEveryWordIsThereOnceAndLinesGoOnAcrossTheSeams() {
        let sheet = fullPage()
        XCTAssertGreaterThan(sheet.pieces().count, 6)
        for jitter in [0, 1.5] as [CGFloat] {
            let words = words(sheet, jitter: jitter)
            XCTAssertEqual(lines(words).sorted(), sheet.lines.map(\.text).sorted(), "jitter \(jitter)")
            for line in grouped(words) {
                XCTAssertEqual(Set(line.map { [$0.place.minY, $0.place.height] }).count, 1, "one height for all of \(line[0].text)…")
            }
        }
        // Whole lines come from the top to the bottom.
        let long = lines(words(sheet)).filter { $0.hasPrefix("w") }
        XCTAssertEqual(long, sheet.lines.map(\.text).filter { $0.hasPrefix("w") })
    }

    func testAWordIsWhereItIsInThePicture() throws {
        let sheet = fullPage(), words = words(sheet)
        for line in sheet.lines where line.text.hasPrefix("w") {
            var start = 0
            for name in line.text.split(separator: " ") {
                let word = try XCTUnwrap(words.first { $0.text == name }, String(name))
                let place = CGRect(x: line.x + line.letter * CGFloat(start), y: line.y, width: line.letter * CGFloat(name.count), height: line.height)
                let read = word.place.applying(CGAffineTransform(scaleX: sheet.size.width, y: sheet.size.height))
                XCTAssertEqual(read.insetBy(dx: -0.01, dy: -0.01).contains(place), true, "\(name): \(read), \(place)")
                XCTAssertEqual(read.width + read.height, place.width + place.height, accuracy: 0.01, String(name))
                start += name.count + 1
            }
        }
    }

    /// No piece holds the whole of one: Chinese has no spaces, and an address can be long.
    func testAWordLongerThanTheOverlapIsWholeAgain() {
        var sheet = Sheet(size: CGSize(width: 1728, height: 900))
        let characters = Array("天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏")
        let chinese = String((0..<110).map { characters[$0 % characters.count] })
        let link = "https://example.com/" + (0..<60).map { "part\($0)" }.joined(separator: "/")
        sheet.write(chinese, x: 20, y: 700, height: 18, letter: 15)
        sheet.write("see " + link.prefix(200) + " there", x: 100, y: 500)
        sheet.write("short 你好 words", x: 850, y: 300, letter: 15)
        for jitter in [0, 1] as [CGFloat] {
            XCTAssertEqual(lines(words(sheet, jitter: jitter)), [chinese, "see " + link.prefix(200) + " there", "short 你好 words"], "jitter \(jitter)")
        }
    }

    func testRightToLeftLinesKeepTheirOrder() {
        var sheet = Sheet(size: CGSize(width: 1728, height: 900))
        let text = (0..<24).map { "מילה\($0)" }.joined(separator: " ")
        sheet.write(text, x: 60, y: 400, letter: 8, isRightToLeft: true)
        XCTAssertEqual(lines(words(sheet)), [text])
    }

    func testTextUnderACoverIsLeftOutInEveryPiece() {
        var sheet = Sheet(size: CGSize(width: 1728, height: 900))
        sheet.write("the code 493201 is yours and nobody else may see it", x: 700, y: 400)
        // The number is in both pieces.
        let cover = CGRect(x: 770, y: 398, width: 30, height: 20).applying(CGAffineTransform(scaleX: 1 / 1728, y: 1 / 900))
        XCTAssertEqual(lines(words(sheet, outside: [cover])), ["the code is yours and nobody else may see it"])
    }

    // MARK: - Reading

    private nonisolated final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var widths: [Int] = []
        let roughFrom: Int
        init(roughFrom: Int = .max) { self.roughFrom = roughFrom }

        var asked: [Int] { lock.withLock { widths } }
        var read: AutoRedactor.TextReader {
            { [self] image, _, completion in
                let number = lock.withLock { widths.append(image.width); return widths.count }
                let line = OCRTextObservation(text: "piece\(number)", boundingBox: CGRect(x: 0.45, y: 0.5, width: 0.05, height: 0.02))
                completion(.success(OCRReading(lines: [line], isAccurate: number < roughFrom)))
            }
        }
    }

    private func picture(width: Int, height: Int, scale: CGFloat) throws -> ImageEncoder.PreparedImage {
        let image = ImageProbe.solidImage(width: width, height: height, color: .white)
        image.size = NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        return try ImageEncoder.PreparedImage(image)
    }

    func testAPictureIsReadInThePiecesVisionCanRead() async throws {
        let small = Reader(), wide = Reader(), half = Reader()
        var text = await PDFImage.read(try picture(width: 2000, height: 1200, scale: 2), outside: [], with: small.read).text.value
        XCTAssertEqual(small.asked, [2000], "as a whole")
        XCTAssertEqual(text.words.map(\.text), ["piece1"])

        var large = try picture(width: 5120, height: 2880, scale: 2)
        let reading = PDFImage.read(large, outside: [], with: wide.read)
        text = await reading.text.value
        XCTAssertTrue(text.isComplete)
        XCTAssertGreaterThan(wide.asked.count, 4)
        XCTAssertEqual(Set(wide.asked), [2048])
        XCTAssertEqual(text.words.count, wide.asked.count)
        XCTAssertEqual(reading.patience, 5 + 3 * Double(wide.asked.count - 1), "more to read takes longer")

        // Saved at half the size, its letters are half as large too.
        large.outputSize = large.size.scaled(toPercent: 50)
        _ = await PDFImage.read(large, outside: [], with: half.read).text.value
        XCTAssertEqual(Set(half.asked), [1024])
    }

    /// What only the fast model read is no text for a file, and it says that something is missing.
    func testWhatWasReadBeforeTheModelGaveUpIsKept() async throws {
        let reader = Reader(roughFrom: 3), picture = try picture(width: 5120, height: 2880, scale: 2)
        let text = await PDFImage.read(picture, outside: [], with: reader.read).text.value
        XCTAssertEqual(text.words.map(\.text), ["piece1", "piece2"])
        XCTAssertFalse(text.isComplete)
        XCTAssertEqual(reader.asked.count, 3, "the others aren't tried")
    }

    /// The whole way with macOS's own model: small text all over a MacBook's display.
    func testTheSmallTextOfAWholeDisplayIsInTheFile() async throws {
        let size = NSSize(width: 1728, height: 1000), font = NSFont.systemFont(ofSize: 11)
        var expected: [[String]] = []
        let image = ImageProbe.makeImage(width: 3456, height: 2000) { context in
            context.scaleBy(x: 2, y: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor.white.setFill()
            NSRect(origin: .zero, size: size).fill()
            let words = ["window", "folder", "garden", "yellow", "number", "silver", "winter", "bridge", "planet", "market"]
            for row in 0..<30 {
                let line = (0..<34).map { words[($0 * 7 + row * 3) % words.count] }
                expected.append(line)
                line.joined(separator: " ").draw(at: NSPoint(x: 20, y: 970 - 32 * CGFloat(row)), withAttributes: [.font: font, .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        image.size = size
        let reading = PDFImage.read(try ImageEncoder.PreparedImage(image), outside: []) { image, _, completion in
            _ = VisionOCR.startTextRecognition(cgImage: image, recognitionLevel: .accurate) { result in
                AccurateTextModel.note(result)
                completion(result.map { OCRReading(lines: $0, isAccurate: true) })
            }
        }
        let text = await reading.text.value
        guard text.isComplete else { return try AccurateTextModel.reportFailure("Reading the page") }
        XCTAssertEqual(grouped(text.words).count, 30, "every line is one")
        // The model takes a letter for another one now and then, or two words for one.
        let differences = text.words.map(\.text).difference(from: Array(expected.joined()))
        XCTAssertLessThan(differences.count, 60, "of 1,020 words: \(differences)")
    }
}
