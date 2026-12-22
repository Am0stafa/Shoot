import AVFoundation
import ImageIO
import XCTest

/// The fade of the whole edit, and a look with everything on, in finished files
/// and in the preview, measured in their pixels.
@MainActor
final class VideoExportLookTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// Two seconds of one gray, trimmed and sped up: 0.5 s at normal speed,
    /// then 0.8 s of the source in 0.4 s. Fades in for 0.3 s and out for 0.2 s.
    private func document() async throws -> VideoEditorDocument {
        let movie = try await RecordingMediaFixture.mixedMovie(in: directory, size: CGSize(width: 96, height: 64),
            pixelsForFrame: { _ in try Self.gray(200) })
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: DispatchQueue(label: "macshot.tests.fade-cleanup"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"))
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.4
            project.trimEnd = 1.7
            project.speeds = [VideoSpeedSegment(startTime: 0.9, endTime: 1.7, speedFactor: 2)]
            project.fadeIn = 0.3
            project.fadeOut = 0.2
        }
        return document
    }
    private static let duration = 0.9

    private nonisolated static func gray(_ value: UInt8) throws -> CVPixelBuffer {
        let pixels = try RecordingMediaFixture.pixels(red: value, green: value, width: 96, height: 64)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(value), CVPixelBufferGetBytesPerRow(pixels) * 64)
        return pixels
    }

    /// Mean of the picture's red, green and blue.
    private func level(_ image: CGImage) throws -> Double {
        var bytes = [UInt8](repeating: 0, count: 96 * 64 * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 96 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 64))
        let sum = bytes.enumerated().reduce(0) { $1.offset % 4 == 3 ? $0 : $0 + Int($1.element) }
        return Double(sum) / Double(96 * 64 * 3)
    }

    private func frames(_ movie: AVAsset) throws -> [(time: Double, image: CGImage)] {
        let reader = try AVAssetReader(asset: movie)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(movie.tracks(withMediaType: .video).first),
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let context = CIContext()
        var result: [(Double, CGImage)] = []
        while let sample = output.copyNextSampleBuffer() {
            let image = CIImage(cvPixelBuffer: try XCTUnwrap(sample.imageBuffer))
            result.append((sample.presentationTimeStamp.seconds, try XCTUnwrap(context.createCGImage(image, from: image.extent))))
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    private func levels(_ movie: AVAsset) throws -> [(time: Double, level: Double)] {
        try frames(movie).map { ($0.time, try level($0.image)) }
    }

    /// Returns how bright the movie is between its fades.
    @discardableResult
    private func check(_ levels: [(time: Double, level: Double)], _ name: String) throws -> Double {
        let first = try XCTUnwrap(levels.first), last = try XCTUnwrap(levels.last)
        XCTAssertLessThan(first.level, 2, "\(name): the first frame is black")
        XCTAssertLessThan(last.level, 2, "\(name): the last frame is black")
        // Between the fades every frame is as bright as the recording.
        let full = levels[levels.count / 2].level
        XCTAssertGreaterThan(full, 195, name)
        for frame in levels where frame.time > 0.31 && frame.time < Self.duration - 0.24 {
            XCTAssertEqual(frame.level, full, accuracy: 1, "\(name) at \(frame.time)")
        }
        // Up all the way in, down all the way out.
        for (a, b) in zip(levels, levels.dropFirst()) {
            if b.time <= 0.3 { XCTAssertGreaterThan(b.level, a.level, "\(name) at \(b.time)") }
            if a.time >= Self.duration - 0.2 { XCTAssertLessThan(b.level, a.level, "\(name) at \(b.time)") }
        }
        return full
    }

    func testEveryExportFadesFromAndToBlack() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        var movies: [Double] = []
        for quality: VideoQuality in [.high, .medium] {
            var settings = VideoExportSettings()
            settings.quality = quality
            let url = directory.appendingPathComponent("\(quality.rawValue).mp4")
            try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
            let levels = try levels(AVURLAsset(url: url))
            XCTAssertEqual(levels.count, Int((Self.duration * 30).rounded()), "\(quality)")
            movies.append(try check(levels, "\(quality)"))
        }

        var settings = VideoExportSettings()
        settings.format = .gif
        settings.gifResolution = .original
        settings.gifFPS = 10
        let url = directory.appendingPathComponent("fade.gif")
        try await GIFExporter.export(try VideoEditorExporter(document: document).gifRequest(settings, outputURL: url))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let frames = CGImageSourceGetCount(source)
        XCTAssertLessThan(try level(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))), 2, "GIF starts black")
        XCTAssertLessThan(try level(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, frames - 1, nil))), 2, "GIF ends black")
        // Between its fades it is as bright as the movies are when they play.
        let middle = try level(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, frames / 2, nil)))
        for movie in movies { XCTAssertEqual(middle, movie, accuracy: 2) }
    }

    /// A fade or corrected colors alone mean the file is rendered, not copied.
    func testAFadeIsAnEdit() {
        func renders(_ change: (VideoProject) -> Void) -> Bool {
            let project = VideoProject(sourceDuration: 2, look: VideoLook()), size = CGSize(width: 96, height: 64)
            change(project)
            return VideoEditorExporter.needsRender(format: .mp4, quality: .high, scale: 1, sourceSize: size, originalSize: size,
                                                   sourceFileExtension: "mp4", sourceCodec: kCMVideoCodecType_H264, project: project,
                                                   drawsOverSource: false, audioTrackCount: 1)
        }
        XCTAssertFalse(renders { _ in })
        XCTAssertTrue(renders { $0.fadeIn = 0.5 })
        XCTAssertTrue(renders { $0.fadeOut = 0.5 })
        XCTAssertTrue(renders { $0.color.contrast = 0.2 })
    }

    /// The preview plays the whole recording at a lower resolution, and still
    /// shows every moment as dark as the finished file does.
    func testThePreviewFadesLikeTheFile() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        var settings = VideoExportSettings()
        settings.quality = .high
        let url = directory.appendingPathComponent("high.mp4")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
        let file = try levels(AVURLAsset(url: url))

        let planner = VideoRenderPlanner(document: document), project = document.project
        let timeline = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true)
        var options = VideoRenderPlanner.Options()
        options.exactPointer = true
        options.scale = 0.5
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = try planner.videoComposition(project: project, processed: timeline, options: options)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for frame in file {
            // The preview's clock starts at the recording's beginning: 12 frames earlier.
            let time = CMTime(value: Int64((frame.time * 30).rounded()) + 12, timescale: 30)
            XCTAssertEqual(try level(try generator.copyCGImage(at: time, actualTime: nil)), frame.level, accuracy: 3, "at \(frame.time)")
        }
    }

    // MARK: The whole look

    /// Left half white with a red quarter, right half dark blue.
    private nonisolated static func scenery(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        let pixels = try RecordingMediaFixture.pixels(width: width, height: height)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            for x in 0..<width {
                let color: (UInt8, UInt8, UInt8) = x >= width / 2 ? (120, 40, 20) : y >= height / 2 ? (30, 40, 220) : (240, 240, 240)
                let i = y * stride + 4 * x
                base[i] = color.0; base[i + 1] = color.1; base[i + 2] = color.2
            }
        }
        return pixels
    }

    /// The mean color of each of 24 × 16 cells.
    private func cells(_ image: CGImage) throws -> [UInt8] {
        // Averages first: a file and a preview smooth an edge differently.
        let cell = 8, width = 24, height = 16
        var bytes = [UInt8](repeating: 0, count: width * cell * height * cell * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: width * cell, height: height * cell, bitsPerComponent: 8,
            bytesPerRow: width * cell * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width * cell, height: height * cell))
        var means = [Int](repeating: 0, count: width * height * 3)
        for y in 0..<(height * cell) {
            for x in 0..<(width * cell) {
                for c in 0..<3 { means[(y / cell * width + x / cell) * 3 + c] += Int(bytes[(y * width * cell + x) * 4 + c]) }
            }
        }
        return means.map { UInt8($0 / (cell * cell)) }
    }

    /// Everything a look and the frame offer at once: the preview at half the
    /// size and the finished file are the same picture, moment for moment.
    func testThePreviewShowsTheWholeLookLikeTheFile() async throws {
        let movie = try await RecordingMediaFixture.mixedMovie(in: directory, size: CGSize(width: 480, height: 320), frameCount: 45,
            pixelsForFrame: { _ in try Self.scenery(480, 320) })
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: DispatchQueue(label: "macshot.tests.look-cleanup"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"))
        defer { document.saveNow(synchronously: true) }
        document.edit([.timing, .segments, .render]) { project in
            project.crop = CGRect(x: 0.05, y: 0.1, width: 0.9, height: 0.85)
            var frame = VideoFrameStyle()
            frame.enabled = true
            frame.background.kind = .gradient
            frame.background.gradientID = VideoCustomGradient.id
            frame.background.customGradient = VideoCustomGradient(angle: 30, stops: [
                .init(VideoRGBA(0.9, 0.2, 0.3), at: 0), .init(VideoRGBA(0.95, 0.8, 0.2), at: 0.4), .init(VideoRGBA(0.1, 0.5, 0.9), at: 1)])
            frame.paddingSides = VideoFramePadding(top: 0.2, left: 0.3, bottom: -0.2, right: 0.05)
            frame.cornerRadius = 60
            frame.shadow = 0.9
            frame.shadowSize = 2
            frame.border = true
            frame.borderWidth = 14
            frame.borderColor = VideoRGBA(0, 0.8, 0.4)
            project.look.frame = frame
            project.color = VideoColorAdjustment(brightness: 0.1, contrast: 0.2, saturation: -0.4)
            project.zooms = [VideoZoomSegment(startTime: 0.4, endTime: 1.2, zoomLevel: 1.7, center: CGPoint(x: 0.45, y: 0.4))]
            project.zooms[0].fadeIn = 0.2
            project.zooms[0].fadeOut = 0.2
            project.fadeIn = 0.2
            project.fadeOut = 0.2
        }
        var settings = VideoExportSettings()
        settings.quality = .high
        let url = directory.appendingPathComponent("look.mp4")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
        let file = try frames(AVURLAsset(url: url))
        XCTAssertEqual(file.count, 45)

        let planner = VideoRenderPlanner(document: document), project = document.project
        let timeline = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true)
        var options = VideoRenderPlanner.Options()
        options.exactPointer = true
        options.scale = 0.5
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = try planner.videoComposition(project: project, processed: timeline, options: options)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for frame in file {
            let time = CMTime(value: Int64((frame.time * 30).rounded()), timescale: 30)
            let preview = try generator.copyCGImage(at: time, actualTime: nil)
            XCTAssertEqual(CGFloat(preview.width), CGFloat(frame.image.width) / 2, accuracy: 2)
            let a = try cells(preview), b = try cells(frame.image)
            let differences = zip(a, b).map { abs(Int($0) - Int($1)) }
            XCTAssertLessThan(try XCTUnwrap(differences.max()), 24, "at \(frame.time)")
            XCTAssertLessThan(Double(differences.reduce(0, +)) / Double(differences.count), 2, "at \(frame.time)")
        }
    }
}
