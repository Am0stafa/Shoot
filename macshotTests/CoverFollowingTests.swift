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

    /// - Parameter view: Where the page is in a frame; nil while another page
    ///   is in its place.
    private func pair(_ page: SecretPage, frames: Int, elsewhere: ((Int, Bool, CGContext) -> Void)? = nil,
                      _ view: (Int) -> SecretPage.View?) async throws -> (secret: VideoEditorDocument, clean: VideoEditorDocument) {
        let other = SecretPage(lines: 40, lineHeight: 34, fontSize: 21, secretLine: 3, secret: "nothing at all")
        return try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: frames) { context, frame, showing in
            if let view = view(frame) {
                page.draw(view, showing: showing, in: context)
            } else if let elsewhere {
                elsewhere(frame, showing, context)
            } else {
                other.draw(.init(window: Self.window, scroll: 300), showing: true, in: context)
            }
        }
    }

    private static let window = CGRect(x: 60, y: 50, width: 480, height: 300)

    private func box(_ page: SecretPage, _ view: SecretPage.View?) throws -> CGRect {
        let place = page.place(try XCTUnwrap(view)).insetBy(dx: -4, dy: -4), size = SecretPage.journeySize
        return CGRect(x: place.minX / size.width, y: place.minY / size.height, width: place.width / size.width, height: place.height / size.height)
    }

    /// Everything that the video shows is the same as if the secret had never
    /// been there.
    private func assertHidden(by outcome: CoverFollowing.Outcome, _ pair: (secret: VideoEditorDocument, clean: VideoEditorDocument), _ name: String,
                              line: UInt = #line) throws {
        let cover = VideoCensorSegment(startTime: outcome.span.lowerBound, endTime: outcome.span.upperBound, style: .solid)
        cover.path = outcome.path
        for document in [pair.secret, pair.clean] { document.edit([.segments, .render]) { $0.censors = [cover] } }
        let result = try TwinFixture.differences(pair.secret, pair.clean)
        XCTAssertGreaterThan(result.frames, 30, line: line)
        XCTAssertTrue(result.all.isEmpty, "\(name): \(result.all.count) of \(result.frames) frames show some of it: \(result.all.prefix(4))", line: line)
    }

    /// The line is cut off by the edge of the frame in which somebody puts a box on it.
    /// Nobody can see there how far it goes on.
    func testALineThatTheEdgeOfTheFrameCutsOff() async throws {
        let page = SecretPage(secretLine: 20), size = SecretPage.journeySize
        func view(_ frame: Int) -> SecretPage.View { .init(window: CGRect(x: 60, y: 50, width: 480, height: 420), scroll: 5 * CGFloat(max(0, frame - 10)) + start) }
        // Nine rows of it are in sight at first.
        let start = page.secret.minY + SecretPage.titleBar + 50 - size.height + 9
        let pair = try await pair(page, frames: 50) { view($0) }, visible = try XCTUnwrap(page.visible(view(0), in: size))
        XCTAssertEqual(visible.height, 9)
        let drawn = CGRect(x: (visible.minX - 4) / size.width, y: (visible.minY - 4) / size.height, width: (visible.width + 8) / size.width, height: 1 - (visible.minY - 4) / size.height)
        try assertHidden(by: try await follow(pair.secret.source.mediaURL, drawn, at: 0.1, in: 0...1.7), pair, "from the bottom")
    }

    /// Someone looks something up on another page, for as long as it takes. The
    /// page comes back with only a few rows of the secret in sight, and scrolls
    /// on after a moment. "While visible" must not end before that.
    func testItIsHiddenAgainWhenItsPageComesBack() async throws {
        let page = SecretPage()
        func view(_ frame: Int) -> SecretPage.View? {
            switch frame {
            case ..<15: return .init(window: Self.window, scroll: CGFloat(100 + 2 * frame))
            case 65..<100: return .init(window: Self.window, scroll: CGFloat(52 + 3 * min(max(0, frame - 70), 19)))
            default: return nil
            }
        }
        let pair = try await pair(page, frames: 130, view)
        for start in [5, 95] {
            for whileVisible in [true, false] {
                let name = "from frame \(start)\(whileVisible ? ", while visible" : "")"
                let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(start)), at: Double(start) / 30 + 0.001, in: 0...130.0 / 30, whileVisible: whileVisible)
                let gap = try XCTUnwrap(outcome.path.lost.first, name)
                XCTAssertEqual(gap.lowerBound, 0.5, accuracy: 0.002, name)
                XCTAssertEqual(gap.upperBound, 65.0 / 30, accuracy: 0.002, "\(name): known from the first frame in which some of it is back")
                if whileVisible {
                    XCTAssertEqual(outcome.path.lost.count, 1, name)
                    XCTAssertEqual(outcome.span.lowerBound, 0, name)
                    XCTAssertGreaterThan(outcome.span.upperBound, 100.0 / 30 + 0.1, "\(name): not before the last time it shows")
                    XCTAssertLessThan(outcome.span.upperBound, 100.0 / 30 + 0.55, name)
                } else {
                    XCTAssertEqual(outcome.span, 0...130.0 / 30, name)
                    XCTAssertEqual(outcome.path.lost.count, 2, "\(name): and it is gone at the end")
                }
                // It waits, and is no larger than it has to be when it knows.
                XCTAssertTrue(outcome.path.rect(at: 1).contains(try box(page, view(14)).insetBy(dx: 0.001, dy: 0.001)), name)
                XCTAssertLessThan(outcome.path.spot(at: 80.0 / 30).height, 0.08, name)
                try assertHidden(by: outcome, pair, name)
            }
        }
    }

    /// Looking through whole frames takes a while, so not every one is searched.
    /// The page comes back right after a search, and then nothing moves any more.
    func testAPageThatComesBackBetweenTwoSearches() async throws {
        let page = SecretPage(), away = SecretPage(lines: 40, lineHeight: 34, fontSize: 21, secretLine: 3, secret: "nothing at all")
        func view(_ frame: Int) -> SecretPage.View? {
            (10..<14).contains(frame) || (31..<34).contains(frame) ? nil : .init(window: Self.window, scroll: frame < 14 ? 120 : frame < 34 ? 190 : 250)
        }
        let pair = try await pair(page, frames: 50, elsewhere: { frame, _, context in
            // Something moves there, too.
            away.draw(.init(window: Self.window, scroll: CGFloat(300 + 40 * (frame % 10))), showing: true, in: context)
        }, view)
        for start in [3, 25, 45] {
            let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(start)), at: Double(start) / 30 + 0.001, in: 0...50.0 / 30, whileVisible: true)
            XCTAssertEqual(outcome.span, 0...50.0 / 30, "from \(start)")
            XCTAssertEqual(outcome.path.lost.count, 2, "from \(start)")
            for (lost, frames) in zip(outcome.path.lost, [10...14, 31...34]) {
                XCTAssertEqual(lost.lowerBound, Double(frames.lowerBound) / 30, accuracy: 0.002, "from \(start)")
                XCTAssertEqual(lost.upperBound, Double(frames.upperBound) / 30, accuracy: 0.002, "from \(start)")
            }
            try assertHidden(by: outcome, pair, "from \(start)")
        }
    }

    /// An inbox shows the same address in many rows. While the covered one is
    /// out of sight, another one doesn't take its place, or the box would stay
    /// there when it comes back.
    func testRowsThatShowTheSameText() async throws {
        let page = SecretPage(copies: [3, 8, 16, 20, 23, 27, 30, 34])
        func view(_ frame: Int) -> SecretPage.View {
            let away = CGFloat(min(max(0, frame - 10), 20)), back = CGFloat(min(max(0, frame - 60), 20))
            return .init(window: Self.window, scroll: 150 + 21 * away - 21 * back)
        }
        let pair = try await pair(page, frames: 100) { view($0) }
        for (start, whileVisible) in [(2, true), (2, false), (95, true)] {
            let name = "from \(start)\(whileVisible ? ", while visible" : "")"
            let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(start)), at: Double(start) / 30 + 0.001, in: 0...100.0 / 30, whileVisible: whileVisible)
            XCTAssertEqual(outcome.span, 0...100.0 / 30, name)
            for frame in [0, 9, 80, 99] {
                XCTAssertLessThan(outcome.path.spot(at: Double(frame) / 30 + 0.001).height, 0.08, "\(name): only the one row in frame \(frame)")
            }
            try assertHidden(by: outcome, pair, name)
        }
    }

    /// The same address on another page. Nobody knows whether that is the one
    /// the user meant, so it is hidden and marked, and the first one is hidden
    /// again when it is back.
    func testTheSameTextOnAnotherPage() async throws {
        let page = SecretPage(), other = SecretPage(lines: 40, lineHeight: 34, secretLine: 9)
        func view(_ frame: Int) -> SecretPage.View? {
            (15..<50).contains(frame) ? nil : .init(window: Self.window, scroll: frame < 15 ? 100 : CGFloat(120 + 4 * min(frame - 50, 10)))
        }
        let pair = try await pair(page, frames: 80, elsewhere: { frame, showing, context in
            other.draw(.init(window: Self.window, scroll: CGFloat(200 - 2 * min(frame - 15, 20))), showing: showing, in: context)
        }, view)
        for start in [4, 75] {
            let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(start)), at: Double(start) / 30 + 0.001, in: 0...80.0 / 30, whileVisible: true)
            XCTAssertEqual(outcome.span, 0...80.0 / 30, "from \(start)")
            XCTAssertEqual(outcome.path.lost.count, 1, "from \(start)")
            XCTAssertEqual(outcome.path.lost.first?.lowerBound ?? 0, 0.5, accuracy: 0.04, "from \(start)")
            XCTAssertEqual(outcome.path.lost.first?.upperBound ?? 0, 50.0 / 30, accuracy: 0.04, "from \(start)")
            try assertHidden(by: outcome, pair, "from \(start)")
        }
    }

    /// The text is right under the title bar, which stays when another page is
    /// opened. That doesn't mean that its page is still there.
    func testAPageThatGoesFromUnderItsTitleBar() async throws {
        let page = SecretPage()
        func view(_ frame: Int) -> SecretPage.View? {
            (20..<50).contains(frame) ? nil : .init(window: Self.window, scroll: page.secret.minY - (frame < 20 ? 5 : 125))
        }
        let pair = try await pair(page, frames: 80, view)
        for start in [4, 70] {
            for whileVisible in [true, false] {
                let name = "from \(start)\(whileVisible ? ", while visible" : "")"
                let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(start)), at: Double(start) / 30 + 0.001, in: 0...80.0 / 30, whileVisible: whileVisible)
                XCTAssertEqual(outcome.span, 0...80.0 / 30, name)
                XCTAssertEqual(outcome.path.lost.count, 1, name)
                XCTAssertEqual(outcome.path.lost.first?.lowerBound ?? 0, 20.0 / 30, accuracy: 0.002, name)
                XCTAssertEqual(outcome.path.lost.first?.upperBound ?? 0, 50.0 / 30, accuracy: 0.002, name)
                try assertHidden(by: outcome, pair, name)
            }
        }
    }

    /// The first rows of it look out over the bottom of its window when a small
    /// window opens over them that shows the same address. When that closes, the
    /// same rows are there again, and never all of them.
    func testAWindowThatShowsTheSameTextOpensOverIt() async throws {
        let page = SecretPage(), card = SecretPage(width: 230, lines: 3, secretLine: 0)
        func view(_ frame: Int) -> SecretPage.View { .init(window: Self.window, scroll: 124 - 6 * CGFloat(min(max(0, frame - 8), 12))) }
        let rest = try XCTUnwrap(page.visible(view(30), in: SecretPage.journeySize))
        XCTAssertLessThan(rest.height, 14, "only some of it")
        let over = SecretPage.View(window: CGRect(x: 105, y: rest.minY - 6, width: 230, height: 90))
        XCTAssertFalse(card.place(over).intersects(rest))
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: 90) { context, frame, showing in
            page.draw(view(frame), showing: showing, in: context)
            if (30..<60).contains(frame) { card.drawWindow(over, showing: showing, in: context) }
        }
        for whileVisible in [true, false] {
            let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(3)), at: 0.101, in: 0...3, whileVisible: whileVisible)
            XCTAssertEqual(outcome.span, 0...3)
            XCTAssertEqual(outcome.path.lost, [], "its page was there all the time")
            XCTAssertLessThan(outcome.path.spot(at: 1.7).height, 0.08, "only the one that is in sight")
            try assertHidden(by: outcome, pair, "under a window")
        }
    }

    /// One page fades into another one that shows the same address elsewhere,
    /// and back. For a moment it is in both places, faintly.
    func testPagesThatFadeIntoEachOther() async throws {
        let page = SecretPage(), other = SecretPage(lines: 40, lineHeight: 34, secretLine: 9)
        let first = SecretPage.View(window: Self.window, scroll: 120), second = SecretPage.View(window: Self.window, scroll: 60)
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: 130) { context, frame, showing in
            page.draw(first, showing: showing, in: context)
            let share = CGFloat(min(max(0, min(frame - 25, 107 - frame)), 12)) / 12
            guard share > 0 else { return }
            context.saveGState()
            context.setAlpha(share)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            other.draw(second, showing: showing, in: context)
            context.endTransparencyLayer()
            context.restoreGState()
        }
        for (start, box) in [(5, try box(page, first)), (50, try box(other, second)), (125, try box(page, first))] {
            let outcome = try await follow(pair.secret.source.mediaURL, box, at: Double(start) / 30 + 0.001, in: 0...130.0 / 30, whileVisible: true)
            XCTAssertEqual(outcome.span, 0...130.0 / 30, "from \(start)")
            for time in [0.2, 2.2, 4.2] { XCTAssertLessThan(outcome.path.spot(at: time).height, 0.08, "from \(start): only where it is at \(time)") }
            // Nobody knows where the one with the box was meanwhile.
            XCTAssertEqual(outcome.path.lost.count, start == 50 ? 2 : 1, "from \(start)")
            try assertHidden(by: outcome, pair, "from \(start)")
        }
    }

    /// A few rows of the secret are in sight when the page goes away, and the
    /// same ones when it is back. It is never in sight as a whole again.
    func testAPageThatIsBackAsItWasLeft() async throws {
        let page = SecretPage()
        func view(_ frame: Int) -> SecretPage.View? {
            (30..<70).contains(frame) || frame >= 90 ? nil : .init(window: Self.window, scroll: CGFloat(110 - 5 * min(max(0, frame - 10), 11)))
        }
        XCTAssertLessThan(try XCTUnwrap(page.visible(view(29)!, in: SecretPage.journeySize)).height, 16, "only some of it")
        let pair = try await pair(page, frames: 130, view)
        let outcome = try await follow(pair.secret.source.mediaURL, box(page, view(3)), at: 0.101, in: 0...130.0 / 30, whileVisible: true)
        XCTAssertGreaterThan(outcome.span.upperBound, 3.1)
        XCTAssertLessThan(outcome.span.upperBound, 3.55)
        XCTAssertEqual(outcome.path.lost.count, 1)
        XCTAssertEqual(outcome.path.lost.first?.upperBound ?? 0, 70.0 / 30, accuracy: 0.002)
        try assertHidden(by: outcome, pair, "back as it was left")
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
        } catch { XCTAssertTrue(error is CoverFollowingError, "\(error)") }
    }
}
