import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// What a recording that fills the canvas shows: the window that follows the
/// pointer, with everything on the recording where it belongs and everything
/// on the picture where it was put. Read from the pixels of finished frames.
@MainActor
final class VideoFillPictureTests: XCTestCase {
    private var directory: URL!
    private var take: FilledTakeFixture!
    private var document: VideoEditorDocument { take.document }

    /// The pointer works on the left, clicks on the right at 3.1 s, and comes
    /// back to the middle.
    private static let stops: [FilledTakeFixture.Stop] = [
        .init(time: 0, x: 0.2), .init(time: 3, x: 0.8, y: 0.6, clicks: true), .init(time: 6, x: 0.5, y: 0.3),
    ]

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        take = try await FilledTakeFixture.make(in: directory, stops: Self.stops)
        take.fill()
    }

    override func tearDown() async throws {
        take?.document.saveNow(synchronously: true)
        take = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func path() throws -> VideoFollowPath {
        try XCTUnwrap(VideoRenderPlanner(document: document).shownPath(options: .init()))
    }

    /// Frames, 30 a second, at which the window's left edge is in `range`, that
    /// many pixels of the recording apart.
    private func frames(_ path: VideoFollowPath, withEdgeIn range: ClosedRange<CGFloat>, apart: CGFloat) -> [Double] {
        var last = -CGFloat.infinity
        return (0..<240).map { Double($0) / 30 }.filter { t in
            let x = path.origin(at: t).x
            guard range.contains(x), abs(x - last) >= apart else { return false }
            last = x
            return true
        }
    }

    private func picture(_ color: CGColor) throws -> String {
        let name = "overlay-\(UUID().uuidString.prefix(6)).png"
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let url = try XCTUnwrap(document.projectMediaURL(name))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return name
    }

    private func assertSame(_ a: CGRect?, _ b: CGRect?, within accuracy: CGFloat = 1, _ message: String, line: UInt = #line) {
        guard let a, let b else { return XCTFail("\(message): \(String(describing: a)) against \(String(describing: b))", line: line) }
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.maxX, b.maxX), (a.maxY, b.maxY)] {
            XCTAssertEqual(x, y, accuracy: accuracy, "\(message): \(a) against \(b)", line: line)
        }
    }

    private static func similarity(_ a: RenderedFrame, _ b: RenderedFrame) -> Double {
        guard a.width == b.width, a.height == b.height else { return 0 }
        var sum = 0
        for i in 0..<a.bytes.count { let d = Int(a.bytes[i]) - Int(b.bytes[i]); sum += d * d }
        return sum == 0 ? 99 : 10 * log10(255 * 255 * Double(a.bytes.count) / Double(sum))
    }

    // MARK: The recording

    func testEveryFrameShowsWhereThePathIs() async throws {
        for (aspect, size) in [(VideoAspectRatio.vertical9x16, [202, 360]), (.square, [360, 360]), (.portrait4x5, [288, 360])] {
            take.fill(aspect)
            let path = try path()
            XCTAssertFalse(path.isFixed)
            var edges: [CGFloat] = []
            for frame in [0, 84, 88, 92, 96, 100, 150, 186, 238] {
                let time = Double(frame) / 30, picture = try await take.picture(at: time)
                XCTAssertEqual([picture.width, picture.height], size, "the window's own pixels")
                let origin = path.origin(at: time)
                // One step of a color is three pixels of the recording.
                for (x, y) in [(0.05, 0.05), (0.95, 0.05), (0.5, 0.5), (0.05, 0.95), (0.95, 0.95)] {
                    let place = take.place(in: picture, x, y)
                    XCTAssertEqual(place.x, origin.x + CGFloat(x) * path.window.size.width, accuracy: 6, "\(aspect) at \(time) s")
                    XCTAssertEqual(place.y, CGFloat(y) * 360, accuracy: 6, "\(aspect) at \(time) s")
                }
                edges.append(origin.x)
            }
            XCTAssertGreaterThan(try XCTUnwrap(edges.max()) - XCTUnwrap(edges.min()), 150, "\(aspect): it has to go somewhere")
        }
    }

    func testAWindowThatIsPutSomewhereStaysThere() async throws {
        take.fill(follows: false)
        for (position, edge) in [(CGPoint(x: 0.5, y: 0.5), 219.0), (CGPoint(x: 0, y: 0.5), 0), (CGPoint(x: 1, y: 0.5), 438)] {
            document.edit([.render]) { $0.look.frame.windowPosition = position }
            for time in [0.5, 4.0] {
                let picture = try await take.picture(at: time)
                XCTAssertEqual(take.place(in: picture, 0.5, 0.5).x, edge + 101, accuracy: 4, "\(position) at \(time) s")
            }
        }
    }

    func testAZoomLooksAtThePointerTooAndStaysInTheRecording() async throws {
        // On the left half the pointer is near the edge.
        document.edit([.render, .segments]) {
            $0.zooms = [VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2, fadeIn: 0, fadeOut: 0, followsCursor: true)]
        }
        for (time, x, y) in [(2.0, 0.2, 0.5), (5.0, 0.8, 0.6)] {
            let picture = try await take.picture(at: time)
            let left = take.place(in: picture, 0.05, 0.5), right = take.place(in: picture, 0.95, 0.5)
            XCTAssertEqual(right.x - left.x, 0.9 * 101, accuracy: 4, "twice as close")
            let middle = take.place(in: picture, 0.5, 0.5)
            XCTAssertEqual(middle.x, CGFloat(x) * 640, accuracy: 101 / 2 * 0.5, "the pointer is around the middle")
            XCTAssertEqual(middle.y, CGFloat(y) * 360, accuracy: 180 / 2 * 0.5)
        }
        // One that looks at a place takes the window there.
        document.edit([.render, .segments]) {
            $0.zooms = [VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2, center: CGPoint(x: 1, y: 0), fadeIn: 0, fadeOut: 0)]
        }
        let corner = try await take.picture(at: 2)
        let middle = take.place(in: corner, 0.5, 0.5)
        XCTAssertEqual(middle.x, 640 - 101 / 2, accuracy: 4)
        XCTAssertEqual(middle.y, 90, accuracy: 4)
    }

    func testMotionBlurFollowsTheWindowAndDoesntReachOverACut() async throws {
        let sharp = try path()
        let time = try XCTUnwrap(frames(sharp, withEdgeIn: 150...280, apart: 0).first)
        document.edit([.render]) { $0.look.zoom.motionBlur = 1 }
        let blurred = try await take.picture(at: time), middle = take.place(in: blurred, 0.5, 0.2)
        let earlier = sharp.middle(at: time - VideoSceneRenderer.maxShutter).x, now = sharp.middle(at: time).x
        XCTAssertGreaterThan(now - earlier, 6, "it moves fast enough to tell")
        // A color that is off by one is three pixels of the recording.
        XCTAssertEqual(middle.x, (earlier + now) / 2, accuracy: 4, "the middle of where it was while the shutter was open")

        // From the left straight to the right: what the frame after a cut shows
        // is on the right alone.
        document.edit([.render, .timing, .segments]) { $0.cuts = [VideoCutSegment(startTime: 2, endTime: 4)] }
        let after = try await take.picture(at: 2)
        XCTAssertEqual(take.place(in: after, 0.5, 0.2).x, try path().middle(at: 4).x, accuracy: 4)
    }

    /// All pictures that a blurred frame is made of count the same. With something
    /// covered in them, only one of three did, and the frame was a third as bright.
    func testAFrameKeepsItsBrightnessWhileTheWindowMoves() async throws {
        let time = try XCTUnwrap(frames(path(), withEdgeIn: 150...280, apart: 0).first)
        for style in [VideoCensorSegment.Style.solid, .pixelate, .blur] {
            var pictures: [RenderedFrame] = []
            for blur in [0, 0.5] {
                document.edit([.render, .segments]) {
                    $0.look.zoom.motionBlur = blur
                    $0.censors = [VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.46, y: 0.4, width: 0.08, height: 0.1), style: style,
                                                     fadeIn: 0, fadeOut: 0)]
                }
                pictures.append(try await take.picture(at: time))
            }
            for (x, y) in [(20, 30), (182, 30), (101, 300), (20, 330), (182, 330)] {
                let sharp = pictures[0][x, y], blurred = pictures[1][x, y]
                for (a, b) in zip(sharp, blurred) { XCTAssertEqual(a, b, accuracy: 6, "\(style): \(blurred) instead of \(sharp)") }
            }
        }
    }

    // MARK: On the recording

    func testACensorCoversTheSameContentWhileTheWindowMoves() async throws {
        document.edit([.render, .segments]) {
            $0.censors = [VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.46, y: 0.4, width: 0.08, height: 0.2), style: .solid,
                                             fadeIn: 0, fadeOut: 0)]
        }
        let path = try path(), times = frames(path, withEdgeIn: 150...288, apart: 15)
        XCTAssertGreaterThanOrEqual(times.count, 3)
        for time in times {
            let picture = try await take.picture(at: time), edge = path.origin(at: time).x
            let box = FilledTakeFixture.box(in: picture) { $0.allSatisfy { $0 < 20 } }
            assertSame(box?.offsetBy(dx: edge, dy: 0), CGRect(x: 294.4, y: 144, width: 51.2, height: 72), within: 1.6, "at \(time) s")
        }
    }

    func testADrawingPointsAtTheSameContentWhileTheWindowMoves() async throws {
        let square = Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 300, y: 160), endPoint: NSPoint(x: 340, y: 200),
                                color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), strokeWidth: 2)
        document.edit([.render, .segments]) {
            $0.annotations = [VideoAnnotationSegment(startTime: 0, endTime: 8, canvasSize: FilledTakeFixture.size,
                                                     annotationData: AnnotationSerializer.encode([square]) ?? Data(),
                                                     fadeIn: 0, fadeOut: 0, entrance: .none, exit: .none)]
        }
        let path = try path(), times = frames(path, withEdgeIn: 150...288, apart: 30)
        XCTAssertGreaterThanOrEqual(times.count, 3)
        for time in times {
            let picture = try await take.picture(at: time), edge = path.origin(at: time).x
            let box = FilledTakeFixture.box(in: picture) { $0[2] > 180 && $0[0] < 60 && $0[1] < 60 }
            assertSame(box?.offsetBy(dx: edge, dy: 0), CGRect(x: 300, y: 160, width: 40, height: 40), within: 2, "at \(time) s")
        }
    }

    func testThePointerAndItsClicksLandOnTheirTarget() async throws {
        // On the way to the button, on it, and on the way back.
        let click = Self.stops[1].clickTime
        for time in [2.9, click + 0.15, 5.9] {
            let plain = try await take.picture(at: time)
            // The moment its frame was recorded at, for the window and the pointer.
            let moment = (time * 30).rounded(.down) / 30, edge = try path().origin(at: moment)
            let pointer = try XCTUnwrap(document.recording?.rawPosition(at: moment))
            let place = CGPoint(x: pointer.x * 640 - edge.x, y: pointer.y * 360 - edge.y)
            XCTAssertTrue(CGRect(x: 4, y: 4, width: 194, height: 352).contains(place), "it shows at \(time) s: \(place)")

            document.edit([.render]) {
                $0.look.cursor.show = true
                // The system's arrow has no picture without a window server.
                $0.look.cursor.appearance = .dot
                $0.look.cursor.clickEffect = .none
                $0.look.cursor.pressBounce = false
            }
            let dots = try await take.picture(at: time)
            let dot = try XCTUnwrap(FilledTakeFixture.difference(plain, dots))
            // It throws a little shadow downward.
            XCTAssertEqual(dot.midX, place.x, accuracy: 1.5, "at \(time) s")
            XCTAssertEqual(dot.midY, place.y, accuracy: 2.5, "at \(time) s")
            if time > click, time < click + 0.4 {
                document.edit([.render]) { $0.look.cursor.clickEffect = .ripple }
                let clicked = try await take.picture(at: time)
                let ring = try XCTUnwrap(FilledTakeFixture.difference(dots, clicked, over: 6))
                // It is a circle, and its right end is outside of the picture.
                XCTAssertGreaterThan(ring.height, 20)
                XCTAssertEqual(ring.minX + ring.height / 2, place.x, accuracy: 2)
                XCTAssertEqual(ring.midY, place.y, accuracy: 2)
            }
            document.edit([.render]) { $0.look.cursor.show = false }
        }
    }

    // MARK: On the picture

    func testTextsAndPicturesKeepTheirPlaceWhileTheWindowMoves() async throws {
        document.edit([.render, .segments]) { $0.look.frame.fillsCanvas = false; $0.look.frame.aspect = .auto }
        let cyan = try picture(CGColor(srgbRed: 0, green: 1, blue: 1, alpha: 1))
        document.edit([.render, .segments]) { project in
            project.texts = [VideoTextSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.1, y: 0.8, width: 0.8, height: 0.1), text: "",
                                              bgStyle: .solid, bgColor: .init(r: 1, g: 0, b: 1, a: 1), fadeIn: 0, fadeOut: 0)]
            // In a corner, where only the left end of the recording is.
            project.overlays = [VideoOverlaySegment(kind: .image, fileName: cyan, displayName: cyan, startTime: 0, duration: 8,
                                                    mediaDuration: 0, mediaSize: CGSize(width: 16, height: 16),
                                                    rect: CGRect(x: 0.05, y: 0.1, width: 0.1125, height: 0.2), fadeIn: 0, fadeOut: 0)]
        }
        take.fill()
        func text(_ picture: RenderedFrame) -> CGRect? { FilledTakeFixture.box(in: picture) { $0[0] > 180 && $0[1] < 90 && $0[2] > 180 } }
        func media(_ picture: RenderedFrame) -> CGRect? { FilledTakeFixture.box(in: picture) { $0[0] < 90 && $0[1] > 180 && $0[2] > 180 } }
        for time in [0.5, 3.1, 3.4, 5.0, 6.3] {
            let picture = try await take.picture(at: time)
            assertSame(text(picture), CGRect(x: 0.1 * 202, y: 288, width: 0.8 * 202, height: 36), within: 1.5, "text at \(time) s")
            // It took a fifth of the height, and now a fifth of the width, with as
            // much of what is left on either side.
            let side = 0.2 * 202.0, left = 32.0 / (640 - 72) * (202 - side), top = 36.0 / (360 - 72) * (360 - side)
            assertSame(media(picture), CGRect(x: left, y: top, width: side, height: side), within: 1.5, "picture at \(time) s")
        }
        // A zoom goes on under them.
        document.edit([.render, .segments]) {
            $0.zooms = [VideoZoomSegment(startTime: 0, endTime: 8, zoomLevel: 2, fadeIn: 0, fadeOut: 0, followsCursor: true)]
        }
        assertSame(text(try await take.picture(at: 5)), CGRect(x: 0.1 * 202, y: 288, width: 0.8 * 202, height: 36), within: 1.5, "zoomed")
    }

    // MARK: At the size of social clips

    /// Enlarged from 202 by 360 pixels. The recording can't get any sharper, but what
    /// is drawn over it is as sharp as the file is large.
    func testWhatIsDrawnOverAnEnlargedRecordingIsSharp() async throws {
        document.edit([.timing]) { $0.trimStart = 4.9; $0.trimEnd = 5.2 }
        var settings = VideoExportSettings()
        settings.resolution = .longEdge(1920)
        /// What the file shows at 5 s of the recording.
        func frame() async throws -> RenderedFrame {
            let file = directory.appendingPathComponent(UUID().uuidString + ".mp4")
            try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: file).export(to: file)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return RenderedFrame(try generator.copyCGImage(at: CMTime(value: 3, timescale: 30), actualTime: nil))
        }
        let plain = try await frame(), edge = try path().origin(at: 5).x
        XCTAssertEqual([plain.width, plain.height], [1080, 1920])
        for x in [0.1, 0.5, 0.9] {
            XCTAssertEqual(take.place(in: plain, x, 0.5).x, edge + CGFloat(x) * 202, accuracy: 8, "it shows the same")
        }
        /// The largest step from one pixel to the next.
        func steepest(_ picture: RenderedFrame, in box: CGRect) -> Int {
            var result = 0
            for y in stride(from: Int(box.minY), to: Int(box.maxY), by: 3) {
                for x in Int(box.minX)..<Int(box.maxX) - 1 { result = max(result, abs(picture[x + 1, y][2] - picture[x, y][2])) }
            }
            return result
        }
        let layers: [(String, (VideoProject) -> Void)] = [
            ("a title", { $0.texts = [VideoTextSegment(startTime: 0, endTime: 8, text: "A title", bgStyle: .none, fadeIn: 0, fadeOut: 0)] }),
            ("a caption", { $0.captions = [VideoCaptionSegment(startTime: 0, endTime: 8, text: "what is said")] }),
            ("the pointer", { $0.look.cursor.show = true; $0.look.cursor.appearance = .dot }),
        ]
        let before = document.project.look.cursor
        for (name, add) in layers {
            document.edit([.render, .segments], add)
            let picture = try await frame()
            let box = try XCTUnwrap(FilledTakeFixture.difference(plain, picture), name)
            // Drawn at the recording's size and enlarged, a step would take five pixels.
            XCTAssertGreaterThan(steepest(picture, in: box), 90, name)
            document.edit([.render, .segments]) { $0.texts = []; $0.captions = []; $0.look.cursor = before }
        }
    }

    // MARK: The same everywhere

    /// Everything at once, played by the preview, saved in a file and saved as
    /// a single frame.
    func testThePreviewTheFileAndASingleFrameShowTheSame() async throws {
        document.edit([.render, .timing, .segments]) { project in
            project.look.cursor = VideoCursorStyle()
            project.look.cursor.appearance = .dot
            project.look.zoom.motionBlur = 0.5
            project.zooms = [VideoZoomSegment(startTime: 2.5, endTime: 5, zoomLevel: 1.8, followsCursor: true)]
            project.censors = [VideoCensorSegment(startTime: 1, endTime: 7, rect: CGRect(x: 0.46, y: 0.4, width: 0.08, height: 0.2), style: .solid)]
            project.texts = [VideoTextSegment(startTime: 0.5, endTime: 7.5, text: "A title that is longer than one line")]
            project.captions = [VideoCaptionSegment(startTime: 1, endTime: 7, text: "and what is said")]
            project.trimStart = 0.5
            project.trimEnd = 7.5
            project.cuts = [VideoCutSegment(startTime: 1.5, endTime: 2.2)]
            project.speeds = [VideoSpeedSegment(startTime: 5, endTime: 7, speedFactor: 4)]
            project.freezes = [VideoFreezeSegment(atTime: 3.2, holdDuration: 0.5)]
        }
        let file = directory.appendingPathComponent("file.mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: file).export(to: file)
        let saved = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        let planner = VideoRenderPlanner(document: document)
        let timeline = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false, isPreview: true)
        var options = VideoRenderPlanner.Options()
        options.exactPointer = true
        let shown = AVAssetImageGenerator(asset: timeline.composition)
        shown.videoComposition = try planner.videoComposition(project: document.project, processed: timeline, options: options)
        for generator in [saved, shown] {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let end = VideoRenderPlanner.outputDuration(project: document.project)
        XCTAssertEqual(end, 7 - 0.7 - 1.5 + 0.5, accuracy: 0.01)
        for frame in stride(from: 2, to: Int(end * 30), by: 9) {
            // The preview plays the half second before the trim as well.
            let preview = RenderedFrame(try shown.copyCGImage(at: CMTime(value: CMTimeValue(frame + 15), timescale: 30), actualTime: nil))
            let export = RenderedFrame(try saved.copyCGImage(at: CMTime(value: CMTimeValue(frame), timescale: 30), actualTime: nil))
            let single = try await take.picture(at: Double(frame) / 30)
            XCTAssertGreaterThan(Self.similarity(preview, single), 45, "the preview at frame \(frame)")
            XCTAssertGreaterThan(Self.similarity(export, single), 34, "the file at frame \(frame)")
        }
    }

    /// The frames of a movie, or of what the preview plays, 30 a second.
    private func player(_ asset: AVAsset, _ composition: AVVideoComposition? = nil) -> (Int) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return { try generator.copyCGImage(at: CMTime(value: CMTimeValue($0), timescale: 30), actualTime: nil) }
    }

    /// A custom size can have another shape than the canvas. The picture is in the
    /// middle of it then, the same as in the preview, and beside it is background.
    /// The pointer, its clicks and drawings went on over that.
    func testAFileOfAnotherShapeShowsThePictureAndNothingBesideIt() async throws {
        document.edit([.render, .segments, .timing]) { project in
            project.look.frame.background.kind = .color
            project.look.frame.background.color = VideoRGBA(0.8, 0.8, 0.8)
            // From before the pointer leaves the left until after the click.
            project.trimStart = 2.4
            project.trimEnd = 5.4
        }
        var settings = VideoExportSettings()
        settings.resolution = try XCTUnwrap(.custom(640, 360))
        // How the file is drawn, and what compression makes of that: edges get softer.
        func export() async throws -> [(name: String, frame: (Int) throws -> CGImage, limit: Double, edge: Int)] {
            let exporter = VideoEditorExporter(document: document), url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
            let prepared = try exporter.prepare(exporter.options(for: settings), includeAudio: false, frameDuration: document.frameDuration)
            try await exporter.mp4Job(settings, outputURL: url).export(to: url)
            return [("drawn", player(prepared.processed.composition, prepared.composition), 45, 0), ("saved", player(AVURLAsset(url: url)), 30, 4)]
        }
        func part(_ image: CGImage, _ columns: Range<Int>) throws -> RenderedFrame {
            RenderedFrame(try XCTUnwrap(image.cropping(to: CGRect(x: columns.lowerBound, y: 0, width: columns.count, height: image.height))))
        }
        let bare = try await export().map { try $0.frame(0) }
        XCTAssertEqual(bare.map(\.width) + bare.map(\.height), [640, 640, 360, 360])

        func square(_ x: Double, _ y: Double) -> Annotation {
            Annotation(tool: .filledRectangle, startPoint: NSPoint(x: x, y: y), endPoint: NSPoint(x: x + 40, y: y + 40),
                       color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), strokeWidth: 2)
        }
        // The window of 202 pixels rests at 219: one is on its edge, the others are beyond.
        let drawings = AnnotationSerializer.encode([square(60, 40), square(400, 260), square(560, 40)]) ?? Data()
        document.edit([.render, .segments]) { project in
            project.look.cursor = VideoCursorStyle()
            project.look.cursor.appearance = .dot
            project.annotations = [VideoAnnotationSegment(startTime: 0, endTime: 8, canvasSize: FilledTakeFixture.size, annotationData: drawings,
                                                          fadeIn: 0, fadeOut: 0, entrance: .none, exit: .none)]
            project.censors = [VideoCensorSegment(startTime: 0, endTime: 8, rect: CGRect(x: 0.62, y: 0.3, width: 0.12, height: 0.2), style: .solid,
                                                  fadeIn: 0, fadeOut: 0)]
        }
        let click = Int(((Self.stops[1].clickTime - 2.4) * 30).rounded())
        for (name, change) in [
            ("a window that stays", { $0.look.frame.followsPointer = false; $0.look.cursor.clickEffect = .ripple }),
            // It darkens everything but the place of the click.
            ("one that follows, with a zoom", {
                $0.look.frame.followsPointer = true
                $0.look.cursor.clickEffect = .spotlight
                $0.look.zoom.motionBlur = 0.5
                $0.zooms = [VideoZoomSegment(startTime: 3.4, endTime: 5, zoomLevel: 1.8, followsCursor: true)]
            }),
        ] as [(String, (VideoProject) -> Void)] {
            document.edit([.render, .segments], change)
            let planner = VideoRenderPlanner(document: document)
            let timeline = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false, isPreview: true)
            var options = VideoRenderPlanner.Options()
            options.exactPointer = true
            let preview = player(timeline.composition, try planner.videoComposition(project: document.project, processed: timeline, options: options))
            let files = try await export()
            for frame in [3, 14, click + 4, 45, 84] {
                let single = try await take.picture(at: Double(frame) / 30), message = "\(name), frame \(frame)"
                XCTAssertEqual([single.width, single.height], [202, 360], "its own pixels, whatever size the file has")
                XCTAssertGreaterThan(Self.similarity(RenderedFrame(try preview(frame + 72)), single), 45, "\(message): the preview")
                for (file, plain) in zip(files, bare) {
                    let whole = try file.frame(frame)
                    XCTAssertGreaterThan(Self.similarity(try part(whole, 219..<421), single), file.limit, "\(message): the file, \(file.name)")
                    for columns in [0..<219 - file.edge, 421 + file.edge..<640] {
                        let beside = FilledTakeFixture.difference(try part(whole, columns), try part(plain, columns))
                        XCTAssertNil(beside, "\(message): beside the picture in the file, \(file.name), from \(columns.lowerBound)")
                    }
                }
            }
        }
    }

    /// The preview is smaller than the file, on a canvas rounded to other sides.
    func testASmallerPictureShowsTheSame() async throws {
        let planner = VideoRenderPlanner(document: document)
        let path = try path()
        for scale in [0.37, 0.5, 3] as [CGFloat] {
            let timeline = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false, isPreview: true)
            var options = VideoRenderPlanner.Options()
            options.scale = scale
            let shown = AVAssetImageGenerator(asset: timeline.composition)
            shown.videoComposition = try planner.videoComposition(project: document.project, processed: timeline, options: options)
            shown.requestedTimeToleranceBefore = .zero
            shown.requestedTimeToleranceAfter = .zero
            for frame in [30, 93, 99, 150] {
                let picture = RenderedFrame(try shown.copyCGImage(at: CMTime(value: CMTimeValue(frame), timescale: 30), actualTime: nil))
                XCTAssertEqual(CGFloat(picture.height), 360 * scale, accuracy: 2)
                let edge = path.origin(at: Double(frame) / 30).x
                for x in [0.1, 0.5, 0.9] {
                    XCTAssertEqual(take.place(in: picture, x, 0.5).x, edge + CGFloat(x) * 202, accuracy: 5, "scale \(scale), frame \(frame)")
                }
            }
        }
    }
}
