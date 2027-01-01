import AVFoundation
import XCTest

/// The pictures along the clip. They used to be loaded for the whole
/// recording, from its start, 400 at most: the zoomed timeline of a long take
/// showed pictures from another part of it, for good or until all were there.
@MainActor
final class TimelineThumbnailsTests: XCTestCase {
    private typealias Plan = TimelineThumbnailPlan
    private let hour = 3600.0

    // MARK: Which moments

    func testPicturesAreAsDenseAsTheyAreDrawnAndASmallZoomKeepsThem() {
        for spacing in [300, 60, 7.4, 0.25] {
            let step = Plan.step(duration: hour, spacing: spacing)
            XCTAssertLessThanOrEqual(step, spacing)
            XCTAssertGreaterThan(step, spacing / 2)
            XCTAssertEqual(log2(hour / step).truncatingRemainder(dividingBy: 1), 0, accuracy: 0.000_001)
        }
        XCTAssertEqual(Plan.step(duration: hour, spacing: 7), Plan.step(duration: hour, spacing: 4))
        for broken in [0, -1, .nan, .infinity] as [Double] {
            XCTAssertEqual(Plan.step(duration: hour, spacing: broken), hour, "\(broken)")
        }
    }

    func testEveryTileGetsAMomentWithinHalfAStep() {
        for step in [225, 7.03125, 0.10986328125] {
            for time in [0, 0.05, 1801.3, hour - 0.001, hour] {
                let moment = Plan.moment(for: time, step: step, duration: hour)
                XCTAssertEqual(moment, time, accuracy: step / 2 + 0.000_01)
                XCTAssertTrue((0...hour).contains(moment))
                XCTAssertEqual(Plan.time(of: moment).seconds, moment, "comes back from the movie as it was asked for")
            }
        }
    }

    func testOnlyWhatIsOnScreenIsLoadedFromTheMiddleOutwards() {
        let tiles = stride(from: 1750.0, to: 1850, by: 10).map { $0 }
        let step = Plan.step(duration: hour, spacing: 10)
        let missing = Plan.missing(for: tiles, step: step, duration: hour, loaded: [])
        XCTAssertEqual(missing.count, tiles.count)
        XCTAssertTrue(missing.allSatisfy { (1745...1845).contains($0) })
        let distances = missing.map { abs($0 - 1795) }
        XCTAssertEqual(distances, distances.sorted())
    }

    func testALoadedPictureIsNotAskedForAgain() {
        let step = Plan.step(duration: hour, spacing: 10)
        let tiles = [100.0, 110, 120], first = Plan.moment(for: 100, step: step, duration: hour)
        let missing = Plan.missing(for: tiles, step: step, duration: hour, loaded: [first])
        XCTAssertEqual(missing.count, 2)
        XCTAssertFalse(missing.contains(first))
        XCTAssertEqual(Plan.missing(for: [100, 100.01, 100.02], step: step, duration: hour, loaded: []).count, 1,
                       "three tiles that share a picture ask for it once")
        // Pictures from far away are no reason to leave one out.
        XCTAssertEqual(Plan.missing(for: [100], step: step, duration: hour, loaded: [50, 200]).count, 1)
        XCTAssertEqual(Plan.missing(for: [], step: step, duration: hour, loaded: []), [])
    }

    // MARK: The pictures

    /// Ten seconds that brighten from black to white.
    private func movie(in directory: URL) async throws -> URL {
        try await RecordingMediaFixture.mixedMovie(in: directory, frameCount: 300) { frame in
            let level = UInt8(min(255, frame * 255 / 299))
            let pixels = try RecordingMediaFixture.pixels()
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(level), CVPixelBufferGetDataSize(pixels))
            return pixels
        }
    }

    private func moment(of image: CGImage) throws -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel[1]) / 255 * 10
    }

    private func withThumbnails(_ test: (TimelineThumbnails, @escaping ([Double], Double, Int) async throws -> Void) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try await movie(in: directory)
        let lease = TemporaryMediaLease(url: url, cleanupQueue: DispatchQueue(label: "macshot.tests.thumbnails"))
        var onChange: () -> Void = {}
        let thumbnails = TimelineThumbnails(asset: AVURLAsset(url: url), lease: lease, duration: 10) { onChange() }
        defer { thumbnails.cancel() }
        /// Draws tiles at `times`, waits for the pictures they need, and
        /// sees that no others are loaded.
        try await test(thumbnails) { times, spacing, count in
            let loaded = self.expectation(description: "\(count) pictures")
            loaded.isInverted = count == 0
            var arrived = 0
            onChange = {
                arrived += 1
                if arrived == max(1, count) { loaded.fulfill() }
            }
            thumbnails.load(times, spacing: spacing, size: CGSize(width: 64, height: 64))
            await self.fulfillment(of: [loaded], timeout: count == 0 ? 0.3 : 20)
            XCTAssertEqual(arrived, count)
        }
    }

    func testTheRightPicturesAreThereWhereverTheTimelineIsScrolled() async throws {
        try await withThumbnails { thumbnails, load in
            XCTAssertNil(thumbnails.picture(at: 5))
            // The whole recording, then nearly the end of it, close up.
            try await load([1, 3, 5, 7, 9], 2, 5)
            let closeUp = [8.3, 8.5, 8.7, 8.9, 9.1]
            try await load(closeUp, 0.2, 5)
            for time in closeUp {
                XCTAssertEqual(try self.moment(of: XCTUnwrap(thumbnails.picture(at: time))), time, accuracy: 0.35, "\(time) s")
            }
            // Elsewhere the closest one stands in.
            XCTAssertEqual(try self.moment(of: XCTUnwrap(thumbnails.picture(at: 1))), 1, accuracy: 1.5)
            try await load(closeUp, 0.2, 0)
        }
    }

    /// Nothing moves on screen for four seconds, so the recording has no frame
    /// there. The closest one in time shows what came after.
    func testAStillStretchShowsWhatWasOnScreen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("still.mp4"), queue = DispatchQueue(label: "macshot.tests.still")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 64, height: 64, fps: 30,
                                               recordSystemAudio: false, recordMicAudio: false)
        for (second, level) in [(100, UInt8(80)), (104, 220)] {
            let pixels = try RecordingMediaFixture.pixels(red: level, green: level)
            XCTAssertTrue(queue.sync { writer.handleFrame(pixelBuffer: pixels, presentationTime: CMTime(value: CMTimeValue(second), timescale: 1)) })
        }
        writer.requestStop(atSourceTime: CMTime(value: 105, timescale: 1))
        try await writer.finish()

        let times = (0..<10).map { Double($0) / 2 + 0.25 }, loaded = expectation(description: "all of it")
        var arrived = 0
        let thumbnails = TimelineThumbnails(asset: AVURLAsset(url: url),
            lease: TemporaryMediaLease(url: url, cleanupQueue: queue), duration: 5) {
            arrived += 1
            if arrived == times.count { loaded.fulfill() }
        }
        defer { thumbnails.cancel() }
        thumbnails.load(times, spacing: 0.5, size: CGSize(width: 64, height: 64))
        await fulfillment(of: [loaded], timeout: 20)
        for time in times {
            let level = try moment(of: XCTUnwrap(thumbnails.picture(at: time)))
            XCTAssertEqual(level > 6, time > 4, "\(time) s: \(level)")
        }
    }

    func testOldPicturesMakeRoomButTheOnesOfTheWholeRecordingStay() async throws {
        try await withThumbnails { thumbnails, load in
            try await load([1, 4, 6, 9], 2.5, 4)
            // As if someone scrolled through all of it at the closest zoom.
            for screen in 0..<10 {
                try await load((0..<30).map { Double(screen * 30 + $0) / 30 + 0.003 }, 1.0 / 30, 30)
                XCTAssertLessThanOrEqual(thumbnails.count, TimelineThumbnails.limit + 4)
            }
            XCTAssertEqual(thumbnails.count, TimelineThumbnails.limit + 4)
            XCTAssertEqual(try self.moment(of: XCTUnwrap(thumbnails.picture(at: 9.9))), 9.9, accuracy: 0.2)
            // Dark levels read lower than they were written.
            XCTAssertGreaterThan(try self.moment(of: XCTUnwrap(thumbnails.picture(at: 0))), 0.2, "one of the whole recording's four")
        }
    }
}
