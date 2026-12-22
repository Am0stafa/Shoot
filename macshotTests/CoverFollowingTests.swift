import AVFoundation
import XCTest

/// Following what a cover hides through a real movie, and what comes out of
/// the video that is made with it.
@MainActor
final class CoverFollowingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func follow(_ movie: URL, _ rect: CGRect, at time: Double, in span: ClosedRange<Double>, whileVisible: Bool = false) async throws -> CoverFollowing.Outcome {
        let request = CoverFollowing.Request(frames: try await MovieFrames.open(movie), rect: rect, time: time, span: span, whileVisible: whileVisible)
        return try await Task.detached { try CoverFollowing.run(request, cancellation: MediaExportCancellation()) { _ in } }.value
    }

    /// Put on it in one frame, a cover hides it in all of them, whatever the
    /// page and its window do.
    func testACoverPutOnceHidesItWhereverItGoes() async throws {
        let page = SecretPage(), seen = page.journeyInSight
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: SecretPage.journeyFrames) { context, frame, showing in
            page.draw(SecretPage.journey(frame), showing: showing, in: context)
        }
        for start in [seen[8], 40, 58] {
            let time = Double(start) / 30 + 0.01
            let outcome = try await follow(pair.secret.source.mediaURL, page.journeyPlace(start), at: time, in: 0...3, whileVisible: true)
            XCTAssertEqual(outcome.path.lost, [], "from frame \(start)")
            XCTAssertLessThan(outcome.span.lowerBound, Double(seen[0]) / 30 - 0.1, "it is there when it comes")
            XCTAssertGreaterThanOrEqual(outcome.span.lowerBound, Double(seen[0]) / 30 - 0.55)
            // Longer than it is in sight: the last of it is hardly anything.
            let last = Double(seen[seen.count - 1] + 1) / 30
            XCTAssertGreaterThan(outcome.span.upperBound, last + 0.1)
            XCTAssertLessThan(outcome.span.upperBound, last + 0.55)
            for frame in seen {
                let place = page.journeyPlace(frame, padding: 0)
                XCTAssertTrue(outcome.path.rect(at: Double(frame) / 30).insetBy(dx: -0.0001, dy: -0.0001).contains(place), "frame \(frame) from \(start)")
                XCTAssertLessThan(outcome.path.spot(at: Double(frame) / 30).height, place.height + 0.03, "frame \(frame): not larger than it has to be")
            }
            let cover = VideoCensorSegment(startTime: outcome.span.lowerBound, endTime: outcome.span.upperBound, style: .solid)
            cover.path = outcome.path
            for document in [pair.secret, pair.clean] { document.edit([.segments, .render]) { $0.censors = [cover] } }
            let result = try TwinFixture.differences(pair.secret, pair.clean)
            XCTAssertTrue(result.all.isEmpty, "from frame \(start): \(result.all.count) frames show some of it: \(result.all.prefix(4))")
        }
    }

    /// Someone looks at another page for a moment. The cover waits where it
    /// was, larger, says so, and goes on when the page is back.
    func testItWaitsWhereItWasWhileNobodyKnowsWhereItIs() async throws {
        let page = SecretPage(secretLine: 9), other = SecretPage(lines: 40, lineHeight: 34, fontSize: 21, secretLine: 3)
        func view(_ frame: Int) -> SecretPage.View { .init(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: CGFloat(frame < 40 ? 3 * min(frame, 20) : 60 + 4 * (frame - 40))) }
        let movie = try await TwinFixture.movie(in: directory, size: SecretPage.journeySize, frames: 60) { context, frame in
            if (25..<40).contains(frame) {
                other.draw(.init(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: 300), showing: true, in: context)
            } else {
                page.draw(view(frame), showing: true, in: context)
            }
        }
        func place(_ frame: Int) -> CGRect {
            let place = page.place(view(frame)).insetBy(dx: -4, dy: -4)
            return CGRect(x: place.minX / 640, y: place.minY / 400, width: place.width / 640, height: place.height / 400)
        }
        for start in [5, 50] {
            let outcome = try await follow(movie, place(start), at: Double(start) / 30 + 0.001, in: 0...2)
            XCTAssertEqual(outcome.span, 0...2)
            XCTAssertEqual(outcome.path.lost.count, 1)
            let lost = try XCTUnwrap(outcome.path.lost.first)
            XCTAssertEqual(lost.lowerBound, 25.0 / 30, accuracy: 0.002, "from \(start)")
            XCTAssertEqual(lost.upperBound, 40.0 / 30, accuracy: 0.002, "from \(start)")
            for frame in [0, 12, 24, 40, 47, 59] {
                XCTAssertTrue(outcome.path.rect(at: Double(frame) / 30).insetBy(dx: -0.0001, dy: -0.0001).contains(place(frame).insetBy(dx: 0.004, dy: 0.004)), "\(frame) from \(start)")
            }
            let waiting = outcome.path.spot(at: 31.0 / 30)
            XCTAssertTrue(waiting.insetBy(dx: 0.01, dy: 0.01).contains(place(start == 5 ? 24 : 40)), "larger than it was: \(waiting)")
            // Asked to go on only while it is in sight, half a second away is a pause.
            let visible = try await follow(movie, place(start), at: Double(start) / 30 + 0.001, in: 0...2, whileVisible: true)
            XCTAssertEqual(visible.span, 0...2)
        }
    }

    /// A take ends and another one begins, on another desktop.
    func testItNeverGoesPastAJoin() {
        XCTAssertEqual(CoverFollowing.span(0...10, around: 5, cuts: [0, 3, 7]), 3...6.998)
        XCTAssertEqual(CoverFollowing.span(4...6, around: 5, cuts: [0, 3, 7]), 4...6)
        XCTAssertEqual(CoverFollowing.span(0...10, around: 3, cuts: [3]), 3...10, "the first frame of a take is its own")
        XCTAssertEqual(CoverFollowing.span(0...10, around: 2.999, cuts: [3]), 0...2.998)
        XCTAssertEqual(CoverFollowing.span(0...10, around: 5, cuts: []), 0...10)
    }

    /// Going back through a movie gives the same frames, however little of it
    /// fits into memory at a time.
    func testReadingBackwardsGivesEveryFrameOnce() async throws {
        let times = (0..<50).map { Double($0) / 30 } + [4.0, 4.1, 9.5]
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 64, height: 64), times: times, frames: times.count) { context, index in
            context.setFillColor(CGColor(gray: CGFloat(index) / 60, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let frames = try await MovieFrames.open(movie)
        func level(_ plane: LumaPlane) -> UInt8 { withExtendedLifetime(plane) { plane.bytes[0] } }
        var forwards: [(Double, UInt8)] = []
        try frames.read(from: 0, to: 20, cancellation: MediaExportCancellation()) { pixels, time in
            forwards.append((time, level(try XCTUnwrap(LumaPlane(pixels)))))
            return true
        }
        XCTAssertEqual(forwards.count, times.count)
        XCTAssertEqual(Set(forwards.map(\.1)).count, times.count, "each frame is another one")
        for (memory, from, to) in [(200 << 20, 9.4, 0.5), (64 * 64 * 5, 9.4, 0.5), (64 * 64 * 5, 20, 0), (200 << 20, 9.55, 3.0), (200 << 20, 3.9, 2.0)] {
            var backwards: [(Double, UInt8)] = []
            try frames.readBackwards(from: from, to: to, memory: memory, cancellation: MediaExportCancellation()) { plane, time in
                backwards.append((time, level(plane)))
                return true
            }
            // The one that is up at the start counts from there.
            let inside = forwards.filter { $0.0 < from && $0.0 > to + 0.001 }, up = try XCTUnwrap(forwards.last { $0.0 <= to + 0.001 })
            let expected = [(to, up.1)] + inside
            XCTAssertEqual(backwards.reversed().map(\.1), expected.map(\.1), "\(memory) bytes, \(from) to \(to)")
            for (a, b) in zip(backwards.reversed(), expected) { XCTAssertEqual(a.0, b.0, accuracy: 0.001) }
        }
    }

    func testCancellingStopsAtOnce() async throws {
        let page = SecretPage(secretLine: 9)
        let movie = try await TwinFixture.movie(in: directory, size: SecretPage.journeySize, frames: 30) { context, frame in
            page.draw(.init(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: CGFloat(frame)), showing: true, in: context)
        }
        let request = CoverFollowing.Request(frames: try await MovieFrames.open(movie), rect: CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.2), time: 0, span: 0...1)
        let cancellation = MediaExportCancellation()
        do {
            _ = try await Task.detached { try CoverFollowing.run(request, cancellation: cancellation) { if $0 > 0.2 { cancellation.cancel() } } }.value
            XCTFail("it went on")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        // Nothing in the box, and nothing around it.
        let blank = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: 3) { context, _ in
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
        }
        let empty = CoverFollowing.Request(frames: try await MovieFrames.open(blank), rect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.05), time: 0, span: 0...0.1)
        do {
            _ = try await Task.detached { try CoverFollowing.run(empty, cancellation: MediaExportCancellation()) { _ in } }.value
            XCTFail("nothing there")
        } catch { XCTAssertTrue(error is CoverFollowing.FollowError, "\(error)") }
    }
}
