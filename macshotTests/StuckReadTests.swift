import AVFoundation
import XCTest

/// Reading an edited film, AVFoundation now and then stops for good. The read
/// is left behind, Cancel has to work, and a second try has to give the file.
final class StuckReadTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        SilentCompositor.silences = 0
    }
    override func tearDownWithError() throws {
        SilentCompositor.silences = 0
        try FileManager.default.removeItem(at: directory)
    }

    /// Never answers when it is asked for the sixth frame, the first
    /// `silences` times that happens: what the reader's caller sees is the
    /// same as when AVFoundation stops by itself.
    private final class SilentCompositor: NSObject, AVVideoCompositing {
        nonisolated(unsafe) private static var remaining = 0
        nonisolated private static let lock = NSLock()
        nonisolated static var silences: Int {
            get { lock.withLock { remaining } }
            set { lock.withLock { remaining = newValue } }
        }

        let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
        let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        nonisolated(unsafe) private var waiting: [AVAsynchronousVideoCompositionRequest] = []
        nonisolated private let own = NSLock()

        nonisolated func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
        nonisolated func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
            if abs(request.compositionTime.seconds - 5.0 / 30) < 0.001, Self.lock.withLock({
                guard Self.remaining > 0 else { return false }
                Self.remaining -= 1
                return true
            }) {
                own.withLock { waiting.append(request) }
                return
            }
            guard let id = request.sourceTrackIDs.first, let frame = request.sourceFrame(byTrackID: id.int32Value) else {
                request.finish(with: CocoaError(.fileReadCorruptFile)); return
            }
            request.finish(withComposedVideoFrame: frame)
        }
        nonisolated func cancelAllPendingVideoCompositionRequests() {
            let left = own.withLock { () -> [AVAsynchronousVideoCompositionRequest] in
                defer { waiting = [] }
                return waiting
            }
            for request in left { request.finishCancelledRequest() }
        }
    }

    /// Twenty frames at 30 fps that count themselves.
    private struct Film {
        let edit: AVMutableComposition
        let track: AVMutableCompositionTrack
        let composition: AVMutableVideoComposition
        var range: CMTimeRange { CMTimeRange(start: .zero, duration: edit.duration) }
    }

    @MainActor private func film() async throws -> Film {
        let source = AVURLAsset(url: try await ExportFixture.movie(in: directory, frames: 20))
        let edit = AVMutableComposition()
        let track = try XCTUnwrap(edit.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        track.naturalTimeScale = 60_000
        let picture = try XCTUnwrap(source.tracks(withMediaType: .video).first)
        try track.insertTimeRange(picture.timeRange, of: picture, at: .zero)
        let composition = try VideoCompositionRendering.scaleComposition(track: track, renderSize: picture.naturalSize,
                                                                         duration: edit.duration, frameDuration: CMTime(value: 1, timescale: 30))
        composition.customVideoCompositorClass = SilentCompositor.self
        return Film(edit: edit, track: track, composition: composition)
    }

    // MARK: The watch

    /// Reads that never come back until they are released.
    private final class HangingRead: @unchecked Sendable {
        let released = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        nonisolated(unsafe) private(set) var isReading = false
        nonisolated init() {}
        nonisolated func watched(limit: TimeInterval, isCancelled: @escaping @Sendable () -> Bool = { false }) -> WatchedReads {
            WatchedReads(limit: limit, isCancelled: isCancelled, read: {
                self.isReading = true
                XCTAssertEqual(self.released.wait(timeout: .now() + 30), .success, "nobody released the read")
                self.isReading = false
                return nil
            }, end: {
                XCTAssertFalse(self.isReading, "a reader isn't taken apart under a read")
                self.ended.signal()
            })
        }
    }

    func testAReadThatTakesTooLongIsLeftBehind() async {
        let hanging = HangingRead()
        var reads: WatchedReads? = hanging.watched(limit: 0.3)
        do {
            _ = try await MediaExportIO.perform { [reads] in _ = try reads?.next() }
            XCTFail("a read without an end isn't the end of the film")
        } catch { XCTAssertEqual(error as? MediaExportPump.ExportError, .stalled) }
        // Nothing is read any more, so nothing can hang again.
        XCTAssertThrowsError(try reads?.next()) { XCTAssertEqual($0 as? MediaExportPump.ExportError, .stalled) }
        reads = nil
        XCTAssertEqual(hanging.ended.wait(timeout: .now() + 0.5), .timedOut)
        // Should it come back after all, its reader goes too.
        hanging.released.signal()
        XCTAssertEqual(hanging.ended.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(hanging.ended.wait(timeout: .now() + 0.2), .timedOut, "once")
    }

    func testCancelLeavesAReadThatHangs() async {
        let hanging = HangingRead()
        let reads = hanging.watched(limit: 60, isCancelled: { true })
        defer { hanging.released.signal() }
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await MediaExportIO.perform { _ = try reads.next() }
            XCTFail("a cancelled read gives nothing")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertGreaterThan(ProcessInfo.processInfo.systemUptime - start, MediaExportPump.stuckReadLimit, "a slow read gets the time to end by itself")
    }

    /// The time between two reads is the caller's: a GIF's encoder may hold it up.
    func testOnlyAReadInProgressIsWatched() async throws {
        let reads = WatchedReads(limit: 0.3, read: { nil }, end: {})
        for _ in 0..<2 {
            XCTAssertNil(try reads.next())
            try await Task.sleep(nanoseconds: 800_000_000)
        }
    }

    // MARK: The files

    @MainActor func testAMovieThatGotStuckIsWrittenAgain() async throws {
        let film = try await film(), url = directory.appendingPathComponent("movie.mp4")
        let settings = VideoEncodingSettings.outputSettings(width: 320, height: 180, fps: 30, codec: .h264, quality: .medium)
        func job() -> VideoExportJob {
            let job = VideoExportJob(request: .init(asset: film.edit, videoTrack: film.track, audioTracks: [], composition: film.composition,
                                                    timeRange: film.range, outputURL: url, videoSettings: settings,
                                                    decodedSize: nil, outputTransform: .identity))
            job.stallLimits = (first: 0.5, second: 1)
            return job
        }
        SilentCompositor.silences = 1
        var restarts: [Int?] = []
        try await job().export(to: url, onRestart: { restarts.append($0) })
        XCTAssertEqual(restarts, [20])
        XCTAssertEqual(try ExportedMovie.read(url).frames().map(ExportedMovie.number), (0..<20).map { $0 % 16 })
        // Not for ever.
        try FileManager.default.removeItem(at: url)
        SilentCompositor.silences = 9
        do {
            try await job().export(to: url, onRestart: { restarts.append($0) })
            XCTFail("a film that can't be read isn't a file")
        } catch { XCTAssertEqual(error as? MediaExportPump.ExportError, .stalled) }
        XCTAssertEqual(restarts.count, 2)
        XCTAssertEqual(SilentCompositor.silences, 7, "each try asked once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor private func gif(_ film: Film, to url: URL) -> GIFExporter.Request {
        var request = GIFExporter.Request(asset: film.edit, videoTrack: film.track, composition: film.composition,
                                          timeRange: film.range, outputURL: url, sourceLease: nil)
        request.stallLimits = (first: 0.5, second: 1)
        return request
    }

    @MainActor func testAGIFThatGotStuckIsWrittenAgain() async throws {
        let film = try await film(), url = directory.appendingPathComponent("film.gif")
        SilentCompositor.silences = 1
        let restarted = expectation(description: "the GIF is started over")
        try await GIFExporter.export(gif(film, to: url), onRestart: { restarted.fulfill() })
        await fulfillment(of: [restarted], timeout: 0)
        XCTAssertEqual(try GIFTestMedia.decode(url).delays.reduce(0, +), 20.0 / 30, accuracy: 0.02)
        try FileManager.default.removeItem(at: url)
        SilentCompositor.silences = 9
        do {
            try await GIFExporter.export(gif(film, to: url))
            XCTFail("a film that can't be read isn't a file")
        } catch { XCTAssertEqual(error as? MediaExportPump.ExportError, .stalled) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("gif") }, [], "nothing half done is left")
    }

    /// Cancel had no effect while a read hung, and Quit waited with it.
    @MainActor func testAStuckGIFCanBeCancelled() async throws {
        let film = try await film(), cancellation = MediaExportCancellation()
        var request = gif(film, to: directory.appendingPathComponent("film.gif"))
        request.stallLimits = (first: 60, second: 60)
        SilentCompositor.silences = 1
        let export = Task { [request] in try await GIFExporter.export(request, cancellation: cancellation) }
        try await Task.sleep(nanoseconds: 500_000_000)
        cancellation.cancel()
        let cancelled = ProcessInfo.processInfo.systemUptime
        do {
            try await export.value
            XCTFail("a cancelled GIF isn't written")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - cancelled, MediaExportPump.stuckReadLimit + 3)
    }

    @MainActor func testAFrameThatGotStuckIsReadAgain() async throws {
        let film = try await film()
        let request = VideoFrameGrab.Request(asset: film.edit, videoTracks: [film.track], composition: film.composition,
                                             time: CMTime(value: 5, timescale: 30), pointSize: CGSize(width: 320, height: 180), isTransparent: false)
        SilentCompositor.silences = 1
        let image = try await VideoFrameGrab.image(request, stallLimits: (first: 0.5, second: 5))
        XCTAssertEqual(image.width, 320)
        SilentCompositor.silences = 9
        do {
            _ = try await VideoFrameGrab.image(request, stallLimits: (first: 0.5, second: 0.5))
            XCTFail("nothing was read")
        } catch { XCTAssertEqual(error as? MediaExportPump.ExportError, .stalled) }
    }
}
