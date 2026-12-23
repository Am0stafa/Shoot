import AVFoundation
import XCTest

/// The frame that the paused preview shows is the one a box is followed from.
/// The preview draws on a fixed grid while it plays, and a take's frames have
/// times of their own, so the playhead can already be at the next one.
@MainActor
final class VideoShownFrameTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let count = 48
    /// Frames that start 12 ms after the preview's.
    private static let late = [0] + (0..<count - 1).map { Double($0) / 30 + 0.012 }
    /// As a screen that changes now and then is recorded.
    private static let uneven = (1..<count).reduce(into: [0.0]) { times, index in
        times.append(times[index - 1] + [0.011, 0.05, 0.0171, 0.0333, 0.0843, 0.0171][index % 6])
    }

    /// Every frame has a gray of its own.
    private func numbered(_ times: [Double]) async throws -> VideoEditorDocument {
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 64, height: 64), times: times, frames: times.count) { context, index in
            let gray = CGFloat(index) / CGFloat(Self.count)
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.frame.enabled = false
        }
        return document
    }

    /// The number of the frame that a player shows, once it has settled.
    private func picture(_ playback: VideoEditorPlayback, _ output: AVPlayerItemVideoOutput) async throws -> Int {
        let item = try XCTUnwrap(playback.player.currentItem), deadline = ProcessInfo.processInfo.systemUptime + 10
        var last: UInt8?, unchanged = 0
        while unchanged < 4 {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(nanoseconds: 15_000_000)
            guard let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let gray = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)[CVPixelBufferGetBytesPerRow(buffer) * 30 + 120]
            unchanged = gray == last ? unchanged + 1 : 0
            last = gray
        }
        return Int((Double(last ?? 0) / 255 * Double(Self.count)).rounded())
    }

    /// The number of the frame that following starts with.
    private func first(of frames: MovieFrames, from time: Double) throws -> Int {
        var number = -1
        try frames.read(from: time, to: time + 0.001, cancellation: MediaExportCancellation()) { pixels, _ in
            let plane = try XCTUnwrap(LumaPlane(pixels))
            number = withExtendedLifetime(plane) { Int(((Double(plane.bytes[0]) - 16) / 219 * Double(Self.count)).rounded()) }
            return false
        }
        return number
    }

    func testFollowingStartsWithTheFrameInThePicture() async throws {
        for (name, times) in [("late", Self.late), ("uneven", Self.uneven)] {
            for isCut in [false, true] {
                let document = try await numbered(times), frames = try await MovieFrames.open(document.source.mediaURL)
                // Longer than the recording: the playhead is always in it.
                let cover = VideoCensorSegment(startTime: 0, endTime: 60, rect: CGRect(x: 0.7, y: 0.7, width: 0.2, height: 0.2))
                document.edit([.render, .segments, .timing]) { project in
                    project.censors = [cover]
                    if isCut { project.cuts = [VideoCutSegment(startTime: 0.41, endTime: 0.633)] }
                }
                let playback = VideoEditorPlayback(document: document)
                defer { playback.tearDown() }
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                try XCTUnwrap(playback.player.currentItem).add(output)
                func check(_ what: String, line: UInt = #line) async throws {
                    let shown = try await picture(playback, output)
                    let start = playback.startOfFollowing(cover, takeStarts: document.takeStarts)
                    XCTAssertEqual(try first(of: frames, from: start), shown,
                                   "\(name), \(what), playhead at \(playback.currentSourceTime), following from \(start)", line: line)
                }
                // A frame's very start, and a hair before and after it.
                for time in [times[11], times[22], times[17] - 0.000_01, times[17] + 0.000_01, 0.3, 0.7, 0.45, 0.6] {
                    playback.seek(toSource: time)
                    try await check("after a seek")
                }
                for (index, start) in [0.05, 0.12, 0.2, 0.31, 0.7, 0.8].enumerated() {
                    playback.seek(toSource: start)
                    _ = try await picture(playback, output)
                    playback.play()
                    try await Task.sleep(nanoseconds: UInt64(90 + 37 * index) * 1_000_000)
                    playback.pause()
                    try await check("after playing")
                    // An edit draws the frame at the playhead itself.
                    document.edit([.render]) { $0.censors[0].rect.origin.x -= 0.01 }
                    try await check("after an edit")
                }
            }
        }
    }

    /// With the playhead in a part that is cut out, the picture is the frame
    /// after the cut, or the one before it when nothing comes after. A box that
    /// was put right there is followed from there, also when that is outside of
    /// its item.
    func testAPlayheadInACutFollowsFromTheFrameThatShows() async throws {
        let page = SecretPage(secretLine: 9)
        func view(_ index: Int) -> SecretPage.View { .init(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: CGFloat(index * 4)) }
        func place(_ index: Int) -> CGRect {
            let place = page.place(view(index))
            return CGRect(x: place.minX / 640, y: place.minY / 400, width: place.width / 640, height: place.height / 400)
        }
        let times = Array(Self.late.prefix(36))
        let movie = try await TwinFixture.movie(in: directory, size: SecretPage.journeySize, times: times, frames: times.count) { context, index in
            page.draw(view(index), showing: true, in: context)
        }
        let cases = [(cut: 0.41...0.75, playhead: 0.65, picture: 0.75, item: 0.6...1.1), (cut: 0.7...2, playhead: 0.95, picture: 0.7, item: 0.9...1.1)]
        for (index, (cut, playhead, picture, item)) in cases.enumerated() {
            let document = try await ExportFixture.document(movie, in: directory.appendingPathComponent("\(index)"))
            let cover = VideoCensorSegment(startTime: item.lowerBound, endTime: item.upperBound, style: .solid)
            document.edit([.render, .segments, .timing]) { project in
                project.cuts = [VideoCutSegment(startTime: cut.lowerBound, endTime: min(cut.upperBound, document.duration))]
                project.censors = [cover]
            }
            let playback = VideoEditorPlayback(document: document)
            defer { playback.tearDown() }
            playback.seek(toSource: playhead)
            let start = playback.startOfFollowing(cover, takeStarts: [])
            XCTAssertEqual(start, picture, accuracy: 0.001)
            XCTAssertEqual(playback.startOfFollowing(cover, takeStarts: [(playhead + picture) / 2]), playhead, accuracy: 0.000_01, "never in another take")
            let shown = try XCTUnwrap(times.lastIndex { $0 <= start })
            document.edit([.render]) { $0.censors[0].rect = place(shown).insetBy(dx: -0.006, dy: -0.01) }

            let follower = VideoCoverFollower(document: document), done = expectation(description: "followed")
            follower.onFinish = { _, outcome in
                guard case .followed(let result) = outcome else { return XCTFail("\(outcome)") }
                XCTAssertEqual(result, .init(span: item, reach: .item), "its edges stay")
                done.fulfill()
            }
            follower.follow(cover.id, from: start, reach: .item)
            await fulfillment(of: [done], timeout: 100)
            for (index, time) in times.enumerated() where item.contains(time) {
                XCTAssertTrue(document.project.censors[0].place(at: time).insetBy(dx: -0.0001, dy: -0.0001).contains(place(index)), "\(cut), frame \(index)")
            }
        }
    }
}
