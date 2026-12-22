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
