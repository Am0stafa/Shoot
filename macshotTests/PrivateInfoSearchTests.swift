import AVFoundation
import Vision
import XCTest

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

    private nonisolated final class Shared<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value { lock.withLock { stored } }
        func withLock(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
    }

    private func search(_ movie: URL, _ reader: ScreenReaderStub, takeStarts: [Double] = [], pixelsPerPoint: CGFloat = 1,
                        cancellation: MediaExportCancellation = MediaExportCancellation(),
                        progress: @escaping @Sendable (PrivateInfoSearch.Progress) -> Void = { _ in }) async throws -> PrivateInfoSearch.Outcome {
        let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(movie), kinds: SensitiveTextDetector.defaultKinds, takeStarts: takeStarts, pixelsPerPoint: pixelsPerPoint)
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
        var pixelsPerPoint: CGFloat = 1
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
        let outcome = try await search(pair.secret.source.mediaURL, reader, takeStarts: film.takeStarts, pixelsPerPoint: film.pixelsPerPoint)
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

    /// Text, and what Vision is short of, are twice as large in a recording of a Retina
    /// display.
    func testARetinaRecording() async throws {
        nonisolated func top(_ frame: Int) -> CGFloat { 14 * CGFloat(min(max(0, frame - 12), 36)) }
        nonisolated func at(_ frame: Int) -> CGPoint { CGPoint(x: 280, y: 20 + 14 * 48 - top(frame)) }
        try await assertCovered("twice as large", Film(size: CGSize(width: 1280, height: 800), frames: 60, pixelsPerPoint: 2, draw: { context, frame, showing in
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
            for line in 0..<34 where line != 14 {
                Sheet.write("Line \(line * 7_919 % 977) of a page that has many of them \(line * 31)", at: CGPoint(x: 80, y: 20 + CGFloat(line) * 48 - top(frame)), size: 30, in: context)
            }
            if showing { Sheet.write(Self.secret, at: at(frame), size: 30, in: context) }
        }, lines: { [.init(text: Self.secret, rect: Sheet.rect(Self.secret, at: at($0), size: 30), scale: 2)] }))
    }

    // MARK: What can't be read

    /// Three pages, a second each, with an address on every one of them.
    private func threePages() async throws -> (movie: URL, reader: () -> ScreenReaderStub) {
        let at = CGPoint(x: 140, y: 154)
        nonisolated func text(_ frame: Int) -> String { ["jane.roe", "max.moe", "kim.poe"][min(2, frame / 30)] + "@example.com" }
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: 90) { context, frame in
            Self.page(context, seed: frame / 30 * 50)
            Sheet.write(text(frame), at: at, in: context)
        }
        return (movie, { ScreenReaderStub { time in
            let text = text(Int((time * 30).rounded()))
            return [.init(text: text, rect: Sheet.rect(text, at: at))]
        } })
    }

    private func assertUnread(_ outcome: PrivateInfoSearch.Outcome, _ expected: ClosedRange<Double>, line: UInt = #line) {
        XCTAssertFalse(outcome.isComplete, line: line)
        XCTAssertEqual(outcome.unread.count, 1, "\(outcome.unread)", line: line)
        XCTAssertEqual(outcome.unread.first?.lowerBound ?? -1, expected.lowerBound, accuracy: 0.101, line: line)
        XCTAssertEqual(outcome.unread.first?.upperBound ?? -1, expected.upperBound, accuracy: 0.034, line: line)
    }

    /// A page that couldn't be read is named for as long as it was there.
    func testAReaderThatFailsOnce() async throws {
        let film = try await threePages(), reader = film.reader()
        reader.answer = { $0 == 0 ? .failure(CocoaError(.fileReadUnknown)) : .success($1) }
        let outcome = try await search(film.movie, reader)
        XCTAssertEqual(outcome.findings.count, 2, "what it finds on the others")
        XCTAssertTrue(outcome.isReaderFailing)
        assertUnread(outcome, 0...1)
        // Each of them could take minutes now.
        XCTAssertEqual(reader.waits.first, true)
        XCTAssertFalse(reader.waits.dropFirst().contains(true))
    }

    /// Only macOS's fast model answers, which misses small text. What it finds is good.
    func testAReaderThatOnlyReadsRoughly() async throws {
        let film = try await threePages(), reader = film.reader()
        reader.answer = { .success(OCRReading(lines: $1.lines, isAccurate: $0 == 0)) }
        let outcome = try await search(film.movie, reader)
        XCTAssertEqual(outcome.findings.count, 3)
        XCTAssertTrue(outcome.isReaderFailing)
        assertUnread(outcome, 1...3)
        XCTAssertFalse(reader.waits.dropFirst(2).contains(true))
    }

    func testAReaderThatIsBroken() async throws {
        let film = try await threePages(), reader = film.reader()
        reader.answer = { _, _ in .failure(CocoaError(.fileReadUnknown)) }
        let outcome = try await search(film.movie, reader)
        XCTAssertEqual(outcome.findings.count, 0)
        XCTAssertTrue(outcome.isReaderFailing)
        assertUnread(outcome, 0...3)
        XCTAssertLessThanOrEqual(reader.reads.count, 3, "it gives up")
    }

    /// A film plays on the page, or somebody turns the pages of a book very fast.
    func testAPictureThatNeverRests() async throws {
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: 110) { context, frame in
            Self.page(context, seed: (20..<90).contains(frame) ? frame * 41 : 0)
        }
        let outcome = try await search(movie, ScreenReaderStub { _ in [] })
        XCTAssertFalse(outcome.isComplete)
        XCTAssertFalse(outcome.isReaderFailing)
        let from = outcome.unread.first?.lowerBound ?? 9, to = outcome.unread.last?.upperBound ?? 0
        XCTAssertLessThan(from, 1.3, "\(outcome.unread)")
        XCTAssertGreaterThan(to, 2.7, "\(outcome.unread)")
    }

    /// Pages that zoom in one after the other, as in a slide show or a web app. Each of them is
    /// another picture in every frame at first, and gone before anybody would look there for a film.
    func testPagesThatComeWithAnAnimation() async throws {
        let each = 72, zoom = 18, pages = 4
        nonisolated func scale(_ frame: Int) -> CGFloat { 0.6 + 0.4 * CGFloat(min(zoom, frame % each)) / CGFloat(zoom) }
        nonisolated func words(_ frame: Int) -> (text: String, at: CGPoint) {
            ("jane\(frame / each).roe@example.com", CGPoint(x: 140, y: 58 + 48 * CGFloat(frame / each)))
        }
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), fps: 60, frames: each * pages) { context, frame in
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
            let scale = scale(frame), page = frame / each, (text, at) = words(frame)
            for line in 0..<15 where line != 2 + 2 * page {
                Sheet.write("Line \((line + 40 * page) * 7_919 % 977) of page \(page), and more of it", at: CGPoint(x: 40 * scale, y: (10 + CGFloat(line) * 24) * scale), size: 15 * scale, in: context)
            }
            Sheet.write(text, at: CGPoint(x: at.x * scale, y: at.y * scale), size: 15 * scale, in: context)
            // A caret blinks in between.
            if frame % each > zoom, frame / 15 % 2 == 0 { Sheet.fill(CGRect(x: 600, y: 380, width: 2, height: 14), gray: 0, in: context) }
        }
        nonisolated func place(_ frame: Int) -> CGRect {
            let scale = scale(frame), at = words(frame).at
            return Sheet.rect(words(frame).text, at: CGPoint(x: at.x * scale, y: at.y * scale), size: 15 * scale)
        }
        let reader = ScreenReaderStub { time in
            let frame = Int((time * 60).rounded())
            return [.init(text: words(frame).text, rect: place(frame))]
        }
        let outcome = try await search(movie, reader)
        for page in 0..<pages {
            let rests = Double(page * each + zoom + 20) / 60, count = outcome.findings.filter { $0.covers.contains { $0.span.contains(rests) } }.count
            XCTAssertEqual(count, 1, "page \(page): one entry of the list for what is one text; \(outcome.findings.map { $0.covers.map(\.span) })")
        }
        XCTAssertLessThan(Set(reader.reads.map(\.time)).count, 40, "of \(each * pages) frames")
        // While it zooms, the address is there as well, smaller and elsewhere. It is under its cover
        // then, or somebody is asked to look at it.
        var asked: [Int] = []
        for frame in 0..<each * pages {
            let time = (Double(frame) + 0.5) / 60, there = place(frame).insetBy(dx: 2, dy: 3)
            if outcome.findings.flatMap(\.covers).contains(where: { cover in
                cover.span.contains(time) && cover.path.spot(at: time).applying(CGAffineTransform(scaleX: 640, y: 400)).contains(there)
            }) { continue }
            XCTAssertTrue(outcome.unread.contains { $0.contains(time) }, "frame \(frame), \(there): \(outcome.unread)")
            asked.append(frame % each)
        }
        XCTAssertLessThan(asked.max() ?? 0, zoom + 6, "a page that rests is covered: \(asked)")
    }

    /// A window with the address opens over a list, as macOS does it: it fades in and grows. The address
    /// is read while the list still shows through. No cover may be on the list before the window comes.
    func testWhatIsUnderAWindowThatFadesInIsLeftAlone() async throws {
        let opens = 60, takes = 9, text = "jane.roe@example.com"
        nonisolated func open(_ frame: Int) -> CGFloat {
            let part = min(1, max(0, CGFloat(frame - opens) / CGFloat(takes)))
            return part * part * (3 - 2 * part)
        }
        nonisolated func place(_ frame: Int) -> CGRect {
            let size = 0.7 + 0.3 * open(frame), rect = Sheet.rect(text, at: CGPoint(x: 190, y: 214), size: 18)
            return CGRect(x: 320 + (rect.minX - 320) * size, y: 200 + (rect.minY - 200) * size, width: rect.width * size, height: rect.height * size)
        }
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: 130) { context, frame in
            Self.page(context, gap: 100...100)
            guard open(frame) > 0 else { return }
            let size = 0.7 + 0.3 * open(frame)
            context.saveGState()
            context.translateBy(x: 320, y: 200)
            context.scaleBy(x: size, y: size)
            context.translateBy(x: -320, y: -200)
            context.setAlpha(open(frame))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            Sheet.fill(CGRect(x: 110, y: 80, width: 420, height: 250), gray: 1, in: context)
            Sheet.write("A new message", at: CGPoint(x: 190, y: 130), size: 18, in: context)
            Sheet.write(text, at: CGPoint(x: 190, y: 214), size: 18, in: context)
            context.endTransparencyLayer()
            context.restoreGState()
        }
        let reader = ScreenReaderStub { time in
            let frame = Int((time * 30).rounded())
            return open(frame) > 0.5 ? [.init(text: text, rect: place(frame))] : []
        }
        let outcome = try await search(movie, reader)
        XCTAssertTrue(reader.reads.contains { (62..<69).contains(Int(($0.time * 30).rounded())) }, "it has to be read before the window is there: \(reader.reads.map(\.time))")
        let covers = outcome.findings.flatMap(\.covers)
        XCTAssertGreaterThan(covers.map(\.span.lowerBound).min() ?? 0, Double(opens) / 30 - CoverFollowing.holdWhenGone - 0.05, "\(covers.map(\.span))")
        for frame in opens + takes..<130 {
            let time = (Double(frame) + 0.5) / 30
            XCTAssertTrue(covers.contains { $0.span.contains(time) && $0.path.spot(at: time).applying(CGAffineTransform(scaleX: 640, y: 400)).contains(place(frame).insetBy(dx: 2, dy: 3)) }, "frame \(frame)")
        }
    }

    /// A window lies on the address for as long as the film goes on. Its page is still there around it,
    /// and in a real recording no frame is quite like the one before.
    func testWhatIsBehindAWindowIsNotReadInEveryFrame() async throws {
        let window = CGRect(x: 90, y: 120, width: 420, height: 160), at = CGPoint(x: 140, y: 178), text = "jane.roe@example.com"
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: 150) { context, frame in
            Self.page(context, gap: 7...7)
            Sheet.write(text, at: at, in: context)
            if frame >= 30 {
                Sheet.fill(window, gray: 0.85, in: context)
                Sheet.write("Nothing private in this window", at: CGPoint(x: 120, y: 190), in: context)
            }
            Sheet.fill(CGRect(x: 620, y: 380, width: 6, height: 6), gray: frame % 2 == 0 ? 0.2 : 0.8, in: context)
        }
        let reader = ScreenReaderStub { $0 < 0.99 ? [.init(text: text, rect: Sheet.rect(text, at: at))] : [] }
        let outcome = try await search(movie, reader)
        XCTAssertEqual(outcome.findings.count, 1)
        XCTAssertLessThan(Set(reader.reads.map(\.time)).count, 8, "\(reader.reads.map(\.time))")
    }

    /// The same without anything private is no reason to look: windows open all the time.
    func testAnAnimationWithNothingPrivateIsNotWorthAWarning() async throws {
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), fps: 60, frames: 150) { context, frame in
            Self.page(context, gap: 100...100)
            Sheet.write("jane.roe@example.com", at: CGPoint(x: 140, y: 34), in: context)
            let scale = 0.6 + 0.4 * CGFloat(min(18, max(0, frame - 60))) / 18
            guard frame >= 60 else { return }
            Sheet.fill(CGRect(x: 60 * scale, y: 90, width: 520 * scale, height: 300 * scale), gray: 0.97, in: context)
            for line in 0..<10 { Sheet.write("Setting \(line * 7_919 % 977) of the window", at: CGPoint(x: 80 * scale, y: 90 + (12 + CGFloat(line) * 28) * scale), size: 15 * scale, in: context) }
        }
        let reader = ScreenReaderStub { _ in [.init(text: "jane.roe@example.com", rect: Sheet.rect("jane.roe@example.com", at: CGPoint(x: 140, y: 34)))] }
        let outcome = try await search(movie, reader)
        XCTAssertEqual(outcome.findings.count, 1)
        XCTAssertFalse(outcome.unread.contains { $0.overlaps(1.35...2.5) }, "\(outcome.unread)")
        XCTAssertLessThan(outcome.unread.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, 0.25, "\(outcome.unread)")
    }

    /// Every text that had gone kept the frames it was followed through: gigabytes of a 5K display.
    func testTheSearchForgetsWhatItHasFollowed() async throws {
        let page = 6, pages = 30, size = CGSize(width: 640, height: 400)
        nonisolated func words(_ frame: Int) -> (text: String, at: CGPoint) { ("jane\(frame / page).roe@example.com", CGPoint(x: 140, y: 34 + CGFloat(frame / page % 7) * 48)) }
        let movie = try await TwinFixture.movie(in: directory, size: size, frames: page * pages) { context, frame in
            Self.page(context, seed: frame / page * 50, moved: CGFloat(frame % page), gap: 100...100)
            let (text, at) = words(frame)
            Sheet.fill(CGRect(x: 130, y: at.y - 3, width: 260, height: 26), gray: 1, in: context)
            Sheet.write(text, at: at, in: context)
        }
        let reader = ScreenReaderStub { time in
            let (text, at) = words(Int((time * 30).rounded()))
            return [.init(text: text, rect: Sheet.rect(text, at: at))]
        }
        let before = LumaPlane.count, most = Shared(0)
        let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(movie), kinds: SensitiveTextDetector.defaultKinds, memory: 8 * 640 * 400)
        let outcome = try await Task.detached {
            try PrivateInfoSearch.run(request, readText: { reader.read($0, $1, $2) }, cancellation: MediaExportCancellation()) { _ in
                let count = LumaPlane.count
                most.withLock { $0 = max($0, count) }
            }
        }.value
        XCTAssertGreaterThan(outcome.findings.count, pages / 2)
        for index in 0..<pages {
            let middle = (Double(index * page) + Double(page) / 2) / 30
            XCTAssertTrue(outcome.findings.contains { $0.covers.contains { $0.span.contains(middle) } } || outcome.unread.contains { $0.contains(middle) },
                          "page \(index) was neither read nor missed: \(outcome.unread)")
        }
        XCTAssertLessThan(most.value - before, 60, "of \(page * pages) frames")
        XCTAssertLessThanOrEqual(LumaPlane.count, before + 2)
    }

    /// Two videos of different sizes in one file, without being encoded again. Reading the second one
    /// went past the end of its frames, or never looked at the part that the first one didn't have.
    func testAPictureThatChangesItsSize() async throws {
        let sizes = [CGSize(width: 640, height: 400), CGSize(width: 480, height: 320), CGSize(width: 800, height: 560)]
        nonisolated func words(_ part: Int) -> (text: String, at: CGPoint) { ("jane\(part).roe@example.com", CGPoint(x: 100 + 140 * CGFloat(part), y: [340, 260, 500][part])) }
        let whole = AVMutableComposition(), track = try XCTUnwrap(whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        var parts: [AVURLAsset] = []
        for (part, size) in sizes.enumerated() {
            let asset = AVURLAsset(url: try await TwinFixture.movie(in: directory, size: size, frames: 30) { context, _ in
                Self.page(context, seed: part * 50, gap: 100...100)
                let (text, at) = words(part)
                Sheet.fill(CGRect(x: at.x - 6, y: at.y - 3, width: 260, height: 26), gray: 1, in: context)
                Sheet.write(text, at: at, in: context)
            })
            parts.append(asset)
            let source = try await asset.loadTracks(withMediaType: .video)
            try track.insertTimeRange(try await source[0].load(.timeRange), of: source[0], at: whole.duration)
        }
        let movie = directory.appendingPathComponent("joined.mov")
        let export = try XCTUnwrap(AVAssetExportSession(asset: whole, presetName: AVAssetExportPresetPassthrough))
        (export.outputURL, export.outputFileType) = (movie, .mov)
        await export.export()
        XCTAssertEqual(export.status, .completed, String(describing: export.error))
        withExtendedLifetime(parts) {}

        let frames = try await MovieFrames.open(movie), seen = Shared(Set<Int>())
        try await Task.detached {
            try frames.read(from: 0, to: frames.duration, cancellation: MediaExportCancellation()) { pixels, _ in
                let width = CVPixelBufferGetWidth(pixels)
                seen.withLock { _ = $0.insert(width) }
                return true
            }
        }.value
        XCTAssertEqual(seen.value, [640, 480, 800], "the decoder gives each in its own size")
        let outcome = try await search(movie, ScreenReaderStub { time in
            let (text, at) = words(min(2, Int(time + 0.001)))
            return [.init(text: text, rect: Sheet.rect(text, at: at))]
        })
        XCTAssertTrue(outcome.isComplete, "\(outcome.unread)")
        XCTAssertEqual(outcome.findings.count, 3)
        for (part, finding) in outcome.findings.enumerated() {
            XCTAssertEqual(finding.covers.count, 1)
            let cover = try XCTUnwrap(finding.covers.first), size = sizes[part], rect = Sheet.rect(words(part).text, at: words(part).at)
            XCTAssertEqual(cover.span.lowerBound, Double(part), accuracy: 0.01)
            XCTAssertEqual(cover.span.upperBound, Double(part + 1), accuracy: 0.01)
            let place = cover.path.spot(at: Double(part) + 0.5)
            XCTAssertTrue(place.applying(CGAffineTransform(scaleX: size.width, y: size.height)).insetBy(dx: -1, dy: -1).contains(rect), "\(place)")
        }
    }

    /// A cover that lasts as long as the sound was cut off at the end of the picture when the project
    /// was opened again, and seemed to hide only a part of what it was there for.
    func testAMovieEndsWithItsPicture() async throws {
        let picture = try await TwinFixture.movie(in: directory, size: CGSize(width: 320, height: 200), frames: 60) { context, _ in Self.page(context) }
        let sound = directory.appendingPathComponent("sound.wav")
        // The file is finished when nothing holds it any more.
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000 * 3))
            buffer.frameLength = buffer.frameCapacity
            try file.write(from: buffer)
        }
        let whole = AVMutableComposition(), movie = directory.appendingPathComponent("longer.mov"), parts = [AVURLAsset(url: picture), AVURLAsset(url: sound)]
        for (asset, type) in zip(parts, [AVMediaType.video, .audio]) {
            let source = try await asset.loadTracks(withMediaType: type)[0]
            try whole.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
        }
        let export = try XCTUnwrap(AVAssetExportSession(asset: whole, presetName: AVAssetExportPresetPassthrough))
        (export.outputURL, export.outputFileType) = (movie, .mov)
        await export.export()
        XCTAssertEqual(export.status, .completed, String(describing: export.error))
        withExtendedLifetime(parts) {}
        let length = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertEqual(length, 3, accuracy: 0.05)
        let frames = try await MovieFrames.open(movie), document = try await ExportFixture.document(movie, in: directory)
        XCTAssertEqual(frames.duration, 2, accuracy: 0.001)
        XCTAssertEqual(frames.duration, document.duration, accuracy: 0.000_1)
    }

    /// With the recognizer that people have, where its model runs.
    func testARealReader() async throws {
        let at = CGPoint(x: 180, y: 154), size = CGSize(width: 640, height: 400)
        nonisolated func top(_ frame: Int) -> CGFloat { 9 * CGFloat(min(max(0, frame - 20), 30)) }
        let pair = try await TwinFixture.documents(in: directory, size: size, frames: 60) { context, frame, showing in
            Self.page(context, moved: top(frame), gap: 6...7)
            guard showing else { return }
            Sheet.write(Self.secret, at: CGPoint(x: at.x, y: at.y - top(frame)), in: context)
            Sheet.write("4111 1111 1111 1111", at: CGPoint(x: at.x, y: at.y + 24 - top(frame)), in: context)
        }
        let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(pair.secret.source.mediaURL), kinds: SensitiveTextDetector.defaultKinds)
        let outcome = try await Task.detached {
            try PrivateInfoSearch.run(request, readText: { picture, _, completion in
                let stop = VisionOCR.startTextRecognition(cgImage: picture.image, recognitionLevel: .accurate) { result in
                    AccurateTextModel.note(result)
                    completion(result.map { OCRReading(lines: $0, isAccurate: true) })
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                    stop()
                    completion(.failure(CocoaError(.userCancelled)))
                }
            }, cancellation: MediaExportCancellation()) { _ in }
        }.value
        guard !outcome.isReaderFailing else { return try AccurateTextModel.reportFailure("reading a film") }
        XCTAssertTrue(outcome.isComplete, "\(outcome.unread)")
        XCTAssertEqual(Set(outcome.findings.map(\.kind)), [.email, .creditCard])
        let rest = try differences(outcome, pair)
        XCTAssertTrue(rest.isEmpty, "\(rest.count) frames show some of it: \(rest.prefix(4))")
    }

    // MARK: Known only by a word beside it or above it

    private nonisolated static func line(_ text: String, _ at: CGPoint) -> ScreenReaderStub.Line { .init(text: text, rect: Sheet.rect(text, at: at)) }

    /// The name of a field has been read when its value scrolls in.
    func testAFormThatScrollsIn() async throws {
        nonisolated func top(_ frame: Int) -> CGFloat { 12 * CGFloat(min(max(0, frame - 20), 5)) }
        nonisolated func label(_ frame: Int) -> CGPoint { CGPoint(x: 40, y: 354 - top(frame)) }
        nonisolated func value(_ frame: Int) -> CGPoint { CGPoint(x: 40, y: 400 - top(frame)) }
        let outcome = try await assertCovered("a form", Film(frames: 60, draw: { context, frame, showing in
            Self.page(context, moved: top(frame), gap: 14...17)
            Sheet.write("Password", at: label(frame), in: context)
            if showing { Sheet.write("swordfish", at: value(frame), in: context) }
        }, lines: { frame in [Self.line("Password", label(frame)), Self.line("swordfish", value(frame))] }))
        XCTAssertEqual(outcome.findings.first?.kind, .secretAssignment)
    }

    /// Three digits are private because of the word beside them, and that because of the
    /// card above.
    func testTheCodeOfACard() async throws {
        let card = CGPoint(x: 140, y: 106), label = CGPoint(x: 40, y: 154), code = CGPoint(x: 140, y: 154)
        let outcome = try await assertCovered("a code", Film(frames: 80, findings: 2, draw: { context, frame, showing in
            Self.page(context, gap: 4...6)
            Sheet.write("CVV", at: label, in: context)
            guard showing else { return }
            Sheet.write("4111 1111 1111 1111", at: card, in: context)
            if frame >= 40 { Sheet.write("737", at: code, in: context) }
        }, lines: { [Self.line("4111 1111 1111 1111", card), Self.line("CVV", label)] + ($0 < 40 ? [] : [Self.line("737", code)]) }))
        XCTAssertEqual(outcome.findings.map(\.kind), [.creditCard, .cvv])
    }

    /// Someone prints a private key in a terminal, and goes on working. Its first line says
    /// what the others are, and is the first to go.
    func testAKeyInATerminal() async throws {
        var generator = SeededGenerator(seed: 11)
        let letters = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
        let body = (0..<7).map { row in String((0..<(row == 6 ? 21 : 52)).map { _ in letters.randomElement(using: &generator)! }) }
        let key = ["-----BEGIN OPENSSH PRI" + "VATE KEY-----"] + body + ["-----END OPENSSH PRI" + "VATE KEY-----"]
        let output = (0..<8).map { "file \($0 * 7_919 % 977) of the folder" } + ["cat id"] + key + (0..<30).map { "done with step \($0 * 31 % 97)" }
        /// How many lines were printed, and the window has room for 15.
        nonisolated func rows(_ frame: Int) -> [(text: String, at: CGPoint, isKey: Bool)] {
            let count = frame < 15 ? 9 : min(output.count, 18 + max(0, frame - 40) / 3), first = max(0, count - 15)
            return (first..<count).map { (output[$0], CGPoint(x: 30, y: 20 + CGFloat($0 - first) * 24), (9..<18).contains($0)) }
        }
        try await assertCovered("a key", Film(frames: 100, findings: 9, reads: 45, draw: { context, frame, showing in
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
            for row in rows(frame) where showing || !row.isKey { Sheet.write(row.text, at: row.at, in: context) }
        }, lines: { frame in rows(frame).map { Self.line($0.text, $0.at) } }))
    }

    /// Someone clicks "Show" at the far side of the window, twice.
    func testAValueThatIsShown() async throws {
        let label = CGPoint(x: 40, y: 154), value = CGPoint(x: 440, y: 154)
        nonisolated func isShown(_ frame: Int) -> Bool { (30..<48).contains(frame) || (90..<120).contains(frame) }
        try await assertCovered("shown", Film(frames: 135, draw: { context, frame, showing in
            Self.page(context)
            Sheet.write("Password", at: label, in: context)
            if showing, isShown(frame) { Sheet.write("swordfish", at: value, in: context) }
        }, lines: { frame in [Self.line("Password", label)] + (isShown(frame) ? [Self.line("swordfish", value)] : []) }))
    }

    /// Someone looks at the end of a table, and scrolls up to its head. By then the last
    /// rows have been out of sight for a while.
    func testATableWhoseHeadComesLast() async throws {
        nonisolated func top(_ frame: Int) -> CGFloat { 260 - 26 * CGFloat(min(max(0, frame - 20) / 2, 10)) }
        let words = ["swordfish", "sunflower", "lighthouse", "marmalade", "driftwood", "buttercup", "windmill", "paperclip", "snowflake", "honeycomb", "waterfall", "moonlight"]
        nonisolated func cells(_ frame: Int) -> [(text: String, at: CGPoint, isSecret: Bool)] {
            let head = [("User", 60.0), ("Password", 200), ("Role", 420)].map { ($0.0, CGPoint(x: $0.1, y: 20 - top(frame)), false) }
            return head + (0..<24).flatMap { row -> [(String, CGPoint, Bool)] in
                let y = 46 + 26 * CGFloat(row) - top(frame)
                return [("jane\(row)", CGPoint(x: 60, y: y), false), (words[row % 12] + (row < 12 ? "" : "s"), CGPoint(x: 200, y: y), true), ("viewer", CGPoint(x: 420, y: y), false)]
            }
        }
        let outcome = try await assertCovered("a table", Film(frames: 60, findings: 24, draw: { context, frame, showing in
            Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
            for cell in cells(frame) where showing || !cell.isSecret { Sheet.write(cell.text, at: cell.at, in: context) }
        }, lines: { frame in cells(frame).map { Self.line($0.text, $0.at) } }))
        XCTAssertGreaterThan(outcome.findings.filter { ($0.covers.first?.span.upperBound ?? 9) < 1.6 }.count, 6)
    }

    /// A form in one tab, and an article in another one. When the form is there again,
    /// only its value is read once more.
    func testAFormThatComesBack() async throws {
        let label = CGPoint(x: 40, y: 154), value = CGPoint(x: 440, y: 154)
        nonisolated func isForm(_ frame: Int) -> Bool { !(30..<75).contains(frame) }
        nonisolated func top(_ frame: Int) -> CGFloat { 16 * CGFloat(min(max(0, frame - 45), 12)) }
        let outcome = try await assertCovered("two tabs", Film(frames: 100, draw: { context, frame, showing in
            Self.page(context, seed: isForm(frame) ? 0 : 50, moved: isForm(frame) ? 0 : top(frame), gap: isForm(frame) ? 6...6 : 99...99)
            guard isForm(frame) else { return }
            Sheet.write("Password", at: label, in: context)
            if showing { Sheet.write("swordfish", at: value, in: context) }
        }, lines: { isForm($0) ? [Self.line("Password", label), Self.line("swordfish", value)] : [] }))
        XCTAssertEqual(outcome.findings.first?.covers.count, 2)
    }
}
