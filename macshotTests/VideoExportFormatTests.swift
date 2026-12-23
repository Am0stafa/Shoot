import AVFoundation
import XCTest

/// Every format Studio exports, read back from the file it wrote.
@MainActor
final class VideoExportFormatTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func settings(_ format: VideoExportFormat) throws -> VideoExportSettings {
        try XCTSkipUnless(VideoExportFormat.available.contains(format), "this Mac can't encode \(format)")
        var settings = VideoExportSettings()
        settings.format = format
        return settings
    }

    private func export(_ document: VideoEditorDocument, _ settings: VideoExportSettings) async throws -> URL {
        let output = directory.appendingPathComponent(UUID().uuidString + "." + settings.format.fileExtension)
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: output).export(to: output)
        return output
    }

    /// Blue, green, red, alpha.
    private func pixel(_ frame: CVPixelBuffer, _ x: Int, _ y: Int) throws -> [Int] {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame)) + y * CVPixelBufferGetBytesPerRow(frame) + x * 4
        return (0..<4).map { Int(base.load(fromByteOffset: $0, as: UInt8.self)) }
    }

    /// The file's own word for what it is.
    private func brand(_ url: URL) throws -> String {
        let head = try XCTUnwrap(try FileHandle(forReadingFrom: url).read(upToCount: 12))
        XCTAssertEqual(String(decoding: head[4..<8], as: UTF8.self), "ftyp")
        return String(decoding: head[8..<12], as: UTF8.self)
    }

    func testMoviesAreWhatTheirFormatSays() async throws {
        let movie = try await ExportFixture.movie(in: directory, tones: [440, 880])
        let document = try await ExportFixture.document(movie, in: directory)
        let expected: [(VideoExportFormat, codec: String, extension: String, brands: [String], sound: ExportedMovie.Sound)] = [
            (.mp4, "avc1", "mp4", ["mp42", "isom"], .init(codec: "aac ", channels: 2, rate: 48_000)),
            (.hevc, "hvc1", "mp4", ["mp42", "isom"], .init(codec: "aac ", channels: 2, rate: 48_000)),
            (.prores422, "apcn", "mov", ["qt  "], .init(codec: "lpcm", channels: 2, rate: 48_000)),
            (.prores4444, "ap4h", "mov", ["qt  "], .init(codec: "lpcm", channels: 2, rate: 48_000)),
        ]
        for (format, codec, ext, brands, sound) in expected where VideoExportFormat.available.contains(format) {
            let url = try await export(document, try settings(format))
            let file = try ExportedMovie.read(url)
            XCTAssertEqual(url.pathExtension, ext)
            let written = try brand(url)
            XCTAssertTrue(brands.contains(written), "\(format) is \(written)")
            XCTAssertEqual(file.codec, codec)
            XCTAssertEqual(file.audio, [sound], "\(format)")
            XCTAssertEqual(file.size, CGSize(width: 320, height: 180))
            XCTAssertEqual(file.duration, 1, accuracy: 0.0001, "\(format)")
            XCTAssertEqual(file.frameTimes.count, 30, "\(format)")
            for (index, time) in file.frameTimes.enumerated() { XCTAssertEqual(time, Double(index) / 30, accuracy: 0.0005) }
            XCTAssertEqual(try file.frames().map(ExportedMovie.number), (0..<30).map { $0 % 16 }, "\(format)")
            for channel in try AudioTones.levels(in: AVURLAsset(url: url), frequencies: [440, 880]) {
                XCTAssertEqual(channel.filter { $0 > 0.05 }.count, 2, "\(format) lost a sound")
            }
        }
    }

    /// An editor app gets the picture as it is, not a copy that lost detail.
    func testProResKeepsTheRecordingsPictures() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 640, height: 360), frames: 6) {
            ExportFixture.text($0, in: $1, speed: 5)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        let source = try ExportedMovie.read(movie).frames()
        for format in [VideoExportFormat.prores422, .prores4444] where VideoExportFormat.available.contains(format) {
            let exported = try ExportedMovie.read(try await export(document, try settings(format))).frames()
            XCTAssertEqual(exported.count, source.count)
            for (a, b) in zip(source, exported) { XCTAssertGreaterThan(try ExportedMovie.similarity(a, b), 45, "\(format)") }
        }
    }

    // MARK: Colors

    /// The middle of a picture as a screen shows it.
    private func shown(_ image: CGImage) throws -> [Int] {
        var color = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &color, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return color[0..<3].map(Int.init)
    }

    private func shown(_ url: URL) throws -> [Int] {
        try shown(AVAssetImageGenerator(asset: AVURLAsset(url: url)).copyCGImage(at: .zero, actualTime: nil))
    }

    private func picture(_ url: URL) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    }

    /// An export looks like its source. AVFoundation converts a movie with
    /// other colors than Rec. 709 before the scene is drawn; taken for sRGB,
    /// the grays of those frames came out ten steps lighter. A GIF said its
    /// values are sRGB's, which made it as much darker. A player shows a movie
    /// without tags as Rec. 709.
    func testAMovieKeepsItsColors() async throws {
        var wide = VideoEncodingSettings.colorProperties, television = wide
        wide[AVVideoColorPrimariesKey] = AVVideoColorPrimaries_P3_D65
        television[AVVideoColorPrimariesKey] = AVVideoColorPrimaries_ITU_R_2020
        television[AVVideoYCbCrMatrixKey] = AVVideoYCbCrMatrix_ITU_R_2020
        let movies: [(name: String, colors: [String: String]?)] = [
            ("Rec. 709", VideoEncodingSettings.colorProperties), ("P3", wide), ("Rec. 2020", television), ("no tags", nil),
        ]
        for (name, colors) in movies {
            for (red, green, blue) in [(0.5, 0.5, 0.5), (0.78, 0.39, 0.31)] {
                let movie = try await ExportFixture.movie(in: directory, frames: 3, colors: colors) { _, context in
                    context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
                }
                let track = try XCTUnwrap(AVURLAsset(url: movie).tracks(withMediaType: .video).first)
                let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(track.formatDescriptions[0] as! CMFormatDescription) as? [String: Any])
                XCTAssertEqual(tags[kCMFormatDescriptionExtension_TransferFunction as String] == nil, colors == nil, name)
                let document = try await ExportFixture.document(movie, in: directory)
                let source = try shown(movie)
                func check(_ color: [Int], _ what: String) {
                    for (a, b) in zip(source, color) { XCTAssertEqual(a, b, accuracy: 5, "\(name), \(what): \(color) instead of \(source)") }
                }
                for format in [VideoExportFormat.mp4, .hevc, .prores422] where VideoExportFormat.available.contains(format) {
                    check(try shown(try await export(document, try settings(format))), "\(format)")
                }
                let gif = directory.appendingPathComponent(UUID().uuidString + ".gif")
                try await GIFExporter.export(try VideoEditorExporter(document: document).gifRequest(try settings(.gif), outputURL: gif))
                check(try shown(try picture(gif)), "GIF")
                if colors == VideoEncodingSettings.colorProperties {
                    // Record GIF, which turns macshot's own takes into GIFs.
                    let recorded = directory.appendingPathComponent(UUID().uuidString + ".gif")
                    try await RecordingGIFConverter.convert(source: movie, to: recorded, fps: 15, scale: 1, cancellation: .init(), progress: { _ in })
                    check(try shown(try picture(recorded)), "Record GIF")
                }
                // The same composition the preview plays.
                let request = try VideoEditorExporter(document: document).frameRequest(at: 0, trim: 0...0.1, settings: VideoExportSettings())
                check(try shown(try await VideoFrameGrab.image(request)), "a picture of a frame")
            }
        }
    }

    // MARK: Size

    /// A square of a wide take: all of the picture in the middle, in its own
    /// shape, and the project's background above and below.
    func testACustomSizeIsFilledWithTheBackground() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 3) { _, context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 115, y: 45, width: 90, height: 90))
        }
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.render]) {
            $0.look.frame.background.kind = .color
            $0.look.frame.background.color = VideoRGBA(0, 0, 1)
        }
        var settings = try settings(.mp4)
        settings.mp4Resolution = .exact(width: 480, height: 480)
        let file = try ExportedMovie.read(try await export(document, settings))
        XCTAssertEqual(file.size, CGSize(width: 480, height: 480))
        let frame = try XCTUnwrap(file.frames(limit: 1).first)
        func color(_ x: Int, _ y: Int) throws -> String {
            let (blue, green, red) = (try pixel(frame, x, y)[0] > 128, try pixel(frame, x, y)[1] > 128, try pixel(frame, x, y)[2] > 128)
            return red ? (green && blue ? "white" : "red") : (blue ? "blue" : "black")
        }
        // The take is 480 by 270 here, from 105 to 375.
        for (y, expected) in [(3, "blue"), (99, "blue"), (111, "red"), (240, "white"), (369, "red"), (381, "blue"), (476, "blue")] {
            XCTAssertEqual(try color(240, y), expected, "at \(y)")
        }
        for x in [3, 476] { XCTAssertEqual(try color(x, 240), "red", "as wide as the canvas") }
        let across = try (0..<480).filter { try color($0, 240) == "white" }.count
        let down = try (0..<480).filter { try color(240, $0) == "white" }.count
        XCTAssertEqual(across, 135, accuracy: 3)
        XCTAssertEqual(down, 135, accuracy: 3, "never stretched")
    }

    /// The panel says how large a ProRes file gets at most.
    func testProResFilesAreNoLargerThanSaid() async throws {
        for size in [CGSize(width: 640, height: 360), CGSize(width: 960, height: 540), CGSize(width: 1440, height: 900)] {
            // The two hardest pictures: noise and a screen full of small text.
            let movie = try await ExportFixture.movie(in: directory, size: size, frames: 6, tones: [440]) {
                if $0.isMultiple(of: 2) { ExportFixture.noise($0, in: $1) } else { ExportFixture.text($0, in: $1) }
            }
            let document = try await ExportFixture.document(movie, in: directory)
            for format in [VideoExportFormat.prores422, .prores4444] where VideoExportFormat.available.contains(format) {
                let settings = try settings(format)
                guard case .upTo(let said) = VideoEditorExporter(document: document).forecast(settings).fileSize else {
                    XCTFail("\(format) says nothing")
                    continue
                }
                let url = try await export(document, settings)
                let bytes = try XCTUnwrap(FileManager.default.currentSize(ofFileAt: url))
                XCTAssertLessThanOrEqual(bytes, said, "\(format), \(size)")
                XCTAssertGreaterThan(bytes, said / 2, "\(format), \(size)")
            }
        }
    }

    // MARK: Frame rate

    /// 60 fps from a 30 fps take: the camera moves in every new frame, and
    /// without anything that moves there are no new frames.
    func testNewFramesShowNewMotionOrAreNotMade() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 640, height: 360), frames: 30) { _, context in
            ExportFixture.text(0, in: context)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        var settings = try settings(.mp4)
        settings.frameRate = .fixed(60)
        // Saving would copy the source, as nothing changes; the job renders
        // all the same.
        let still = try await export(document, settings)
        XCTAssertEqual(try ExportedMovie.read(still).frameTimes.count, 30)
        document.edit([.render, .segments]) { $0.zooms = [VideoZoomSegment(startTime: 0, endTime: 1)] }
        let zoomed = try await export(document, settings)
        let file = try ExportedMovie.read(zoomed)
        XCTAssertEqual(file.frameTimes.count, 60)
        XCTAssertEqual(file.duration, 1, accuracy: 0.0001)
        for (index, time) in file.frameTimes.enumerated() { XCTAssertEqual(time, Double(index) / 60, accuracy: 0.0005) }
        let frames = try file.frames()
        // While the camera moves in, two neighbours never show the same.
        let moving = try (4..<12).map { try ExportedMovie.similarity(frames[$0], frames[$0 + 1]) }
        for (index, similarity) in moving.enumerated() { XCTAssertLessThan(similarity, 40, "frames \(index + 4) and \(index + 5) are the same") }
    }

    // MARK: Sound alone

    func testASoundAloneIsAsLongAsTheEdit() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 60, tones: [440])
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .render]) {
            $0.trimStart = 0.5
            $0.freezes = [VideoFreezeSegment(atTime: 1.9, holdDuration: 1)]
        }
        let duration = VideoRenderPlanner.outputDuration(project: document.project)
        XCTAssertEqual(duration, 2.5, accuracy: 0.001)
        let url = try await export(document, try settings(.audio))
        XCTAssertEqual(url.pathExtension, "m4a")
        XCTAssertEqual(try brand(url), "M4A ")
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        XCTAssertTrue(asset.tracks(withMediaType: .video).isEmpty)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 1)
        XCTAssertEqual(asset.duration.seconds, duration, accuracy: 0.001, "the held frame at the end is silent, not missing")
        XCTAssertGreaterThan(try XCTUnwrap(AudioTones.levels(in: asset, frequencies: [440]).first?.first), 0.05)
    }

    func testAVideoWithoutSoundHasNoSoundToExport() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory), in: directory)
        let settings = try settings(.audio)
        let exporter = VideoEditorExporter(document: document)
        XCTAssertThrowsError(try exporter.mp4Job(settings, outputURL: directory.appendingPathComponent("none.m4a"))) {
            XCTAssertEqual($0.localizedDescription, L("This video has no sound to export."))
        }
        XCTAssertEqual(exporter.forecast(settings).problem, L("This video has no sound to export."))
        document.edit([.timing, .render]) { $0.muted = true }
        XCTAssertThrowsError(try exporter.mp4Job(settings, outputURL: directory.appendingPathComponent("none.m4a")))
    }

    // MARK: Transparency

    /// The recording with rounded corners and padding over nothing: what an
    /// editing app puts over its own picture.
    func testProRes4444KeepsTheCanvasAroundTheRecordingTransparent() async throws {
        var settings = try settings(.prores4444)
        let movie = try await ExportFixture.movie(in: directory, frames: 3) { _, context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        }
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.timing, .render]) {
            $0.look.frame.enabled = true
            $0.look.frame.padding = 0.2
            $0.look.frame.cornerRadius = 64
            $0.look.frame.shadow = 0
        }
        settings.transparentBackground = true
        let transparent = try await export(document, settings)
        let clear = try XCTUnwrap(ExportedMovie.read(transparent).frames(limit: 1).first)
        let width = CVPixelBufferGetWidth(clear), height = CVPixelBufferGetHeight(clear)
        XCTAssertGreaterThan(width, 320)
        for (x, y) in [(2, 2), (width - 3, 2), (2, height - 3), (width - 3, height - 3), (width / 2, 4)] {
            XCTAssertLessThanOrEqual(try pixel(clear, x, y)[3], 1, "the canvas at \(x), \(y) is not transparent")
        }
        // The corner the rounding cut off is clear too, the picture is not.
        let left = (width - 320) / 2, top = (height - 180) / 2
        XCTAssertLessThanOrEqual(try pixel(clear, left + 1, top + 1)[3], 1)
        let middle = try pixel(clear, width / 2, height / 2)
        XCTAssertGreaterThanOrEqual(middle[3], 254)
        XCTAssertGreaterThan(middle[2], 200)

        settings.transparentBackground = false
        let opaque = try await export(document, settings)
        let filled = try XCTUnwrap(ExportedMovie.read(opaque).frames(limit: 1).first)
        XCTAssertGreaterThanOrEqual(try pixel(filled, 2, 2)[3], 254, "the background is drawn unless it is asked not to be")
    }

    // MARK: Large screens

    /// H.264 encoders stop at 4096 pixels. The others don't have to shrink a
    /// 5K screen.
    func testOnlyH264ShrinksA5KScreen() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 5120, height: 2880), frames: 2)
        let document = try await ExportFixture.document(movie, in: directory)
        let exporter = VideoEditorExporter(document: document)
        XCTAssertEqual(exporter.outputSize(VideoExportSettings()), CGSize(width: 4096, height: 2304))
        XCTAssertTrue(exporter.needsRender(VideoExportSettings()), "a copy would be larger than the menu says")
        for format in [VideoExportFormat.hevc, .prores422] where VideoExportFormat.available.contains(format) {
            let settings = try settings(format)
            XCTAssertEqual(exporter.outputSize(settings), CGSize(width: 5120, height: 2880))
            XCTAssertEqual(exporter.resolutionChoices(for: format).first?.size, CGSize(width: 5120, height: 2880))
            let file = try ExportedMovie.read(try await export(document, settings))
            XCTAssertEqual(file.size, CGSize(width: 5120, height: 2880))
            XCTAssertEqual(file.frameTimes.count, 2)
        }
    }

    // MARK: One value decides

    func testExtensionsAndTypesBelongTogether() {
        for format in VideoExportFormat.allCases {
            XCTAssertTrue(format.contentType.tags[.filenameExtension]?.contains(format.fileExtension) == true, "\(format)")
            XCTAssertEqual(format.fileType == nil, format == .gif)
            XCTAssertEqual(format.keepsTransparency, format == .prores4444)
        }
        #if !OFFLINE
        XCTAssertEqual(VideoExportFormat.allCases.map { UploadPayload.mediaType(of: URL(fileURLWithPath: "/take." + $0.fileExtension)) },
                       ["video/mp4", "video/mp4", "video/quicktime", "video/quicktime", "image/gif", "audio/mp4"])
        #endif
    }
}
