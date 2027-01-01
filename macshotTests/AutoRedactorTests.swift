import Cocoa
import Vision
import XCTest

/// What automatic redaction does with what Vision reports: where the covers go,
/// how large captures are read, and that a failed search never passes for clean.
@MainActor
final class AutoRedactorTests: XCTestCase {

    /// Answers in place of Vision and records what it was asked to read.
    private nonisolated final class Reader: @unchecked Sendable {
        struct Request { let width: Int, height: Int, options: AutoRedactor.ReadingOptions }
        private let lock = NSLock()
        nonisolated(unsafe) private var requests: [Request] = []
        /// The readings that only the fast model could do.
        private let rough: Set<Int>
        private let answer: @Sendable (_ number: Int, CGImage) -> ([OCRTextObservation], Error?)

        init(rough: Set<Int> = [],
             _ answer: @escaping @Sendable (_ number: Int, CGImage) -> ([OCRTextObservation], Error?)) {
            self.rough = rough
            self.answer = answer
        }

        var asked: [Request] { lock.withLock { requests } }

        var read: AutoRedactor.TextReader {
            { [self] image, options, completion in
                let number = lock.withLock {
                    requests.append(Request(width: image.width, height: image.height, options: options))
                    return requests.count
                }
                let (lines, error) = answer(number, image)
                completion(error.map { .failure($0) } ?? .success(OCRReading(lines: lines, isAccurate: !rough.contains(number))))
            }
        }
    }

    private nonisolated static func line(_ text: String, _ box: CGRect,
                                         characters: @escaping (Range<String.Index>) -> CGRect?) -> OCRTextObservation {
        OCRTextObservation(text: text, boundingBox: box, substringBounds: characters)
    }

    /// A line whose characters are all as wide as each other.
    private nonisolated static func line(_ text: String, _ box: CGRect) -> OCRTextObservation {
        line(text, box) { range in
            let first = CGFloat(text.distance(from: text.startIndex, to: range.lowerBound))
            let width = box.width / CGFloat(text.count)
            return CGRect(x: box.minX + first * width, y: box.minY,
                          width: CGFloat(text[range].count) * width, height: box.height)
        }
    }

    private func request(_ subject: AutoRedactor.Subject = .sensitiveText, image: NSImage, bounds: NSRect, area: NSRect? = nil,
                         cover: CensorMode = .solid) -> AutoRedactor.Request {
        .init(subject: subject, image: image, imageBounds: bounds, area: area ?? bounds, cover: cover, color: .black)
    }

    private func outcome(of request: AutoRedactor.Request, _ reader: Reader) -> AutoRedactor.Outcome? {
        let done = expectation(description: "searched")
        var result: AutoRedactor.Outcome?
        AutoRedactor.run(request, readText: reader.read) {
            result = $0
            done.fulfill()
        }
        XCTAssertNil(result, "the answer must not come before run returns")
        wait(for: [done], timeout: 10)
        return result
    }

    private func censors(_ request: AutoRedactor.Request, _ reader: Reader) -> [Annotation] {
        guard case .found(let censors) = outcome(of: request, reader) else { return [] }
        return censors
    }

    private func retina(_ width: CGFloat, _ height: CGFloat) -> NSImage {
        let image = ImageProbe.solidImage(width: Int(width * 2), height: Int(height * 2), color: .white)
        image.size = NSSize(width: width, height: height)
        return image
    }

    // MARK: - Places

    func testCoversGoWhereTheTextIsOnTheCanvas() throws {
        let reader = Reader { _, _ in ([Self.line("to jane@example.com", CGRect(x: 0.25, y: 0.5, width: 0.38, height: 0.25))], nil) }
        let bounds = NSRect(x: 100, y: 50, width: 200, height: 100)
        let area = NSRect(x: 150, y: 60, width: 100, height: 40)
        let censor = try XCTUnwrap(censors(request(image: retina(200, 100), bounds: bounds, area: area), reader).first)
        XCTAssertEqual(reader.asked.map(\.width), [200], "Vision gets the area's own pixels")
        XCTAssertEqual(reader.asked.map(\.height), [80])
        // 16 of 19 characters, 2 points each, from the fourth on, and 2 points around them.
        let expected = NSRect(x: 150 + 25 + 6 - 2, y: 60 + 20 - 2, width: 32 + 4, height: 10 + 4)
        XCTAssertEqual(censor.boundingRect.minX, expected.minX, accuracy: 0.01)
        XCTAssertEqual(censor.boundingRect.minY, expected.minY, accuracy: 0.01)
        XCTAssertEqual(censor.boundingRect.width, expected.width, accuracy: 0.01)
        XCTAssertEqual(censor.boundingRect.height, expected.height, accuracy: 0.01)
    }

    /// Better a word too many than a letter of the secret.
    func testALineWithoutPlacesForItsLettersIsCoveredWhole() throws {
        let text = "to jane@example.com", box = CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2)
        let withoutEnd = Self.line(text, box) { $0.upperBound == text.endIndex && text[$0].count == 1 ? nil : box }
        for line in [OCRTextObservation(text: text, boundingBox: box), withoutEnd] {
            let reader = Reader { _, _ in ([line], nil) }
            let bounds = NSRect(x: 0, y: 0, width: 100, height: 50)
            let censor = try XCTUnwrap(censors(request(image: retina(100, 50), bounds: bounds), reader).first)
            XCTAssertTrue(censor.boundingRect.contains(NSRect(x: 10, y: 20, width: 80, height: 10)), "\(censor.boundingRect)")
        }
    }

    /// Round corners would show the ends of what was found.
    func testCoversHaveSquareCorners() throws {
        try withDefaults(["censorCornerRadius": 20.0]) {
            let reader = Reader { _, _ in ([Self.line("jane@example.com", CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2))], nil) }
            let request = request(image: retina(200, 100), bounds: NSRect(x: 0, y: 0, width: 200, height: 100))
            XCTAssertEqual(try XCTUnwrap(censors(request, reader).first).rectCornerRadius, 0)
        }
    }

    func testCensorsAreRealOnesAndOneUndoStep() {
        let reader = Reader { _, _ in
            (["jane@example.com", "10.0.0.1"].enumerated().map { index, text in
                Self.line(text, CGRect(x: 0.1, y: 0.2 + 0.4 * CGFloat(index), width: 0.8, height: 0.2))
            }, nil)
        }
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 50)
        for mode in CensorMode.allCases {
            let found = censors(request(image: retina(100, 50), bounds: bounds, cover: mode), reader)
            XCTAssertEqual(found.map(\.tool), [.pixelate, .pixelate])
            XCTAssertEqual(found.map(\.censorMode), [mode, mode])
            XCTAssertEqual(Set(found.map(\.groupID)).count, 1)
            XCTAssertNotNil(found.first?.groupID)
            // A solid cover needs no copy of what it hides.
            XCTAssertEqual(found.allSatisfy { $0.sourceImage == nil }, mode == .solid)
        }
    }

    // MARK: - Nothing found is not the same as not searched

    func testAFailedSearchIsNotAnEmptyOne() {
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 50)
        let failing = Reader { _, _ in ([], NSError(domain: "Vision", code: 1)) }
        let empty = Reader { _, _ in ([Self.line("nothing here", CGRect(x: 0, y: 0, width: 1, height: 1))], nil) }
        for subject in [AutoRedactor.Subject.sensitiveText, .allText] {
            guard case .failed = outcome(of: request(subject, image: retina(100, 50), bounds: bounds), failing) else {
                return XCTFail("\(subject): a failed reading passed for a clean one")
            }
        }
        guard case .nothing = outcome(of: request(image: retina(100, 50), bounds: bounds), empty) else {
            return XCTFail("ordinary text was redacted")
        }
        guard case .failed = outcome(of: request(image: NSImage(size: NSSize(width: 100, height: 50)), bounds: bounds), empty) else {
            return XCTFail("an image without pixels passed for a clean one")
        }
    }

    // MARK: - Read only roughly

    /// The fast model answers when the accurate one can't. It misreads tokens
    /// and misses small text.
    func testARoughReadingIsNotAFullSearch() {
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 50)
        for (text, count) in [("to jane@example.com", 1), ("nothing here", 0)] {
            let reader = Reader(rough: [1]) { _, _ in
                ([Self.line(text, CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2))], nil)
            }
            guard case .incomplete(let censors) = outcome(of: request(image: retina(100, 50), bounds: bounds), reader) else {
                XCTFail("\(text): what was read roughly passed for all there is")
                continue
            }
            XCTAssertEqual(censors.count, count, "what it did find is covered")
        }
    }

    func testOnePieceReadRoughlyLeavesTheSearchIncomplete() {
        let image = ImageProbe.solidImage(width: 5120, height: 2880, color: .white)
        image.size = screen.size
        let count = AutoRedactor.Region(image: image.backingCGImage!, rect: screen).pieces.count
        let reader = Reader(rough: [3]) { number, _ in
            (number == 1 ? [Self.line("jane@example.com", CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.01))] : [], nil)
        }
        guard case .incomplete(let censors) = outcome(of: request(image: image, bounds: screen), reader) else {
            return XCTFail("a piece that was read roughly passed for searched")
        }
        XCTAssertEqual(censors.count, 1)
        // The rest is searched as well, but nobody waits minutes for every piece.
        XCTAssertEqual(reader.asked.map(\.options.waitsForAccurateModel),
                       Array(repeating: true, count: 3) + Array(repeating: false, count: count - 2))
    }

    // MARK: - Large captures

    /// 2560 × 1440 points at 2x, as a 27-inch display is captured.
    private let screen = NSRect(x: 0, y: 0, width: 2560, height: 1440)

    func testALargeCaptureIsReadInPiecesThatKeepLinesWhole() throws {
        let image = try XCTUnwrap(ImageProbe.solidImage(width: 5120, height: 2880, color: .white).backingCGImage)
        let pieces = AutoRedactor.Region(image: image, rect: screen).pieces
        XCTAssertGreaterThan(pieces.count, 1)
        for piece in pieces {
            XCTAssertLessThanOrEqual(max(piece.image.width, piece.image.height), 2048)
        }
        // 400 points: a 40-character key and its name in a terminal.
        for x in stride(from: CGFloat(0), through: 2160, by: 20) {
            for y in stride(from: CGFloat(0), through: 1420, by: 20) {
                let line = NSRect(x: x, y: y, width: 400, height: 20)
                XCTAssertTrue(pieces.contains { $0.rect.insetBy(dx: -0.01, dy: -0.01).contains(line) }, "\(line) is cut in every piece")
            }
        }
        let small = try XCTUnwrap(ImageProbe.solidImage(width: 2000, height: 1200, color: .white).backingCGImage)
        XCTAssertEqual(AutoRedactor.Region(image: small, rect: NSRect(x: 0, y: 0, width: 1000, height: 600)).pieces.count, 1)
    }

    func testWhatIsReadTwiceIsCoveredOnce() {
        // The same line in all pieces and in the whole: each has it elsewhere, so
        // report it relative to the piece.
        let secret = NSRect(x: 1200, y: 700, width: 160, height: 14)
        let image = ImageProbe.solidImage(width: 5120, height: 2880, color: .white)
        image.size = screen.size
        let pieces = AutoRedactor.Region(image: image.backingCGImage!, rect: screen).pieces.map(\.rect) + [screen]
        let reader = Reader { number, _ in
            let piece = pieces[number - 1]
            guard piece.contains(secret) else { return ([], nil) }
            return ([Self.line("jane@example.com", CGRect(x: (secret.minX - piece.minX) / piece.width, y: (secret.minY - piece.minY) / piece.height,
                                                         width: secret.width / piece.width, height: secret.height / piece.height))], nil)
        }
        let found = censors(request(image: image, bounds: screen), reader)
        XCTAssertGreaterThan(pieces.filter { $0.contains(secret) }.count, 2)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first?.boundingRect.contains(secret) ?? false)
        XCTAssertLessThan(found.first?.boundingRect.width ?? .infinity, secret.width + 10)
        XCTAssertEqual(reader.asked.count, pieces.count, "every piece once, then the whole for large type")
    }

    func testCoversOfDifferentLinesStayApart() {
        let line = CGRect(x: 0, y: 100, width: 200, height: 18)
        XCTAssertEqual(AutoRedactor.merged([line, line.offsetBy(dx: 0, dy: -16), line.offsetBy(dx: 240, dy: 0)]).count, 3)
        XCTAssertEqual(AutoRedactor.merged([line, line.offsetBy(dx: 150, dy: 1), CGRect(x: 40, y: 104, width: 20, height: 6)]),
                       [CGRect(x: 0, y: 100, width: 350, height: 19)])
    }

    /// No text is normal for a piece, but also what a broken OCR service
    /// answers. Next to pieces with text it used to pass for searched.
    func testEveryPieceWithoutTextIsChecked() {
        let image = ImageProbe.solidImage(width: 5120, height: 2880, color: .white)
        image.size = screen.size
        let count = AutoRedactor.Region(image: image.backingCGImage!, rect: screen).pieces.count
        let reader = Reader { number, _ in
            (number == 1 ? [Self.line("nothing here", CGRect(x: 0, y: 0, width: 1, height: 1))] : [], nil)
        }
        guard case .nothing = outcome(of: request(image: image, bounds: screen), reader) else { return XCTFail("found something") }
        XCTAssertEqual(reader.asked.map(\.options.emptyIsPlausible), Array(repeating: false, count: count) + [true],
                       "every piece once, then the whole, in which Vision often sees nothing")
    }

    func testOnePieceThatCannotBeReadFailsTheSearch() {
        let image = ImageProbe.solidImage(width: 5120, height: 2880, color: .white)
        image.size = screen.size
        let reader = Reader { number, _ in
            number == 3 ? ([], NSError(domain: "Vision", code: 1))
                : ([Self.line("jane@example.com", CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.01))], nil)
        }
        guard case .failed = outcome(of: request(image: image, bounds: screen), reader) else {
            return XCTFail("a part that was not searched passed for a clean one")
        }
        XCTAssertEqual(reader.asked.count, 3)
    }

    func testACancelledSearchStopsReading() {
        let image = ImageProbe.solidImage(width: 5120, height: 2880, color: .white)
        image.size = screen.size
        let reading = expectation(description: "first piece")
        let release = DispatchSemaphore(value: 0)
        let reader = Reader { number, _ in
            if number == 1 {
                reading.fulfill()
                release.wait()
            }
            return ([], nil)
        }
        let done = expectation(description: "over")
        let search = AutoRedactor.run(request(image: image, bounds: screen), readText: reader.read) { _ in done.fulfill() }
        wait(for: [reading], timeout: 10)
        search.cancel()
        release.signal()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(reader.asked.count, 1)
    }
}
