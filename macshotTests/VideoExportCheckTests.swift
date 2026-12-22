import AVFoundation
import VideoToolbox
import XCTest

/// The comparison of a finished file with its plan. Refusing a good file
/// takes the user's export away, so real exports of awkward edits have to
/// pass, and pass closely; a file that lost something must not.
@MainActor
final class VideoExportCheckTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    // MARK: Good files

    private let everyFormat = VideoExportFormat.allCases

    /// Exports the edit and compares what was written with the timeline.
    /// `export(to:)` throws when the check refuses the file.
    private func assertAccepted(_ name: String, movie: URL, formats: [VideoExportFormat] = [.mp4],
                                rate: VideoExportFrameRate = .source,
                                edit: (VideoProject) -> Void = { _ in }) async throws {
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .render], edit)
        let exporter = VideoEditorExporter(document: document)
        let planned = VideoRenderPlanner.outputDuration(project: document.project)
        for format in formats where VideoExportFormat.available.contains(format) {
            guard format != .audio || document.audioTrackCount > 0 else { continue }
            var settings = VideoExportSettings()
            settings.format = format
            settings.frameRate = rate
            let url = directory.appendingPathComponent(UUID().uuidString + "." + format.fileExtension)
            do {
                if format == .gif {
                    let request = try exporter.gifRequest(settings, outputURL: url)
                    try await GIFExporter.export(request)
                    let file = try XCTUnwrap(GIFFile(contentsOf: url))
                    XCTAssertEqual(Double(file.hundredths) / 100, planned, accuracy: 0.0151, "\(name): \(format)")
                    continue
                }
                let job = try exporter.mp4Job(settings, outputURL: url)
                try await job.export(to: url)
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                XCTAssertEqual(asset.duration.seconds, planned, accuracy: 0.0011, "\(name): \(format)")
                guard let frames = job.frames else { continue }
                XCTAssertEqual(try ExportedMovie.read(url).frameTimes.count, frames, "\(name): \(format)")
            } catch {
                XCTFail("\(name): \(format) of \(planned) s was refused: \(error.localizedDescription)")
            }
        }
    }

    func testAnEditThatStartsOrEndsOnAFreezeIsAccepted() async throws {
        let movie = try await ExportFixture.movie(in: directory, tones: [440, 880])
        try await assertAccepted("starts on a freeze", movie: movie, formats: everyFormat) {
            $0.freezes = [VideoFreezeSegment(atTime: 0, holdDuration: 0.7)]
        }
        try await assertAccepted("ends on a freeze of the last frame", movie: movie) {
            $0.freezes = [VideoFreezeSegment(atTime: 29.0 / 30, holdDuration: 0.7)]
        }
        // As far back as the pointer gets: a sliver of the frame plays on.
        try await assertAccepted("ends on a freeze just before the end", movie: movie) {
            $0.freezes = [VideoFreezeSegment(atTime: 0.9995, holdDuration: 0.55)]
        }
        try await assertAccepted("a freeze and little else", movie: movie) {
            $0.trimStart = 0.4; $0.trimEnd = 0.5
            $0.freezes = [VideoFreezeSegment(atTime: 0.4, holdDuration: 1)]
        }
    }

    func testOtherCadencesAreAccepted() async throws {
        let fast = try await ExportFixture.movie(in: directory, fps: 120, frames: 90, tones: [440])
        try await assertAccepted("120 fps", movie: fast)
        try await assertAccepted("120 fps, trimmed and slowed down", movie: fast) {
            $0.trimStart = 0.1037; $0.trimEnd = 0.6211
            $0.speeds = [VideoSpeedSegment(startTime: 0.2, endTime: 0.4, speedFactor: 0.25)]
        }
        let broadcast = try await ExportFixture.movie(in: directory, rate: 30, frames: 31, tones: [440])
        try await assertAccepted("29.97 fps", movie: broadcast, formats: everyFormat)
        try await assertAccepted("29.97 fps at 60 fps and sped up", movie: broadcast, rate: .fixed(60)) {
            $0.speeds = [VideoSpeedSegment(startTime: 0.3, endTime: 0.8, speedFactor: 3)]
        }
        for rate in [VideoExportFrameRate.fixed(30), .fixed(25), .fixed(24)] {
            try await assertAccepted("29.97 fps at \(rate)", movie: broadcast, rate: rate)
            try await assertAccepted("120 fps at \(rate)", movie: fast, rate: rate)
        }
    }

    func testSoundThatIsLongerOrShorterThanThePictureIsAccepted() async throws {
        let longer = try await ExportFixture.movie(in: directory, tones: [440], soundLength: 1 + 1.0 / 30)
        try await assertAccepted("the picture is a frame shorter than the sound", movie: longer)
        let shorter = try await ExportFixture.movie(in: directory, tones: [440], soundLength: 0.31)
        try await assertAccepted("the sound ends early", movie: shorter)
        try await assertAccepted("only the end of the sound is left", movie: shorter, formats: everyFormat) { $0.trimStart = 0.305 }
        try await assertAccepted("nothing of the sound is left", movie: shorter, formats: [.mp4, .prores422]) { $0.trimStart = 0.5 }
    }

    /// A recording of the Mac's own sound has none until something plays, and
    /// an edit may keep nothing but that.
    func testSoundThatStartsLateIsAccepted() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 60, tones: [440], soundStart: 1.2)
        try await assertAccepted("the sound starts late", movie: movie, formats: everyFormat)
        let pictures = everyFormat.filter { $0 != .audio }
        try await assertAccepted("only the quiet start is left", movie: movie, formats: pictures) { $0.trimEnd = 1 }
        try await assertAccepted("a freeze in the quiet start", movie: movie, formats: pictures) {
            $0.trimEnd = 1
            $0.freezes = [VideoFreezeSegment(atTime: 0.5, holdDuration: 0.4)]
        }
        try await assertAccepted("the sound starts with the last frame", movie: movie) { $0.trimEnd = 1.21 }
    }

    /// The track says it covers the quiet start as well: it was planned, and
    /// then nothing could be read from it.
    func testAQuietStartHasNoSoundToExport() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 60, tones: [440], soundStart: 1.2)
        let document = try await ExportFixture.document(movie, in: directory)
        XCTAssertEqual(try XCTUnwrap(document.audioTimeRanges.first).start.seconds, 1.2, accuracy: 0.03)
        let exporter = VideoEditorExporter(document: document)
        var settings = VideoExportSettings()
        settings.format = .audio
        let url = directory.appendingPathComponent("sound.m4a")
        XCTAssertNoThrow(try exporter.mp4Job(settings, outputURL: url))
        document.edit([.timing, .render]) { $0.trimEnd = 1 }
        XCTAssertThrowsError(try exporter.mp4Job(settings, outputURL: url)) {
            XCTAssertEqual($0.localizedDescription, L("This video has no sound to export."))
        }
        let picture = try exporter.mp4Job(VideoExportSettings(), outputURL: directory.appendingPathComponent("silent.mp4"))
        try await picture.export(to: directory.appendingPathComponent("silent.mp4"))
        XCTAssertEqual(AVURLAsset(url: directory.appendingPathComponent("silent.mp4")).tracks(withMediaType: .audio).count, 0)
    }

    func testTrimsBetweenFramesAndSingleFramesAreAccepted() async throws {
        let movie = try await ExportFixture.movie(in: directory, tones: [440])
        try await assertAccepted("trimmed between two frames", movie: movie) { $0.trimStart = 0.2511; $0.trimEnd = 0.8123 }
        func keep(_ start: Double, _ end: Double) -> (VideoProject) -> Void {
            { $0.cuts = [VideoCutSegment(startTime: 0, endTime: start), VideoCutSegment(startTime: end, endTime: 1)] }
        }
        try await assertAccepted("one frame", movie: movie, formats: everyFormat, edit: keep(10.0 / 30, 11.0 / 30))
        try await assertAccepted("less than a frame, across two", movie: movie, edit: keep(0.32, 0.345))
        // The shortest trim the timeline allows. 0.4 + 0.1 - 0.4 is a hair
        // less than 0.1.
        try await assertAccepted("a tenth of a second", movie: movie) { $0.trimStart = 0.4; $0.trimEnd = $0.trimStart + 0.1 }
        try await assertAccepted("slivers between cuts", movie: movie) {
            $0.cuts = [VideoCutSegment(startTime: 0.1001, endTime: 0.3002), VideoCutSegment(startTime: 0.3033, endTime: 0.72)]
        }
        let still = try await ExportFixture.movie(in: directory, frames: 1, tones: [440])
        try await assertAccepted("a recording of one frame", movie: still)
        try await assertAccepted("a recording of one frame, held", movie: still, formats: everyFormat) {
            $0.freezes = [VideoFreezeSegment(atTime: 0, holdDuration: 2)]
        }
    }

    /// A Mac without a video engine (a virtual machine) encodes with the
    /// built-in software encoder.
    func testFilesOfTheSoftwareEncoderAreAccepted() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 45, tones: [440])
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .render]) { $0.trimStart = 0.21; $0.freezes = [VideoFreezeSegment(atTime: 1.2, holdDuration: 0.5)] }
        let url = directory.appendingPathComponent("software.mp4")
        let job = try VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: url)
        job.write = { request, progress in
            var settings = request.encodingPlan?.outputSettings ?? request.videoSettings
            settings[AVVideoEncoderSpecificationKey] = [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false,
            ]
            try await VideoTranscoder.export(Self.copy(of: request, videoSettings: settings), progress: progress)
        }
        try await job.export(to: url)
        let file = try ExportedMovie.read(url)
        XCTAssertEqual(file.duration, 1.79, accuracy: 0.0011)
        XCTAssertEqual(file.frameTimes.count, job.frames)
    }

    // MARK: Spoiled files

    /// `request` with other settings and without a plan of its own.
    nonisolated private static func copy(of request: VideoTranscoder.Request, videoSettings: [String: Any]? = nil,
                                         timeRange: CMTimeRange? = nil, audioTracks: [AVAssetTrack]? = nil,
                                         composition: AVVideoComposition? = nil) -> VideoTranscoder.Request {
        var copy = VideoTranscoder.Request(
            asset: request.asset, videoTrack: request.videoTrack, audioTracks: audioTracks ?? request.audioTracks,
            composition: composition ?? request.composition, timeRange: timeRange ?? request.timeRange,
            outputURL: request.outputURL, videoSettings: videoSettings ?? request.encodingPlan?.outputSettings ?? request.videoSettings,
            decodedSize: request.decodedSize, outputTransform: request.outputTransform,
            sourceFrameDuration: request.sourceFrameDuration)
        copy.additionalVideoTracks = request.additionalVideoTracks
        copy.audioMix = request.audioMix
        copy.fileType = request.fileType
        copy.soundFormat = request.soundFormat
        return copy
    }

    /// Saves over an earlier export with a writer that reports success for a
    /// spoiled file. The user is told, and the earlier export stays.
    private func assertRefused(_ expected: VideoExportCheck.Problem, format: VideoExportFormat = .mp4,
                               line: UInt = #line, write: @escaping VideoExportJob.Writer) async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 60, tones: [440, 880])
        let document = try await ExportFixture.document(movie, in: directory)
        var settings = VideoExportSettings()
        settings.format = format
        let destination = directory.appendingPathComponent("export." + format.fileExtension)
        let earlier = Data("an earlier export".utf8)
        try earlier.write(to: destination)
        let job = try VideoEditorExporter(document: document).mp4Job(settings, outputURL: destination)
        job.write = write
        let save = try AtomicMediaSave(destinationURL: destination)
        do {
            try await job.export(to: save.stagingURL)
            try save.commit()
            XCTFail("a spoiled file was saved", line: line)
        } catch {
            XCTAssertEqual(error as? VideoExportFailure, VideoExportFailure(expected), line: line)
            XCTAssertFalse(try XCTUnwrap((error as? VideoExportFailure)?.message).isEmpty, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: destination), earlier, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: save.stagingURL.path), "nothing is left behind", line: line)
    }

    func testAFileWithoutItsEndIsRefused() async throws {
        // A disk that lost what the writer believed written: the index at the
        // front still promises the whole movie.
        try await assertRefused(.truncated) { request, progress in
            try await VideoTranscoder.export(request, progress: progress)
            let size = try XCTUnwrap(FileManager.default.currentSize(ofFileAt: request.outputURL))
            let file = try FileHandle(forWritingTo: request.outputURL)
            try file.truncate(atOffset: UInt64(size * 9 / 10))
            try file.close()
        }
        // The same without an index: nothing can open it.
        try await assertRefused(.unreadable) { request, progress in
            try await VideoTranscoder.export(request, progress: progress)
            let file = try FileHandle(forWritingTo: request.outputURL)
            try file.truncate(atOffset: 60)
            try file.close()
        }
    }

    func testAWriterThatStopsEarlyIsRefused() async throws {
        try await assertRefused(.duration(planned: 2, written: 1)) { request, progress in
            let half = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            try await VideoTranscoder.export(Self.copy(of: request, timeRange: half), progress: progress)
        }
    }

    func testAFileWithoutItsSoundIsRefused() async throws {
        for format in [VideoExportFormat.mp4, .prores422] where VideoExportFormat.available.contains(format) {
            try await assertRefused(.sound(planned: 1, written: 0), format: format) { request, progress in
                try await VideoTranscoder.export(Self.copy(of: request, audioTracks: []), progress: progress)
            }
        }
    }

    func testAFileWithTooFewFramesIsRefused() async throws {
        try await assertRefused(.frames(planned: 60, written: 20)) { request, progress in
            let composition = try XCTUnwrap(request.composition?.mutableCopy() as? AVMutableVideoComposition)
            composition.frameDuration = CMTime(value: 1, timescale: 10)
            try await VideoTranscoder.export(Self.copy(of: request, composition: composition), progress: progress)
        }
    }

    func testAFileOfAnotherSizeOrCodecIsRefused() async throws {
        try await assertRefused(.size(planned: CGSize(width: 320, height: 180), written: CGSize(width: 160, height: 90))) { request, progress in
            let small = VideoEncodingSettings.outputSettings(width: 160, height: 90, fps: 30, codec: .h264, quality: .high)
            try await VideoTranscoder.export(Self.copy(of: request, videoSettings: small), progress: progress)
        }
        try XCTSkipUnless(VideoExportFormat.available.contains(.hevc), "this Mac can't encode HEVC")
        try await assertRefused(.codec) { request, progress in
            let other = VideoEncodingSettings.outputSettings(width: 320, height: 180, fps: 30, codec: .hevc, quality: .high)
            try await VideoTranscoder.export(Self.copy(of: request, videoSettings: other), progress: progress)
        }
    }

    func testAnUnreadableAnimationIsRefused() throws {
        let plan = VideoExportCheck.Plan(duration: 1, picture: .init(size: CGSize(width: 8, height: 8), frameDuration: 0.1))
        let url = directory.appendingPathComponent("a.gif")
        XCTAssertEqual(VideoExportCheck.problem(inGIF: url, plan: plan), .unreadable)
        try Data("GIF89a".utf8).write(to: url)
        XCTAssertEqual(VideoExportCheck.problem(inGIF: url, plan: plan), .unreadable)
    }

    // MARK: Counting

    func testFramesAreTheTicksOfTheMovie() {
        func count(_ duration: Double, _ fps: Double) -> Int { VideoExportCheck.frameCount(duration: duration, frameDuration: 1 / fps) }
        XCTAssertEqual(count(1, 30), 30)
        XCTAssertEqual(count(1.01, 30), 31, "a frame that starts before the end is shown")
        XCTAssertEqual(count(0.001, 30), 1)
        XCTAssertEqual(count(600.6, 30_000.0 / 1001), 18_000, "adding up a rounded frame length doesn't add a frame")
        XCTAssertEqual(count(86_400, 60), 5_184_000)
        for bad in [0, -1, .nan, .infinity] as [Double] {
            XCTAssertEqual(VideoExportCheck.frameCount(duration: bad, frameDuration: 0.1), 0)
            XCTAssertEqual(VideoExportCheck.frameCount(duration: 1, frameDuration: bad), 0)
        }
    }
}
