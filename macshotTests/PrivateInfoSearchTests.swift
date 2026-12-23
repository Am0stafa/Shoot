import AVFoundation
import XCTest

/// Stands in for the text recognition: it knows what the film shows, and gives
/// it as Vision would, a few pixels short of the letters.
nonisolated final class ScreenReaderStub: @unchecked Sendable {
    struct Line {
        let text: String
        /// Of the letters, in pixels from the top-left corner.
        let rect: CGRect
    }

    private let lock = NSLock()
    private let lines: @Sendable (Double) -> [Line]
    private var pictures: [PrivateInfoSearch.Picture] = []
    /// What to answer instead, by the number of the reading.
    var answer: @Sendable (Int, OCRReading) -> Result<OCRReading, Error>? = { .success($1) }

    init(lines: @escaping @Sendable (Double) -> [Line]) { self.lines = lines }

    var reads: [PrivateInfoSearch.Picture] {
        lock.lock()
        defer { lock.unlock() }
        return pictures
    }

    func read(_ picture: PrivateInfoSearch.Picture, _ options: AutoRedactor.ReadingOptions, _ completion: @escaping (Result<OCRReading, Error>) -> Void) {
        lock.lock()
        pictures.append(picture)
        let number = pictures.count - 1
        lock.unlock()
        let area = picture.area
        let read = lines(picture.time).filter { area.insetBy(dx: -1, dy: -1).contains($0.rect) }.map { line -> OCRTextObservation in
            let short = CGRect(x: line.rect.minX, y: line.rect.minY + 3, width: line.rect.width, height: line.rect.height - 5)
            func box(_ range: Range<Int>) -> CGRect {
                let letter = short.width / CGFloat(line.text.count)
                return CGRect(x: (short.minX + letter * CGFloat(range.lowerBound) - area.minX) / area.width, y: 1 - (short.maxY - area.minY) / area.height,
                              width: letter * CGFloat(range.count) / area.width, height: short.height / area.height)
            }
            let text = line.text
            return OCRTextObservation(text: text, boundingBox: box(0..<text.count)) { range in
                box(text.distance(from: text.startIndex, to: range.lowerBound)..<text.distance(from: text.startIndex, to: range.upperBound))
            }
        }
        // Nil: it hangs.
        guard let answer = answer(number, OCRReading(lines: read, isAccurate: true)) else { return }
        DispatchQueue.global().async { completion(answer) }
    }
}

/// Every frame of a file hides what a search has found in the recording, from
/// the first letter that comes into sight to the last one.
@MainActor
final class PrivateInfoSearchTests: XCTestCase {
    private typealias View = SecretPage.View
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func search(_ movie: URL, _ reader: ScreenReaderStub, takeStarts: [Double] = [], cancellation: MediaExportCancellation = MediaExportCancellation(),
                        progress: @escaping @Sendable (PrivateInfoSearch.Progress) -> Void = { _ in }) async throws -> PrivateInfoSearch.Outcome {
        let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(movie), kinds: SensitiveTextDetector.defaultKinds, takeStarts: takeStarts)
        return try await Task.detached {
            try PrivateInfoSearch.run(request, readText: { reader.read($0, $1, $2) }, cancellation: cancellation, progress: progress)
        }.value
    }

    /// Puts all covers on both films, and says where they still differ.
    private func differences(_ outcome: PrivateInfoSearch.Outcome, _ pair: (secret: VideoEditorDocument, clean: VideoEditorDocument)) throws -> [TwinFixture.Difference] {
        let covers = outcome.findings.flatMap(\.covers).map { found -> VideoCensorSegment in
            let cover = VideoCensorSegment(startTime: found.span.lowerBound, endTime: found.span.upperBound, style: .solid)
            cover.path = found.path
            return cover
        }
        for document in [pair.secret, pair.clean] { document.edit([.segments, .render]) { $0.censors = covers } }
        return try TwinFixture.differences(pair.secret, pair.clean).all
    }

    func testWhatIsFoundIsCoveredFromItsFirstFrameToItsLast() async throws {
        let page = SecretPage(), seen = page.journeyInSight
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: SecretPage.journeyFrames) { context, frame, showing in
            page.draw(SecretPage.journey(frame), showing: showing, in: context)
        }
        let reader = ScreenReaderStub { time in
            let view = SecretPage.journey(Int((time * 30).rounded())), place = page.place(view)
            return page.visible(view, in: SecretPage.journeySize) == place ? [.init(text: "jane.roe@example.com", rect: place)] : []
        }
        let outcome = try await search(pair.secret.source.mediaURL, reader)
        XCTAssertTrue(outcome.isComplete, "\(outcome.unread)")
        XCTAssertEqual(outcome.findings.map(\.kind), [.email])
        XCTAssertNotNil(outcome.findings.first?.picture)
        let covers = try XCTUnwrap(outcome.findings.first).covers
        XCTAssertEqual(covers.count, 1)
        let span = try XCTUnwrap(covers.first).span
        XCTAssertGreaterThan(span.lowerBound, Double(seen[0]) / 30 - 0.6)
        XCTAssertLessThan(span.upperBound, Double(seen[seen.count - 1] + 1) / 30 + 0.6)
        XCTAssertLessThan(reader.reads.count, 12, "\(reader.reads.map(\.time))")
        let rest = try differences(outcome, pair)
        XCTAssertTrue(rest.isEmpty, "\(rest.count) frames show some of it: \(rest.prefix(4))")
    }

    /// A film in which a secret comes and goes, and what a reader sees of it.
    private struct Film {
        var size = CGSize(width: 640, height: 400), frames: Int, fps = 30
        var takeStarts: [Double] = []
        /// How many entries the list has to have, and how many readings are enough.
        var findings = 1, reads = 25
        let draw: (CGContext, Int, Bool) -> Void
        /// Where text can be read in a frame, all of it.
        let lines: @Sendable (Int) -> [ScreenReaderStub.Line]
    }

    /// Makes the film twice, with the secret and without, searches the one that has
    /// it, and compares every frame of the finished videos.
    @discardableResult
    private func assertCovered(_ name: String, _ film: Film, line: UInt = #line) async throws -> PrivateInfoSearch.Outcome {
        let pair = try await TwinFixture.documents(in: directory, size: film.size, fps: film.fps, frames: film.frames, draw: film.draw)
        let lines = film.lines, fps = Double(film.fps), reader = ScreenReaderStub { lines(Int(($0 * fps).rounded())) }
        let outcome = try await search(pair.secret.source.mediaURL, reader, takeStarts: film.takeStarts)
        XCTAssertTrue(outcome.isComplete, "\(name): \(outcome.unread)", line: line)
        XCTAssertEqual(outcome.findings.count, film.findings, "\(name)", line: line)
        XCTAssertLessThanOrEqual(reader.reads.count, film.reads, "\(name): \(reader.reads.map(\.time))", line: line)
        let rest = try differences(outcome, pair)
        XCTAssertTrue(rest.isEmpty, "\(name): \(rest.count) frames show some of it: \(rest.prefix(4)); covered in \(outcome.findings.flatMap(\.covers).map(\.span))", line: line)
        return outcome
    }

    private nonisolated static let secret = "jane.roe@example.com"

    /// A page of ordinary lines with a gap in the middle.
    private nonisolated static func page(_ context: CGContext, seed: Int = 0, moved: CGFloat = 0, gap: ClosedRange<Int> = 6...6) {
        Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
        for line in 0..<40 where !gap.contains(line) {
            Sheet.write("Line \((line + seed) * 7_919 % 977) of a page that has many of them \((line + seed) * 31)", at: CGPoint(x: 40, y: 10 + CGFloat(line) * 24 - moved), in: context)
        }
    }

    func testTypedText() async throws {
        let at = CGPoint(x: 180, y: 154), text = Self.secret
        /// Two letters in three frames, half a second later it is sent.
        nonisolated func count(_ frame: Int) -> Int { frame < 15 || frame >= 60 ? 0 : min(text.count, (frame - 15) * 2 / 3) }
        try await assertCovered("typed", Film(frames: 75, draw: { context, frame, showing in
            Self.page(context)
            Sheet.write("Your address:", at: CGPoint(x: 40, y: at.y), in: context)
            if showing { Sheet.write(String(text.prefix(count(frame))), at: at, in: context) }
        }, lines: { frame in
            let written = String(text.prefix(count(frame)))
            return written.isEmpty ? [] : [.init(text: written, rect: Sheet.rect(written, at: at))]
        }))
    }

    /// Two rows of a list show the same address, and it scrolls by whole rows: one
    /// is where the other was in the frame before.
    func testTwoOfTheSame() async throws {
        nonisolated func top(_ frame: Int) -> CGFloat { 24 * CGFloat(min(max(0, frame - 20) / 3, 9)) }
        nonisolated func rows(_ frame: Int) -> [CGPoint] { [12, 13].map { CGPoint(x: 140, y: 10 + CGFloat($0) * 24 - top(frame)) } }
        let outcome = try await assertCovered("two of the same", Film(frames: 70, draw: { context, frame, showing in
            Self.page(context, moved: top(frame), gap: 12...13)
            if showing { for row in rows(frame) { Sheet.write(Self.secret, at: row, in: context) } }
        }, lines: { frame in rows(frame).filter { $0.y < 370 }.map { .init(text: Self.secret, rect: Sheet.rect(Self.secret, at: $0)) } }))
        XCTAssertEqual(outcome.findings.first?.covers.count, 2)
    }

    /// Someone looks at another page for a moment, and then a menu opens over it.
    func testItGoesAndComesBack() async throws {
        let at = CGPoint(x: 140, y: 154)
        nonisolated func isThere(_ frame: Int) -> Bool { !(20..<32).contains(frame) }
        try await assertCovered("another page and a menu", Film(frames: 120, draw: { context, frame, showing in
            Self.page(context, seed: isThere(frame) ? 0 : 50)
            guard isThere(frame) else { return }
            if showing { Sheet.write(Self.secret, at: at, in: context) }
            guard (50..<95).contains(frame) else { return }
            Sheet.fill(CGRect(x: 120, y: 130, width: 240, height: 90), gray: 0.85, in: context)
            Sheet.write("Open in a new window", at: CGPoint(x: 136, y: 160), in: context)
        }, lines: { isThere($0) && !(50..<95).contains($0) ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at))] : [] }))
    }

    /// A window is dragged over it, slowly, and later away again.
    func testAWindowIsDraggedOverIt() async throws {
        let at = CGPoint(x: 260, y: 154)
        nonisolated func window(_ frame: Int) -> CGFloat { -200 + 6 * CGFloat(min(frame, 75)) - 14 * CGFloat(max(0, frame - 120)) }
        try await assertCovered("a window over it", Film(frames: 160, draw: { context, frame, showing in
            Self.page(context)
            if showing { Sheet.write(Self.secret, at: at, in: context) }
            Sheet.fill(CGRect(x: window(frame), y: 60, width: 260, height: 220), gray: 0.7, in: context)
            for line in 0..<8 { Sheet.write("Note \(line * 53)", at: CGPoint(x: window(frame) + 20, y: 70 + CGFloat(line) * 26), in: context) }
        }, lines: { frame in window(frame) + 260 < at.x ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at))] : [] }))
    }

    /// It is on screen for two frames, and nothing else tells.
    func testAFlash() async throws {
        let at = CGPoint(x: 140, y: 154)
        try await assertCovered("a flash", Film(frames: 40, draw: { context, frame, showing in
            Self.page(context, seed: (20..<22).contains(frame) ? 50 : 0)
            if showing, (20..<22).contains(frame) { Sheet.write(Self.secret, at: at, in: context) }
        }, lines: { (20..<22).contains($0) ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at))] : [] }))
    }

    /// A page comes out of the dark, and goes there again.
    func testItFades() async throws {
        let at = CGPoint(x: 140, y: 154)
        nonisolated func light(_ frame: Int) -> CGFloat { min(1, max(0, CGFloat(frame - 10) / 12)) * min(1, max(0, CGFloat(70 - frame) / 12)) }
        try await assertCovered("a fade", Film(frames: 80, draw: { context, frame, showing in
            Self.page(context)
            if showing { Sheet.write(Self.secret, at: at, in: context) }
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 0.1, alpha: 1 - light(frame), in: context)
        }, lines: { light($0) > 0.55 ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at))] : [] }))
    }

    /// Someone zooms in, in a dozen steps. Between the first and the last of them
    /// it is never as large as in any other frame.
    func testThePageIsZoomed() async throws {
        let at = CGPoint(x: 140, y: 154)
        nonisolated func scale(_ frame: Int) -> CGFloat { 1 + 0.6 * CGFloat(min(max(0, frame - 30), 12)) / 12 }
        try await assertCovered("a zoom", Film(frames: 75, draw: { context, frame, showing in
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
            let scale = scale(frame)
            for line in 0..<16 where line != 6 { Sheet.write("Line \(line * 7_919 % 977) of many", at: CGPoint(x: 40 * scale, y: (10 + CGFloat(line) * 24) * scale), size: 15 * scale, in: context) }
            if showing { Sheet.write(Self.secret, at: CGPoint(x: at.x * scale, y: at.y * scale), size: 15 * scale, in: context) }
        }, lines: { frame in
            let scale = scale(frame)
            return scale == 1 || scale > 1.59 ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: CGPoint(x: at.x * scale, y: at.y * scale), size: 15 * scale))] : []
        }))
    }

    /// Two takes in one recording. The same page is somewhere else in the second
    /// one, and nothing is followed from one into the other.
    func testTwoTakes() async throws {
        nonisolated func at(_ frame: Int) -> CGPoint { CGPoint(x: 140, y: frame < 35 ? 154 : 154 - 48) }
        let outcome = try await assertCovered("two takes", Film(frames: 70, takeStarts: [35.0 / 30], draw: { context, frame, showing in
            Self.page(context, moved: frame < 35 ? 0 : 48)
            if showing { Sheet.write(Self.secret, at: at(frame), in: context) }
        }, lines: { [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at($0)))] }))
        let spans = try XCTUnwrap(outcome.findings.first).covers.map(\.span)
        XCTAssertEqual(spans.count, 2)
        XCTAssertLessThan(spans[0].upperBound, 35.0 / 30)
        XCTAssertEqual(spans[1].lowerBound, 35.0 / 30, accuracy: 0.002)
    }

    /// A page rushes by. Every line of it is in sight for a few frames only.
    func testAPageThatRushesBy() async throws {
        nonisolated func top(_ frame: Int) -> CGFloat { 90 * CGFloat(min(max(0, frame - 15), 9)) }
        nonisolated func at(_ frame: Int) -> CGPoint { CGPoint(x: 140, y: 10 + 20 * 24 - top(frame)) }
        try await assertCovered("rushing by", Film(frames: 45, draw: { context, frame, showing in
            Self.page(context, moved: top(frame), gap: 20...20)
            if showing { Sheet.write(Self.secret, at: at(frame), in: context) }
        }, lines: { frame in (0...380).contains(at(frame).y) ? [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at(frame)))] : [] }))
    }
}
