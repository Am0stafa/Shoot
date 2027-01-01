import AVFoundation
import XCTest

/// "Fit under": the file that is published is under the limit, or the export
/// fails and says so.
@MainActor
final class VideoExportSizeLimitTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func size(_ url: URL) throws -> Int64 {
        Int64(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int))
    }

    /// Makes a movie larger without changing what plays: a box readers skip.
    nonisolated private static func pad(_ url: URL, by bytes: Int) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        var box = Data(count: bytes)
        for (index, byte) in [UInt8](withUnsafeBytes(of: UInt32(bytes).bigEndian, Array.init) + Array("free".utf8)).enumerated() {
            box[index] = byte
        }
        try file.write(contentsOf: box)
    }

    private final class Tries: @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var sizes: [Int64] = []
        nonisolated func add(_ size: Int64) -> Int { lock.withLock { sizes.append(size); return sizes.count } }
        nonisolated var all: [Int64] { lock.withLock { sizes } }
    }

    /// Saves like the editor does: into a staging file that replaces the
    /// destination once it is complete.
    private func save(_ job: VideoExportJob, to destination: URL, onRetry: @MainActor (Int?) -> Void = { _ in }) async throws {
        let save = try AtomicMediaSave(destinationURL: destination)
        try await job.export(to: save.stagingURL, onRetry: onRetry)
        try await MediaExportIO.perform { try save.commit() }
    }

    // MARK: Real files

    /// Noise is the worst there is: an encoder at its coarsest writes three
    /// times the bitrate it was given.
    func testNoiseFitsUnderTheLimit() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1280, height: 720), frames: 60, tones: [440]) {
            ExportFixture.noise($0, in: $1)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        let exporter = VideoEditorExporter(document: document)
        for (format, limits) in [(VideoExportFormat.mp4, [3, 1]), (.hevc, [2])] where VideoExportFormat.available.contains(format) {
            for limit in limits {
                var settings = VideoExportSettings()
                settings.format = format
                settings.sizeLimit = limit
                let destination = directory.appendingPathComponent("\(format) \(limit).mp4")
                let forecast = exporter.forecast(settings)
                var retries = 0
                try await save(try exporter.mp4Job(settings, outputURL: destination), to: destination) { _ in retries += 1 }
                let bytes = try size(destination)
                XCTAssertLessThanOrEqual(bytes, Int64(limit) * 1_000_000, "\(format)")
                // A file far under the limit gave up more than it had to.
                XCTAssertGreaterThan(bytes, Int64(limit) * 400_000, "\(format), \(limit) MB, \(retries) retries")
                XCTAssertLessThanOrEqual(retries, 1)
                let file = try ExportedMovie.read(destination)
                XCTAssertEqual(file.duration, 2, accuracy: 0.001)
                XCTAssertEqual(file.audio.count, 1)
                XCTAssertEqual(file.size.width / file.size.height, 16.0 / 9, accuracy: 0.02, "never stretched")
                if retries == 0 {
                    XCTAssertEqual(file.size, forecast.size, "the panel said so before")
                    XCTAssertEqual(Double(file.frameTimes.count) / 2, try XCTUnwrap(forecast.framesPerSecond), accuracy: 0.5)
                }
            }
        }
    }

    /// A minute of scrolling text under 10 MB, as for GitHub: it stays as
    /// large as it was and can be read.
    func testAScreenRecordingUnderALimitStaysReadable() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1920, height: 1080), frames: 150) {
            ExportFixture.text($0, in: $1, lineHeight: 28, speed: 3)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let destination = directory.appendingPathComponent("text.mp4")
        let forecast = VideoEditorExporter(document: document).forecast(settings)
        XCTAssertNil(forecast.problem)
        try await save(try VideoEditorExporter(document: document).mp4Job(settings, outputURL: destination), to: destination)
        XCTAssertLessThanOrEqual(try size(destination), 1_000_000)
        let file = try ExportedMovie.read(destination)
        XCTAssertEqual(file.duration, 5, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(file.size.width, 1280)
    }

    /// The panel says before the export that text gets small. This quiet
    /// minute stays sharp at a third of its size, and is still too small.
    func testALimitThatMakesTextTooSmallSaysSo() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1920, height: 1080), frames: 4)
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .segments, .render]) { project in
            project.freezes = [0.04, 0.08].map { VideoFreezeSegment(atTime: $0, holdDuration: VideoFreezeSegment.maxHoldDuration) }
        }
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let exporter = VideoEditorExporter(document: document)
        let small = exporter.forecast(settings)
        XCTAssertLessThan(try XCTUnwrap(small.size).width, 1000)
        XCTAssertGreaterThan(small.duration, 60)
        XCTAssertNil(small.problem)
        XCTAssertNotNil(small.warning)
        settings.sizeLimit = 10
        let large = exporter.forecast(settings)
        XCTAssertEqual(large.size, CGSize(width: 1920, height: 1080))
        XCTAssertNil(large.warning)
    }

    /// What moves over a still screen takes bits all the time, so the plan
    /// gives up pixels or frames sooner.
    func testMovementOverAStillScreenNeedsMoreBits() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1920, height: 1080))
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .segments, .render]) { $0.freezes = [VideoFreezeSegment(atTime: 0.5, holdDuration: 9)] }
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let exporter = VideoEditorExporter(document: document)
        let still = try XCTUnwrap(exporter.sizeLimit(settings)?.plan)
        document.edit([.segments, .render]) { $0.zooms = [VideoZoomSegment(startTime: 0.1, endTime: 0.9)] }
        let zoomed = try XCTUnwrap(exporter.sizeLimit(settings)?.plan)
        XCTAssertLessThan(zoomed.scale / zoomed.frameDuration.seconds, still.scale / still.frameDuration.seconds)

        func moves(hasCamera: Bool, _ change: (VideoProject) -> Void) -> Bool {
            let project = VideoProject(sourceDuration: 10, look: VideoLook())
            change(project)
            return VideoEditorExporter.addsMovement(project, hasCamera: hasCamera)
        }
        XCTAssertTrue(moves(hasCamera: true) { $0.look.camera.show = true })
        XCTAssertFalse(moves(hasCamera: false) { $0.look.camera.show = true }, "nothing to show")
        XCTAssertFalse(moves(hasCamera: true) { $0.look.camera.show = false })
        XCTAssertTrue(moves(hasCamera: true) {
            $0.look.camera.show = false
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 1, endTime: 3)]
        }, "shown for a while")
    }

    /// The sound gives way last, and it is still there.
    func testTheSoundOfALongVideoInASmallFile() async throws {
        for tones in [[440.0], [440, 880]] {
            // Few frames, one of them held: long, and soon rendered.
            let movie = try await ExportFixture.movie(in: directory, fps: 10, frames: 10, tones: tones)
            let document = try await ExportFixture.document(movie, in: directory)
            for (hold, bitrate) in [(8.0, 96_000), (10, 64_000)] {
                document.edit([.timing, .segments, .render]) { $0.freezes = [VideoFreezeSegment(atTime: 0.9, holdDuration: hold)] }
                var settings = VideoExportSettings()
                settings.sizeLimit = 1
                let exporter = VideoEditorExporter(document: document)
                XCTAssertEqual(try exporter.sizeLimit(settings)?.plan.audioBitrate, bitrate)
                let destination = directory.appendingPathComponent(UUID().uuidString + ".mp4")
                try await save(try exporter.mp4Job(settings, outputURL: destination), to: destination)
                XCTAssertLessThanOrEqual(try size(destination), 1_000_000)
                let file = try ExportedMovie.read(destination)
                XCTAssertEqual(file.duration, hold + 1, accuracy: 0.001)
                XCTAssertEqual(file.audio.map(\.channels), [tones.count], "a microphone stays mono")
                for channel in try AudioTones.levels(in: AVURLAsset(url: destination), frequencies: tones) {
                    XCTAssertEqual(channel.filter { $0 > 0.05 }.count, tones.count, "\(tones) at \(bitrate)")
                }
            }
        }
    }

    /// Too long for the limit: said before anything is written, and the
    /// earlier file stays.
    func testAnImpossibleLimitIsSaidFirst() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, frames: 60), in: directory)
        document.edit([.timing, .segments, .render]) { project in
            project.freezes = (0..<20).map { VideoFreezeSegment(atTime: 0.05 * Double($0 + 1), holdDuration: VideoFreezeSegment.maxHoldDuration) }
        }
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let exporter = VideoEditorExporter(document: document)
        let problem = try XCTUnwrap(exporter.forecast(settings).problem)
        XCTAssertTrue(problem.contains("1 MB"), problem)
        XCTAssertThrowsError(try exporter.mp4Job(settings, outputURL: directory.appendingPathComponent("never.mp4"))) {
            XCTAssertEqual($0.localizedDescription, problem)
        }
        settings.sizeLimit = 100
        XCTAssertNil(exporter.forecast(settings).problem)
    }

    // MARK: The second try

    /// Neither try fits: the export fails with the size it came to, and what
    /// was at the destination before stays.
    func testAFileThatStaysTooLargeIsNotPublished() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory), in: directory)
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let destination = directory.appendingPathComponent("large.mp4")
        try Data("an earlier export".utf8).write(to: destination)
        let job = try VideoEditorExporter(document: document).mp4Job(settings, outputURL: destination)
        let tries = Tries()
        job.write = { request, progress in
            try await VideoTranscoder.export(request, progress: progress)
            try Self.pad(request.outputURL, by: 1_200_000)
            _ = tries.add(0)
        }
        do {
            try await save(job, to: destination)
            XCTFail("a file over the limit was published")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("1.2 MB"), error.localizedDescription)
        }
        XCTAssertLessThanOrEqual(tries.all.count, 2)
        XCTAssertEqual(try Data(contentsOf: destination), Data("an earlier export".utf8))
    }

    /// Both tries write to one path. The second must be judged, and
    /// published, by its own size and not by the first one's.
    func testTheSecondTryIsMeasuredByItsOwnFile() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, tones: [440]), in: directory)
        var settings = VideoExportSettings()
        settings.sizeLimit = 1
        let destination = directory.appendingPathComponent("small.mp4")
        try Data("an earlier export".utf8).write(to: destination)
        let job = try VideoEditorExporter(document: document).mp4Job(settings, outputURL: destination)
        let tries = Tries()
        job.write = { request, progress in
            try await VideoTranscoder.export(request, progress: progress)
            func size() throws -> Int64 {
                Int64(try FileManager.default.attributesOfItem(atPath: request.outputURL.path)[.size] as? Int ?? 0)
            }
            if tries.all.isEmpty { try Self.pad(request.outputURL, by: 1_200_000) }
            _ = tries.add(try size())
        }
        var retries: [Int?] = []
        try await save(job, to: destination) { retries.append($0) }
        XCTAssertEqual(tries.all.count, 2)
        XCTAssertGreaterThan(tries.all[0], 1_000_000)
        XCTAssertLessThanOrEqual(try XCTUnwrap(tries.all.last), 1_000_000)
        XCTAssertEqual(try size(destination), tries.all.last)
        let file = try ExportedMovie.read(destination)
        XCTAssertEqual(retries, [file.frameTimes.count], "the display starts over with the frames the second try writes")
        XCTAssertEqual(file.duration, 1, accuracy: 0.001)
    }
}
