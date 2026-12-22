import AVFoundation
import XCTest

/// Pictures of a recording that don't come out of the compositor hide what the
/// finished video hides: those on the timeline and the frame to draw on.
@MainActor
final class CoveredPicturesTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let size = CGSize(width: 640, height: 400), frames = 60

    /// Scrolls the secret through the window from one end to the other.
    private nonisolated static func view(_ frame: Int) -> SecretPage.View {
        SecretPage.View(window: CGRect(x: 40, y: 20, width: 520, height: 340), scroll: CGFloat(7 * frame))
    }

    private func cover(_ page: SecretPage, style: VideoCensorSegment.Style = .solid) throws -> VideoCensorSegment {
        let seen = (0..<Self.frames).filter { page.visible(Self.view($0), in: Self.size) != nil }
        let first = try XCTUnwrap(seen.first), last = try XCTUnwrap(seen.last)
        XCTAssertLessThan(last, Self.frames - 1)
        let censor = VideoCensorSegment(startTime: max(0, Double(first) / 30 - 0.1), endTime: Double(last + 1) / 30 + 0.1, style: style)
        censor.path = VideoCensorPath(keys: seen.map { frame in
            let place = page.place(Self.view(frame)).insetBy(dx: -4, dy: -4)
            return .init(time: Double(frame) / 30, rect: CGRect(x: place.minX / Self.size.width, y: place.minY / Self.size.height,
                                                                width: place.width / Self.size.width, height: place.height / Self.size.height))
        })
        return censor
    }

    func testTheTimelineShowsNothingThatIsCovered() async throws {
        let page = SecretPage(secretLine: 14)
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: Self.frames) { context, frame, showing in
            page.draw(Self.view(frame), showing: showing, in: context)
        }
        let documents = [pair.secret, pair.clean]
        let timelines = documents.map { document -> VideoTimelineView in
            let timeline = VideoTimelineView(document: document)
            let width = VideoTimelineView.leadingInset + 1200 + VideoTimelineView.trailingInset
            timeline.fitWidth = width
            timeline.setFrameSize(NSSize(width: width, height: 300))
            return timeline
        }
        defer { timelines.forEach { $0.tearDown() } }
        // Every picture there is room for.
        for timeline in timelines { timeline.requestThumbnailsIfNeeded() }
        var waited = 0, still = 0, counts = [0, 0]
        while still < 6, waited < 600 {
            try await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
            let now = timelines.map(\.thumbnails.count)
            still = now == counts && now[0] >= 10 && now[0] == now[1] ? still + 1 : 0
            counts = now
        }
        func pictures() throws -> [CGImage] {
            try timelines.map { timeline in
                let clip = NSRect(x: 0, y: 0, width: timeline.bounds.width, height: 110)
                let bitmap = try XCTUnwrap(timeline.bitmapImageRepForCachingDisplay(in: clip))
                timeline.cacheDisplay(in: clip, to: bitmap)
                return try XCTUnwrap(bitmap.cgImage)
            }
        }
        let open = try pictures()
        XCTAssertNotNil(try TwinFixture.difference(open[0], open[1]), "the pictures show the secret without the cover")
        for style in [VideoCensorSegment.Style.solid, .blur, .pixelate] {
            let cover = try cover(page, style: style)
            for document in documents { document.edit([.segments, .render]) { $0.censors = [cover] } }
            let covered = try pictures()
            XCTAssertNil(try TwinFixture.difference(covered[0], covered[1]), "\(style)")
            XCTAssertNotNil(try TwinFixture.difference(open[1], covered[1]), "\(style): black boxes")
        }
    }

    /// A picture that stands for a moment in a long still frame.
    func testAPictureOfALongFrameIsCoveredFromWhereTheCoverStarts() throws {
        let censor = VideoCensorSnapshot(VideoCensorSegment(startTime: 4, endTime: 6, rect: CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.25)))
        func covered(shown: Double, for time: Double) throws -> Int {
            let context = SecretPage.context(80, 40)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
            VideoCensorSnapshot.paint([censor], over: CGRect(x: 0, y: 0, width: 80, height: 40), shown: shown, for: time, in: context)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt32.self)
            return (0..<80 * 40).filter { bytes[$0] & 0xFF == 0 }.count
        }
        XCTAssertEqual(try covered(shown: 1, for: 3), 0)
        XCTAssertGreaterThanOrEqual(try covered(shown: 1, for: 5), 200)
        XCTAssertGreaterThanOrEqual(try covered(shown: 5, for: 7), 200)
        XCTAssertGreaterThanOrEqual(try covered(shown: 6.03, for: 6.2), 200, "a cover is on the frame at its end")
        XCTAssertEqual(try covered(shown: 6.5, for: 7), 0)
    }

    /// A drawing can keep a piece of the frame it is drawn on, and lies above
    /// what covers it in the video.
    func testTheFrameToDrawOnIsCovered() async throws {
        let page = SecretPage(secretLine: 14), view = Self.view(20)
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: Self.frames) { context, frame, showing in
            page.draw(Self.view(frame), showing: showing, in: context)
        }
        let documents = [pair.secret, pair.clean]
        func frames() async throws -> [CGImage] {
            var frames: [CGImage] = []
            for document in documents { frames.append(try await VideoEditorExporter(document: document).recordingPicture(at: 20.0 / 30)) }
            return frames
        }
        let open = try await frames()
        XCTAssertNotNil(try TwinFixture.difference(open[0], open[1]), "it shows the secret without the cover")
        for style in [VideoCensorSegment.Style.solid, .blur, .pixelate] {
            let cover = try cover(page, style: style)
            for document in documents { document.edit([.segments, .render]) { $0.censors = [cover] } }
            let covered = try await frames()
            XCTAssertEqual(covered[0].width, open[0].width)
            if style == .solid { XCTAssertNil(try TwinFixture.difference(covered[0], covered[1])) }
            // What isn't covered is what it was. While it moves, the cover is
            // everywhere it is within a frame, or two by a hair.
            let changed = try XCTUnwrap(TwinFixture.difference(open[0], covered[0]))
            XCTAssertTrue(page.place(view).insetBy(dx: -4 - 2, dy: -4 - 2 * 7 - 2).contains(changed), "\(style): \(changed) \(page.place(view))")
        }
    }
}
