import AVFoundation
import ImageIO
import XCTest

/// "Save Frame…" and its neighbours give the picture the export has at that
/// moment, not something close to it.
@MainActor
final class VideoFrameGrabTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// How a player shows the values in an exported frame.
    private var movieColors: CGColorSpace?

    /// The picture in the movie's values, to compare it with a decoded frame.
    private func pixels(_ image: CGImage) throws -> CVPixelBuffer {
        let colors = try XCTUnwrap(movieColors)
        return try ExportFixture.picture(CGSize(width: image.width, height: image.height)) { context in
            CGContext(data: context.data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: context.bytesPerRow,
                      space: colors, bitmapInfo: context.bitmapInfo.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private func export(_ document: VideoEditorDocument, _ settings: VideoExportSettings = VideoExportSettings()) async throws -> [CVPixelBuffer] {
        let output = directory.appendingPathComponent(UUID().uuidString + "." + settings.format.fileExtension)
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: output).export(to: output)
        movieColors = try AVAssetImageGenerator(asset: AVURLAsset(url: output)).copyCGImage(at: .zero, actualTime: nil).colorSpace
        return try ExportedMovie.read(output).frames()
    }

    /// A take in a frame, with everything that moves the clock: a trim, a
    /// cut, a faster part and a freeze.
    private func editedDocument() async throws -> VideoEditorDocument {
        let movie = try await ExportFixture.movie(in: directory, frames: 60)
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.render, .timing, .segments]) { project in
            project.look.frame.enabled = true
            project.look.frame.padding = 0.1
            project.look.frame.cornerRadius = 20
            project.zooms = [VideoZoomSegment(startTime: 0.3, endTime: 1.6)]
            project.trimStart = 0.4
            project.trimEnd = 1.8
            project.cuts = [VideoCutSegment(startTime: 0.8, endTime: 1.0)]
            project.speeds = [VideoSpeedSegment(startTime: 1.2, endTime: 1.4, speedFactor: 2)]
            project.freezes = [VideoFreezeSegment(atTime: 0.6, holdDuration: 0.3)]
        }
        return document
    }

    func testAFrameIsTheExportsFrame() async throws {
        let document = try await editedDocument()
        let exported = try await export(document)
        let exporter = VideoEditorExporter(document: document)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        let start = playback.compositionTime(forSource: 0.4), end = playback.compositionTime(forSource: 1.8)
        XCTAssertEqual(end - start, Double(exported.count) / 30, accuracy: 0.0001)
        // Before, at the start of, in and after the freeze; after the cut;
        // in the faster part; the last frame.
        for index in [0, 5, 6, 10, 14, 15, 20, 28, exported.count - 1] {
            for offset in [0.0, 0.02] {
                let request = try exporter.frameRequest(at: start + Double(index) / 30 + offset, trim: start...end,
                                                        settings: VideoExportSettings())
                let picture = try pixels(try await VideoFrameGrab.image(request))
                XCTAssertGreaterThan(try ExportedMovie.similarity(picture, exported[index]), 38, "frame \(index), \(offset) s later")
            }
        }
    }

    /// Compares every frame of the edit's file with the frame saved there, and
    /// returns the numbers in the file.
    private func checkEveryFrame(of document: VideoEditorDocument) async throws -> [Int] {
        let numbers = try await export(document).map(ExportedMovie.number)
        let exporter = VideoEditorExporter(document: document)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        for (index, number) in numbers.enumerated() {
            let time = Double(index) / 30
            let request = try exporter.frameRequest(at: time, trim: playback.editRange, settings: VideoExportSettings())
            let shown = ExportedMovie.number(of: try pixels(try await VideoFrameGrab.image(request)))
            // Where a part plays at another speed, a frame of the recording can
            // start at just this moment. Rounding decides which of the two shows.
            let source = playback.sourceTime(forComposition: time)
            let isTie = abs(source * 30 - (source * 30).rounded()) < 0.0001
                && document.project.speeds.contains { $0.startTime < source && source < $0.endTime }
            XCTAssertTrue(shown == number || isTie && [1, 15].contains((shown - number + 16) % 16), "frame \(index): \(shown) instead of \(number)")
        }
        return numbers
    }

    /// A read that starts inside a freeze or a part at another speed never got
    /// its first frame at a third of all places in it, always the same ones.
    func testEveryFrameOfAStretchedPartCanBeRead() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, frames: 90), in: directory)
        document.edit([.render, .timing, .segments]) { project in
            project.cuts = [VideoCutSegment(startTime: 0.3, endTime: 0.5)]
            project.freezes = [VideoFreezeSegment(atTime: 0.6, holdDuration: 1.2)]
            project.speeds = [VideoSpeedSegment(startTime: 1, endTime: 1.9, speedFactor: 1.5), VideoSpeedSegment(startTime: 2.2, endTime: 2.6, speedFactor: 0.5)]
        }
        _ = try await checkEveryFrame(of: document)
    }

    /// Photos and QuickTime Player trim a movie without writing its pictures
    /// again: the file keeps some of what was cut off and says where it starts.
    func testAMovieThatWasTrimmedBefore() async throws {
        let whole = AVURLAsset(url: try await ExportFixture.movie(in: directory, frames: 90))
        let trimmed = directory.appendingPathComponent("trimmed.mp4")
        let session = try XCTUnwrap(AVAssetExportSession(asset: whole, presetName: AVAssetExportPresetPassthrough))
        session.outputURL = trimmed
        session.outputFileType = .mp4
        session.timeRange = CMTimeRange(start: CMTime(value: 22, timescale: 30), end: CMTime(value: 80, timescale: 30))
        await session.export()
        XCTAssertEqual(session.status, .completed, "\(String(describing: session.error))")
        let document = try await ExportFixture.document(trimmed, in: directory)
        document.edit([.render, .timing, .segments]) { project in
            project.freezes = [VideoFreezeSegment(atTime: 0.6, holdDuration: 0.5)]
            project.speeds = [VideoSpeedSegment(startTime: 1, endTime: 1.6, speedFactor: 1.5)]
        }
        let numbers = try await checkEveryFrame(of: document)
        XCTAssertEqual(numbers.first, 22 % 16)
        // The freeze holds the frame the recording shows then.
        XCTAssertEqual(Set(numbers[18..<33]), [(22 + 18) % 16])
    }

    /// The playhead is a moment of the recording that the stage has sought.
    func testThePlayheadChoosesTheFrame() async throws {
        let document = try await editedDocument()
        let exported = try await export(document)
        let exporter = VideoEditorExporter(document: document)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        for (source, index) in [(0.4, 0), (0.5, 3), (1.1, 24), (1.8, exported.count - 1)] {
            playback.seek(toSource: source)
            let image = try await VideoFrameGrab.image(try exporter.frameRequest(under: playback, settings: VideoExportSettings()))
            XCTAssertGreaterThan(try ExportedMovie.similarity(try pixels(image), exported[index]), 38, "at \(source) s")
        }
        // The export has nothing there: the frame of the recording it is.
        for source in [0.1, 1.9] {
            playback.seek(toSource: source)
            let image = try await VideoFrameGrab.image(try exporter.frameRequest(under: playback, settings: VideoExportSettings()))
            XCTAssertEqual(ExportedMovie.number(of: try pixels(image)), Int((source * 30).rounded()) % 16, "at \(source) s")
        }
    }

    /// The size the canvas has, whatever size the export panel is set to.
    func testAFrameIsFullSize() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory), in: directory)
        var settings = VideoExportSettings()
        settings.format = .gif
        settings.gifResolution = .exact(width: 100, height: 100)
        let request = try VideoEditorExporter(document: document).frameRequest(at: 0, trim: 0...1, settings: settings)
        let image = try await VideoFrameGrab.image(request)
        XCTAssertEqual([image.width, image.height], [320, 180])
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB, "right even where a picture's profile is dropped")
        XCTAssertEqual(image.alphaInfo, .noneSkipFirst)
    }

    func testAFrameIsTransparentWhereTheExportIs() async throws {
        let document = try await editedDocument()
        // A shadow reaches into the corners.
        document.edit([.render]) { $0.look.frame.shadow = 0 }
        var settings = VideoExportSettings()
        settings.format = .prores4444
        settings.transparentBackground = true
        let image = try await VideoFrameGrab.image(
            try VideoEditorExporter(document: document).frameRequest(at: 0, trim: 0...1, settings: settings))
        let png = try XCTUnwrap(VideoFrameGrab.png(image, pointSize: CGSize(width: image.width, height: image.height)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let saved = NSBitmapImageRep(cgImage: try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        XCTAssertEqual(saved.colorAt(x: 2, y: 2)?.alphaComponent, 0)
        XCTAssertEqual(saved.colorAt(x: saved.pixelsWide / 2, y: saved.pixelsHigh / 2)?.alphaComponent, 1)
        settings.transparentBackground = false
        let filled = try await VideoFrameGrab.image(
            try VideoEditorExporter(document: document).frameRequest(at: 0, trim: 0...1, settings: settings))
        XCTAssertEqual(filled.alphaInfo, .noneSkipFirst)
    }

    /// A Retina take's frame is as large as the recorded area was on screen.
    func testPicturesCarryTheTakesResolution() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, frames: 2), in: directory)
        let image = try await VideoFrameGrab.image(
            try VideoEditorExporter(document: document).frameRequest(at: 0, trim: 0...1, settings: VideoExportSettings()))
        for (points, dpi) in [(CGSize(width: 160, height: 90), 144.0), (CGSize(width: 320, height: 180), 72)] {
            let flavors = try VideoFrameGrab.clipboardFlavors(image, pointSize: points)
            XCTAssertEqual(flavors.map(\.type), [.png, .tiff], "a picture, never a file")
            for data in flavors.map(\.data) + [try XCTUnwrap(VideoFrameGrab.png(image, pointSize: points))] {
                let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                XCTAssertEqual(try XCTUnwrap(properties[kCGImagePropertyDPIWidth] as? Double), dpi, accuracy: 0.5)
                XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 320)
            }
        }
    }

    func testMomentsBelongToTheFrameThatShowsThen() {
        let frame = CMTime(value: 1, timescale: 30)
        func index(_ seconds: Double, _ duration: Double = 1) -> Double {
            (VideoFrameGrab.frameTime(at: seconds, frameDuration: frame, duration: duration).seconds * 30).rounded()
        }
        XCTAssertEqual(index(0), 0)
        XCTAssertEqual(index(0.0332), 0)
        XCTAssertEqual(index(1.0 / 30 - 1e-9), 1, "a hair before the frame it was put on")
        XCTAssertEqual(index(0.5), 15)
        XCTAssertEqual(index(1), 29, "the end shows the last frame")
        XCTAssertEqual(index(99), 29)
        for odd in [-1, Double.nan, .infinity] { XCTAssertEqual(index(odd), 0) }
        XCTAssertEqual(index(0.5, 0), 0)
    }
}
