import AVFoundation
import XCTest

/// A recording that fills the canvas together with what else can take the
/// picture: the webcam in its layouts, inserted clips, and an edit that holds
/// the recording.
@MainActor
final class VideoFillCameraTests: XCTestCase {
    private var directory: URL!
    private var take: FilledTakeFixture!
    private var document: VideoEditorDocument { take.document }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        take = try await FilledTakeFixture.make(in: directory, seconds: 6, stops: [.init(time: 0, x: 0.2), .init(time: 3, x: 0.7)], hasWebcam: true)
        take.fill()
        XCTAssertNotNil(document.cameraURL)
    }

    override func tearDown() async throws {
        take?.document.saveNow(synchronously: true)
        take = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func path() throws -> VideoFollowPath {
        try XCTUnwrap(VideoRenderPlanner(document: document).shownPath(options: .init()))
    }

    private func layout() throws -> VideoSceneLayout {
        try XCTUnwrap(VideoRenderPlanner(document: document).layout(for: document.project))
    }

    /// The lower half of a webcam frame is blue; the recording has none of it.
    private func isWebcam(_ color: [Int]) -> Bool { color[2] > 160 && color[0] < 90 && color[1] < 110 }
    private func isTitle(_ color: [Int]) -> Bool { color[0] > 180 && color[1] < 90 && color[2] > 180 }

    private func addTitle() {
        document.edit([.render, .segments]) { project in
            let shown = document.fillWindow?.resting ?? .zero
            project.texts = [VideoTextSegment(startTime: 0, endTime: 6, rect: CGRect(x: shown.minX + 0.1 * shown.width, y: 0.05, width: 0.8 * shown.width, height: 0.1),
                                              text: "", bgStyle: .solid, bgColor: .init(r: 1, g: 0, b: 1, a: 1), fadeIn: 0, fadeOut: 0)]
        }
    }

    private func color(_ picture: RenderedFrame, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        picture[Int(x * CGFloat(picture.width)), Int(y * CGFloat(picture.height))]
    }

    // MARK: The webcam

    func testSideBySideShowsTheSameWindowAndMoreBesideIt() async throws {
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 6, layout: .sideBySide, transition: 0)]
        }
        addTitle()
        let layout = try layout(), tiles = CameraStage.tiles(layout: layout, leads: false, split: CGFloat(VideoCameraLayoutSegment.defaultSplit))
        let tile = tiles.recording, path = try path()
        XCTAssertEqual(tile.width, 202, accuracy: 1, "nothing of the background is left")
        XCTAssertEqual(tile.height + tiles.camera.height, 360, accuracy: 2)
        // The whole height still shows, so there is more to see at the sides.
        let scale = tile.height / 360, shown = tile.width / scale
        XCTAssertGreaterThan(shown, 280)
        var titles: [CGRect] = []
        for time in [1.0, 3.1, 5.0] {
            let picture = try await take.picture(at: time)
            func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                take.place(in: picture, (tile.minX + x * tile.width) / 202, (tile.minY + y * tile.height) / 360)
            }
            let middle = min(max(path.middle(at: time).x, shown / 2), 640 - shown / 2)
            for x in [0.1, 0.5, 0.9] as [CGFloat] {
                XCTAssertEqual(place(x, 0.6).x, middle + (x - 0.5) * shown, accuracy: 6, "at \(time) s")
            }
            XCTAssertEqual(place(0.5, 0.95).y, 0.95 * 360, accuracy: 6)
            XCTAssertTrue(isWebcam(picture[Int(tiles.camera.midX), Int(tiles.camera.minY + 0.8 * tiles.camera.height)]))
            titles.append(try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isTitle)))
        }
        // All of the picture that texts are placed in fits on the tile.
        XCTAssertEqual(titles[0], titles[1])
        XCTAssertEqual(titles[0], titles[2])
        XCTAssertTrue(tile.insetBy(dx: -1, dy: -1).contains(titles[0]))
        XCTAssertEqual(titles[0].midX, tile.midX, accuracy: 1.5)
        XCTAssertEqual(titles[0].minY - tile.minY, 0.05 * tile.height, accuracy: 1.5)
    }

    /// A file of another shape has background beside the picture, and room for the
    /// recording and the webcam next to each other. What lies on the recording is as
    /// large as it is and ends where it does, on the way there too.
    func testInAFileOfAnotherShapeWhatLiesOnTheRecordingStaysOnIt() async throws {
        // From one end of the recording to the other.
        let bar = Annotation(tool: .filledRectangle, startPoint: NSPoint(x: -10, y: 250), endPoint: NSPoint(x: 650, y: 280),
                             color: NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1), strokeWidth: 2)
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 2, endTime: 4, layout: .sideBySide, transition: 0.6)]
            $0.annotations = [VideoAnnotationSegment(startTime: 0, endTime: 6, canvasSize: FilledTakeFixture.size,
                                                     annotationData: AnnotationSerializer.encode([bar]) ?? Data(), fadeIn: 0, fadeOut: 0,
                                                     entrance: .none, exit: .none)]
        }
        addTitle()
        var settings = VideoExportSettings()
        settings.resolution = try XCTUnwrap(.custom(640, 360))
        let planner = VideoRenderPlanner(document: document), options = VideoEditorExporter(document: document).options(for: settings)
        let layout = try XCTUnwrap(planner.layout(for: document.project, options: options))
        XCTAssertEqual(layout.videoRect, CGRect(x: 219, y: 0, width: 202, height: 360))
        let scene = planner.snapshot(project: document.project, layout: layout, options: options, webcamTrackID: 1)
        func isBar(_ color: [Int]) -> Bool { color[0] < 60 && color[1] > 200 && color[2] > 200 }
        for time in [1.0, 2.1, 2.2, 2.3, 2.4, 3.2, 4.2, 5.4] {
            let picture = try take.frame(ofFileWith: settings, at: time)
            XCTAssertEqual([picture.width, picture.height], [640, 360])
            let pose = scene.cameraMoment(at: time)?.pose, window = pose?.window ?? layout.videoRect
            let box = try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isBar), "at \(time) s")
            XCTAssertEqual(box.minX, window.minX, accuracy: 2, "at \(time) s")
            // The webcam can lie on its other end.
            XCTAssertLessThan(box.maxX, window.maxX + 2, "at \(time) s")
            if time < 2 || time > 5 { XCTAssertEqual(box.maxX, window.maxX, accuracy: 2, "at \(time) s") }
        }

        // The title takes as much of the window as ever, and the window has all of the
        // tile's height.
        let tiles = CameraStage.tiles(layout: layout, leads: false, split: CGFloat(VideoCameraLayoutSegment.defaultSplit))
        XCTAssertEqual(tiles.recording.height, 360)
        XCTAssertGreaterThan(tiles.recording.width, 300)
        let title = try XCTUnwrap(FilledTakeFixture.box(in: try take.frame(ofFileWith: settings, at: 3.2), of: isTitle))
        XCTAssertEqual(title.width, 0.8 * 202, accuracy: 2)
        XCTAssertEqual(title.midX, tiles.recording.midX, accuracy: 1.5)
        XCTAssertEqual(title.minY, 0.05 * 360, accuracy: 1.5)
        // The longest keystroke has room on it as well.
        let pose = try XCTUnwrap(scene.cameraMoment(at: 3.2)).pose
        XCTAssertLessThan(0.8 * layout.canvasSize.width * pose.areaScale, pose.area.width)
    }

    /// A webcam that fills the picture has all of such a file, and so has what lies on it.
    func testInAFileOfAnotherShapeAFullScreenWebcamAndItsTitleAreWhole() throws {
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 2, endTime: 5, layout: .fullScreen, transition: 0)]
            // The picture begins at 219 pixels, and this before it.
            $0.texts = [VideoTextSegment(startTime: 3, endTime: 4.5, rect: CGRect(x: 0.3, y: 0.7, width: 0.2, height: 0.1), text: "",
                                         bgStyle: .solid, bgColor: .init(r: 1, g: 0, b: 1, a: 1), fadeIn: 0, fadeOut: 0)]
        }
        var settings = VideoExportSettings()
        settings.resolution = try XCTUnwrap(.custom(640, 360))
        let picture = try take.frame(ofFileWith: settings, at: 3.5)
        XCTAssertTrue([(0.01, 0.98), (0.5, 0.98), (0.99, 0.98)].allSatisfy { isWebcam(color(picture, $0.0, $0.1)) }, "corner to corner")
        let title = try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isTitle))
        XCTAssertEqual(title.minX, 192, accuracy: 1.5)
        XCTAssertEqual(title.maxX, 320, accuracy: 1.5)
    }

    func testAroundAFullScreenWebcamTheWindowGoesOn() async throws {
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.look.camera.position = .topLeft
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 2, endTime: 5, layout: .fullScreen, transition: 0.4)]
        }
        let path = try path()
        let before = try await take.picture(at: 1), during = try await take.picture(at: 3.5), after = try await take.picture(at: 5.5)
        XCTAssertEqual(take.place(in: before, 0.5, 0.7).x, path.middle(at: 1).x, accuracy: 4)
        XCTAssertTrue([(0.02, 0.98), (0.5, 0.7), (0.98, 0.98)].allSatisfy { isWebcam(color(during, $0.0, $0.1)) }, "corner to corner")
        XCTAssertEqual(take.place(in: after, 0.5, 0.7).x, path.middle(at: 5.5).x, accuracy: 4)
        // On its way it covers the recording, which stays the size it is.
        let halfway = try await take.picture(at: 2.12)
        let left = take.place(in: halfway, 0.03, 0.97), right = take.place(in: halfway, 0.97, 0.97)
        XCTAssertEqual(right.x - left.x, 0.94 * 202, accuracy: 8)
    }

    func testTheWebcamKeepsItsPlaceWhileTheWindowMoves() async throws {
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.look.camera.shape = .roundedSquare
            $0.look.camera.shadow = false
        }
        var boxes: [CGRect] = []
        for time in [1.0, 3.1, 5.0] {
            let picture = try await take.picture(at: time)
            boxes.append(try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isWebcam)))
        }
        for box in boxes {
            // Up to what the movie's compression does to its edge.
            XCTAssertTrue(boxes[0].insetBy(dx: -1.5, dy: -1.5).contains(box) && box.insetBy(dx: -1.5, dy: -1.5).contains(boxes[0]), "\(boxes)")
        }
        XCTAssertEqual(boxes[0].width, 0.24 * 202, accuracy: 3, "measured by the canvas's short side")
        XCTAssertGreaterThan(boxes[0].midX, 101)
        XCTAssertGreaterThan(boxes[0].midY, 180)
    }

    /// A bubble that was moved during the take is where it was, seen from the edges of
    /// the picture. Glued to the recording, it would leave the picture with it.
    func testTheWebcamGoesWhereItWasDuringTheTake() throws {
        document.edit([.render]) { $0.look.camera.followsRecording = true; $0.look.camera.shape = .circle }
        let layout = try layout()
        func middle(_ x: Double, _ y: Double) -> CGPoint {
            let placement = CameraPlacementTrack(samples: [.init(time: 0, centerX: x, centerY: y, size: 0.2)])
            let rect = VideoSceneRenderer.webcamRect(style: document.project.look.camera, placement: placement, layout: layout, zoom: 1, time: 1)
            XCTAssertEqual(rect.width, 0.2 * 202, accuracy: 0.01)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 202, height: 360).insetBy(dx: -0.01, dy: -0.01).contains(rect), "\(x), \(y)")
            return CGPoint(x: rect.midX, y: 360 - rect.midY)
        }
        XCTAssertEqual(middle(0.5, 0.5).x, 101, accuracy: 0.01)
        XCTAssertEqual(middle(0.3, 0.6).x, 0.3 * 202, accuracy: 0.01)
        XCTAssertEqual(middle(0.3, 0.6).y, 0.6 * 360, accuracy: 0.01)
        for corner in [(0.02, 0.02), (0.98, 0.02), (0.02, 0.98), (0.98, 0.98)] {
            let place = middle(corner.0, corner.1)
            XCTAssertEqual(place.x > 101, corner.0 > 0.5)
            XCTAssertEqual(place.y > 180, corner.1 > 0.5)
        }
    }

    func testADrawingOnTheWebcamIsDrawnWhereItWillBe() async throws {
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.look.camera.mirror = false
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 6, layout: .fullScreen, transition: 0)]
        }
        let layout = try layout(), place = layout.canvasRect(forContent: CGRect(x: 0, y: 0, width: 1, height: 1))
        let paper = RenderedFrame(try await VideoEditorExporter(document: document).webcamPicture(at: 4))
        XCTAssertEqual([paper.width, paper.height], [Int(place.width.rounded()), Int(place.height.rounded())])
        // The canvas is the middle of it, and nothing shows beside it.
        XCTAssertTrue(isWebcam(color(paper, 0.5, 0.8)))
        XCTAssertEqual(color(paper, 0.05, 0.8), [0, 0, 0])
        let square = Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 300, y: 60), endPoint: NSPoint(x: 340, y: 100),
                                color: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), strokeWidth: 2)
        document.edit([.render, .segments]) {
            $0.annotations = [VideoAnnotationSegment(startTime: 1, endTime: 6, canvasSize: FilledTakeFixture.size,
                                                     annotationData: AnnotationSerializer.encode([square]) ?? Data(),
                                                     fadeIn: 0, fadeOut: 0, entrance: .none, exit: .none)]
        }
        // From the bottom left on the paper, from the top left in the picture.
        for time in [2.0, 5.0] {
            let picture = try await take.picture(at: time)
            let box = try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isTitle))
            XCTAssertEqual(box.minX - place.minX, 300, accuracy: 1.5)
            XCTAssertEqual(box.minY - place.minY, 260, accuracy: 1.5)
            XCTAssertEqual(box.width, 40, accuracy: 2)
        }
    }

    /// A cover that starts on the webcam is also on the recording, which comes back
    /// and moves. The stage's handles are where it shows at the playhead.
    func testACoverOnTheWebcamIsWorkedOnWhereItShows() async throws {
        let resting = try XCTUnwrap(document.fillWindow).resting
        // In the window both where it rests and where the pointer is at the end.
        let square = Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 370, y: 160), endPoint: NSPoint(x: 410, y: 200),
                                color: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), strokeWidth: 2)
        let cover = VideoAnnotationSegment(startTime: 1.5, endTime: 6, canvasSize: FilledTakeFixture.size,
                                           annotationData: try XCTUnwrap(AnnotationSerializer.encode([square])))
        document.edit([.render, .segments]) {
            $0.look.camera.show = true
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 1, endTime: 3, layout: .fullScreen, transition: 0.3)]
            $0.annotations = [cover]
        }
        let playback = VideoEditorPlayback(document: document), stage = VideoStageView(document: document, playback: playback)
        defer { stage.tearDown(); playback.tearDown() }
        stage.frame = NSRect(x: 0, y: 0, width: 700, height: 416)
        stage.layoutSubtreeIfNeeded()
        playback.rebuild()
        document.select(.annotation(cover.id))
        let canvas = stage.canvasRectInOverlay, scale = 202 / canvas.width
        var places: [CGFloat] = []
        for time in [2.0, 5] {
            playback.seek(toSource: time)
            stage.updateCameraSuspension()
            let picture = try await take.picture(at: time)
            let shown = try XCTUnwrap(FilledTakeFixture.box(in: picture, of: isTitle))
            let handles = try XCTUnwrap(stage.overlay.selectionRect)
            XCTAssertEqual((handles.midX - canvas.minX) * scale, shown.midX, accuracy: 1.5, "at \(time) s")
            XCTAssertEqual((handles.midY - canvas.minY) * scale, shown.midY, accuracy: 1.5, "at \(time) s")
            places.append(shown.midX)
        }
        XCTAssertEqual(places[0], 390 - resting.minX * 640, accuracy: 1.5, "on the webcam it keeps its place in the picture")
        XCTAssertGreaterThan(abs(places[0] - places[1]), 40, "on the recording it moves with that")
    }

    // MARK: Inserts and holds

    /// One of the canvas's shape fills it like the recording. Another is shown
    /// whole, on the background: cutting its sides off could hide what it is
    /// about, and nothing says where to look.
    func testAnInsertedPictureFillsTheCanvasOnlyWhenItHasItsShape() async throws {
        let tall = try InsertFixture.still(.red, in: document, at: 1, for: 1, size: CGSize(width: 90, height: 160))
        let wide = try InsertFixture.still(.yellow, in: document, at: 4, for: 1)
        document.edit([.segments, .timing, .render]) { project in
            project.look.frame.background.kind = .color
            project.look.frame.background.color = VideoRGBA(0.1, 0.1, 0.6)
            project.inserts = [tall, wide]
        }
        let first = try await take.picture(at: 1.5)
        for (x, y) in [(0.01, 0.99), (0.99, 0.99), (0.5, 0.6)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(InsertFixture.Mark(color(first, x, y)), .red, "\(x), \(y)")
        }
        let second = try await take.picture(at: 5.5)
        XCTAssertEqual(InsertFixture.Mark(color(second, 0.02, 0.52)), .yellow, "edge to edge")
        XCTAssertEqual(InsertFixture.Mark(color(second, 0.98, 0.52)), .yellow)
        for y in [0.1, 0.9] as [CGFloat] {
            let around = color(second, 0.5, y)
            XCTAssertGreaterThan(around[2], 110, "the background: \(around)")
            XCTAssertLessThan(around[0], 60)
        }
        // The recording goes on where it was.
        let before = try await take.picture(at: 29.0 / 30), after = try await take.picture(at: 2)
        XCTAssertEqual(take.place(in: before, 0.5, 0.5).x, take.place(in: after, 0.5, 0.5).x, accuracy: 4)
    }

    func testTheWindowStandsStillWhileTheEditHoldsTheRecording() async throws {
        let path = try path()
        // In the middle of the way to the right.
        let time = try XCTUnwrap(stride(from: 2.5, to: 4, by: 1.0 / 30).first { path.origin(at: $0).x > 130 })
        XCTAssertGreaterThan(path.origin(at: time + 0.1).x - path.origin(at: time).x, 20)
        document.edit([.segments, .timing, .render]) { $0.freezes = [VideoFreezeSegment(atTime: time, holdDuration: 1)] }
        let held = try self.path().origin(at: time).x
        for later in [0.1, 0.5, 0.9] {
            let picture = try await take.picture(at: time + later)
            XCTAssertEqual(take.place(in: picture, 0.5, 0.5).x, held + 101, accuracy: 5, "\(later) s into it")
        }
        let onward = try await take.picture(at: time + 2.5)
        XCTAssertEqual(take.place(in: onward, 0.5, 0.5).x, 0.7 * 640, accuracy: 5)
    }
}
