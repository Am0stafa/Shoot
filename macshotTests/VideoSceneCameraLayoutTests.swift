import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest

/// Camera layouts as rendered frames: a red recording with a blue corner, a
/// camera picture that is green on its left and yellow on its right, and a
/// gray background.
@MainActor
final class VideoSceneCameraLayoutTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var contentSize = CGSize(width: 480, height: 300)
    private let art = CameraLayoutArt()
    private let sceneArt = VideoSceneArtCache()

    private struct Color: Equatable {
        var r, g, b: Int
        static let red = Color(r: 255, g: 0, b: 0), blue = Color(r: 0, g: 0, b: 255), gray = Color(r: 128, g: 128, b: 128)
        static let green = Color(r: 0, g: 255, b: 0), yellow = Color(r: 255, g: 255, b: 0), black = Color(r: 0, g: 0, b: 0)
        func isClose(to other: Color, _ accuracy: Int = 14) -> Bool {
            abs(r - other.r) <= accuracy && abs(g - other.g) <= accuracy && abs(b - other.b) <= accuracy
        }
    }

    private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: rect)
    }

    private var recording: CIImage {
        let red = solid(1, 0, 0, CGRect(origin: .zero, size: contentSize))
        return solid(0, 0, 1, CGRect(x: 0, y: 240, width: 60, height: 60)).composited(over: red)
    }

    private let cameraSize = CGSize(width: 320, height: 180)
    /// Real pixels, like a camera frame: a picture's own edge is what counts.
    private lazy var cameraFrame: CIImage = {
        let picture = solid(0, 1, 0, CGRect(x: 0, y: 0, width: 160, height: 180))
            .composited(over: solid(1, 1, 0, CGRect(origin: .zero, size: cameraSize)))
        return CIImage(cgImage: context.createCGImage(picture, from: picture.extent, format: .RGBA8,
                                                      colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
    }()

    private func project(_ aspect: VideoAspectRatio = .wide16x9, _ layouts: [VideoCameraLayoutSegment],
                         edit: (VideoProject) -> Void = { _ in }) -> VideoProject {
        let project = VideoProject(sourceDuration: 20, look: VideoLook())
        project.look.frame.enabled = true
        project.look.frame.aspect = aspect
        project.look.frame.background.kind = .color
        project.look.frame.background.color = VideoRGBA(0.5, 0.5, 0.5, 1)
        project.look.camera.mirror = false
        project.cameraLayouts = layouts
        edit(project)
        return project
    }

    private func snapshot(_ project: VideoProject, hasCamera: Bool = true, scale: CGFloat = 1,
                          recording: CursorRecording? = nil, overlays: [VideoOverlayLayer] = []) throws -> VideoSceneSnapshot {
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: contentSize, crop: project.crop,
                                                             frame: project.look.frame, scale: scale))
        let webcam = hasCamera ? VideoWebcamLayer(trackID: 2, style: project.look.camera, uprightTransform: .identity,
                                                  uprightSize: cameraSize, placement: nil) : nil
        let layouts = hasCamera ? art.layouts(path: CameraLayoutPath(project: project, camera: 0...20), layout: layout,
                                              look: project.look, directory: nil) : nil
        return VideoSceneBuilder.snapshot(project: project, layout: layout, recording: recording,
                                          track: recording.map { CursorMotion.buildTrack(from: $0, smoothing: 0) },
                                          assets: recording == nil ? VideoSceneBuilder.Assets() : VideoSceneBuilder.makeAssets(recording: recording),
                                          art: sceneArt, directory: nil, drawsCursor: recording != nil,
                                          rendersOverlays: false, suspendCamera: false, webcam: webcam, overlays: overlays, cameraLayouts: layouts)
    }

    private func render(_ scene: VideoSceneSnapshot, at time: Double, hasFrame: Bool = true, censors: [VideoCensorSnapshot] = [],
                        texts: [EffectsCompositionInstruction.TextSnapshot] = []) -> CIImage {
        VideoSceneRenderer.render(content: recording, time: time, scene: scene, censors: censors, texts: texts,
                                  webcamFrame: hasFrame ? cameraFrame : nil)
    }

    /// Every pixel, top row first.
    private struct Bitmap {
        let width: Int, height: Int, bytes: [UInt8]
        subscript(x: Int, y: Int) -> Color {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return Color(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
        }
        subscript(p: CGPoint) -> Color { self[Int(p.x), Int(p.y)] }
        /// Mean and largest difference of a channel.
        func difference(_ other: Bitmap) -> (mean: Double, largest: Int) {
            guard bytes.count == other.bytes.count else { return (255, 255) }
            var sum = 0, largest = 0
            for i in bytes.indices { let d = abs(Int(bytes[i]) - Int(other.bytes[i])); sum += d; largest = max(largest, d) }
            return (Double(sum) / Double(bytes.count), largest)
        }
    }

    private func bitmap(_ image: CIImage) -> Bitmap {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: image.extent, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Bitmap(width: w, height: h, bytes: bytes)
    }

    private func assertColor(_ actual: Color, _ expected: Color, _ note: String = "", line: UInt = #line) {
        XCTAssertTrue(actual.isClose(to: expected), "\(actual) is not \(expected) \(note)", line: line)
    }

    private let aspects: [VideoAspectRatio] = [.auto, .wide16x9, .vertical9x16, .square, .portrait4x5]

    // MARK: Full screen

    func testFullScreenShowsOnlyTheCamera() throws {
        for aspect in aspects {
            let scene = try snapshot(project(aspect, [VideoCameraLayoutSegment(startTime: 2, endTime: 8)]))
            let image = bitmap(render(scene, at: 5))
            XCTAssertEqual(CGSize(width: image.width, height: image.height), scene.layout.canvasSize)
            for y in stride(from: 0, to: image.height, by: 7) {
                for x in stride(from: 0, to: image.width, by: 7) where abs(x - image.width / 2) > 2 {
                    assertColor(image[x, y], x < image.width / 2 ? .green : .yellow, "\(aspect.label) \(x) \(y)")
                }
            }
        }
    }

    /// A name under the speaker: what starts while the camera fills the frame
    /// lies on it, at its place on the canvas until it ends. What was there
    /// before stays on the recording, behind the camera.
    func testWhatStartsOverAFullScreenCameraLiesOnIt() throws {
        let white = Color(r: 255, g: 255, b: 255), stamp = solid(1, 1, 1, CGRect(x: 0, y: 0, width: 40, height: 20))
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .fullScreen)]) {
            let zoom = VideoZoomSegment(startTime: 8, endTime: 15, zoomLevel: 2, center: CGPoint(x: 0.2, y: 0.2))
            zoom.fadeIn = 0
            $0.zooms = [zoom]
        }
        let placed = try snapshot(project).layout
        func place(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 0.7, width: 0.1, height: 0.1) }
        func shown(_ x: CGFloat) -> CGPoint { placed.canvasPoint(forContent: CGPoint(x: x + 0.05, y: 0.75)) }
        for start in [1.0, 2, 5] {
            let text = EffectsCompositionInstruction.TextSnapshot(id: UUID(), startTime: start, endTime: 12, rect: place(0.2),
                                                                  fadeIn: 0, fadeOut: 0, image: stamp)
            let media = VideoOverlayLayer(id: UUID(), trackID: nil, stillImage: stamp, uprightTransform: .identity, rect: place(0.4),
                                          compStart: start, duration: 12 - start, opacity: 1, fadeIn: 0, fadeOut: 0, startTime: start)
            let drawing = EffectsCompositionInstruction.AnnotationLayerSnapshot(segmentID: UUID(), startTime: start, endTime: 12, rect: place(0.6),
                image: stamp, layerIndex: 0, fadeIn: 0, fadeOut: 0, entrance: .fade, exit: .fade, stagger: 0, reveal: nil)
            let scene = try snapshot(project, overlays: [media])
            let isOnCamera = start >= 2
            // Before, inside, on the way back, and with the recording zoomed in.
            for time in [1.5, 5.5, 7.8, 10] where time >= start {
                let image = bitmap(VideoSceneRenderer.render(content: recording, time: time, scene: scene, censors: [], texts: [text],
                                                             compositionTime: time, annotationLayers: [drawing], webcamFrame: cameraFrame))
                let isCovered = !isOnCamera && time == 5.5
                let isMoved = !isOnCamera && time == 10
                for x in [0.2, 0.4, 0.6] as [CGFloat] {
                    let isThere = image[shown(x)].isClose(to: white)
                    if isMoved { XCTAssertFalse(isThere, "\(x) follows the zoom at \(time)") }
                    else if isCovered { XCTAssertFalse(isThere, "\(x) from \(start) is behind the camera") }
                    else if isOnCamera || time < 2 { XCTAssertTrue(isThere, "\(x) from \(start) at \(time): \(image[shown(x)])") }
                }
            }
        }
    }

    /// What a drawing hides can be on the camera or on the recording. A cover that
    /// starts over the camera is on both: on its picture while that comes and goes,
    /// and on the recording to the end, also when a zoom moves it.
    func testWhatHidesSomethingLiesOnTheCameraAndOnTheRecording() throws {
        let white = Color(r: 255, g: 255, b: 255)
        let cover = EffectsCompositionInstruction.AnnotationLayerSnapshot(segmentID: UUID(), startTime: 5, endTime: 12,
            rect: CGRect(x: 0.1, y: 0.35, width: 0.1, height: 0.1), image: solid(1, 1, 1, CGRect(x: 0, y: 0, width: 40, height: 20)),
            layerIndex: 0, fadeIn: 1, fadeOut: 1, entrance: .fade, exit: .fade, stagger: 0, reveal: nil, isCover: true)
        for background in [VideoCameraStyle.Background.original, .remove] {
            let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .fullScreen, transition: 1)]) {
                $0.look.camera.background = background
                $0.look.camera.shape = .roundedRect
                $0.look.camera.size = 0.4
                $0.look.camera.zoom = 1.3
                $0.look.zoom.motionBlur = 0
                let zoom = VideoZoomSegment(startTime: 9, endTime: 15, zoomLevel: 2, center: CGPoint(x: 0.2, y: 0.2))
                zoom.fadeIn = 0.5
                $0.zooms = [zoom]
            }
            let scene = try snapshot(project), style = project.look.camera, canvas = scene.layout.canvasSize
            func image(at time: Double) -> Bitmap {
                bitmap(VideoSceneRenderer.render(content: recording, time: time, scene: scene, censors: [], texts: [],
                                                 annotationLayers: [cover], webcamFrame: cameraFrame))
            }
            let drawn = scene.layout.canvasPoint(forContent: CGPoint(x: 0.15, y: 0.4))
            let whole = VideoSceneRenderer.pictureRect(of: cameraSize, in: CGRect(origin: .zero, size: canvas), style: style, framing: 0)
            for time in [5.5, 7.3, 7.5, 7.7] {
                let pose = try XCTUnwrap(scene.cameraMoment(at: time)).pose
                let picture = VideoSceneRenderer.pictureRect(of: cameraSize, in: pose.camera, style: style, framing: pose.framing)
                let place = CGPoint(x: picture.minX + (drawn.x - whole.minX) / whole.width * picture.width,
                                    y: picture.minY + (drawn.y - whole.minY) / whole.height * picture.height)
                assertColor(image(at: time)[place], white, "on the camera at \(time) s, \(background)")
            }
            for time in [8.5, 9.2, 11] {
                let camera = scene.recordingCamera(at: time, laidOut: false)
                let picture = image(at: time), place = drawn.applying(camera.transform(canvasSize: canvas))
                assertColor(picture[place], white, "on the recording at \(time) s")
                if time == 11 { XCTAssertFalse(picture[drawn].isClose(to: white, 40), "nothing stays behind") }
                let bubble = VideoSceneRenderer.webcamRect(style: style, placement: nil, layout: scene.layout, zoom: camera.zoom, time: time, pictureAspect: 16.0 / 9)
                for y in stride(from: bubble.minY + 4, to: bubble.maxY - 4, by: 3) {
                    for x in stride(from: bubble.minX + 4, to: bubble.maxX - 4, by: 3) {
                        XCTAssertFalse(picture[CGPoint(x: x, y: canvas.height - y)].isClose(to: white, 40), "the speaker has no box on them")
                    }
                }
            }
        }
    }

    func testFullScreenHonorsTheMirror() throws {
        let scene = try snapshot(project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8)]) { $0.look.camera.mirror = true })
        let image = bitmap(render(scene, at: 5))
        assertColor(image[10, 10], .yellow)
        assertColor(image[image.width - 10, 10], .green)
    }

    /// The person in the middle of a wide picture stays in a tall canvas; one
    /// who sits at its edge is kept in view by the framing's focus.
    func testFullScreenKeepsTheFramedPersonInATallCanvas() throws {
        let scene = try snapshot(project(.vertical9x16, [VideoCameraLayoutSegment(startTime: 2, endTime: 8)]) {
            $0.look.camera.zoom = 2
            $0.look.camera.focus = CGPoint(x: 0.1, y: 0.5)
        })
        let image = bitmap(render(scene, at: 5))
        assertColor(image[image.width - 4, image.height / 2], .green)
    }

    // MARK: Side by side

    func testSideBySideShowsBothInEveryCanvas() throws {
        for aspect in aspects {
            for side in VideoCameraLayoutSegment.Side.allCases {
                let project = project(aspect, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, side: side)])
                let scene = try snapshot(project)
                let tiles = CameraStage.tiles(layout: scene.layout, leads: side == .leading, split: 0.36)
                let image = bitmap(render(scene, at: 5))
                let note = "\(aspect.label) \(side)"
                assertColor(image[CGPoint(x: tiles.recording.midX, y: tiles.recording.midY)], .red, note)
                // The recording's own top-left corner is still there.
                let marker = CGPoint(x: tiles.recording.minX + tiles.recording.width * 0.08, y: tiles.recording.minY + tiles.recording.height * 0.1)
                assertColor(image[marker], .blue, note)
                assertColor(image[CGPoint(x: tiles.camera.minX + tiles.camera.width * 0.2, y: tiles.camera.midY)], .green, note)
                assertColor(image[CGPoint(x: tiles.camera.maxX - tiles.camera.width * 0.2, y: tiles.camera.midY)], .yellow, note)
                // The gap shows the background, a little darker by the shadows.
                let gap = CGPoint(x: (min(tiles.recording.maxX, tiles.camera.maxX) + max(tiles.recording.minX, tiles.camera.minX)) / 2,
                                  y: (min(tiles.recording.maxY, tiles.camera.maxY) + max(tiles.recording.minY, tiles.camera.minY)) / 2)
                let between = image[gap]
                XCTAssertTrue(between.r == between.g && between.g == between.b && between.r < 128, "\(note): \(between)")
                assertColor(image[1, 1], .gray, note)
            }
        }
    }

    /// The camera's whole picture stands for a person without a room. The
    /// tile that cuts it off can't be seen, so it goes on beyond it, up to
    /// where the picture ends, and the recording stays in front.
    func testAPersonWithoutARoomIsNotCutOffAtTheTile() throws {
        for aspect in aspects {
            for side in VideoCameraLayoutSegment.Side.allCases {
                let project = project(aspect, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, transition: 0.5, side: side)]) {
                    $0.look.camera.background = .remove
                    $0.look.camera.size = 0.3
                    $0.look.zoom.motionBlur = 0
                }
                let scene = try snapshot(project), canvas = scene.layout.canvasSize
                func isPerson(_ color: Color) -> Bool { color.g > 200 && color.b < 60 }
                for time in [2.2, 2.35, 5, 7.7] {
                    let note = "\(aspect.label) \(side) at \(time)"
                    let image = bitmap(render(scene, at: time)), pose = try XCTUnwrap(scene.cameraMoment(at: time)).pose
                    let picture = VideoSceneRenderer.pictureRect(of: cameraSize, in: pose.camera, style: project.look.camera)
                    var beyond = 0, wrong = 0
                    for y in stride(from: 2, to: Int(canvas.height) - 2, by: 5) {
                        for x in stride(from: 2, to: Int(canvas.width) - 2, by: 5) {
                            let p = CGPoint(x: x, y: y)
                            // Not at an edge, where two colors mix.
                            func isIn(_ rect: CGRect) -> Bool? {
                                rect.insetBy(dx: 3, dy: 3).contains(p) ? true : rect.insetBy(dx: -3, dy: -3).contains(p) ? nil : false
                            }
                            guard let inTile = isIn(pose.camera), let inWindow = isIn(pose.window),
                                  let inReach = isIn(pose.reach.intersection(picture)) else { continue }
                            // Rounded corners show what is behind them.
                            let corner = pose.window.insetBy(dx: pose.windowRadius, dy: pose.windowRadius)
                            if inWindow, p.x < corner.minX || p.x > corner.maxX, p.y < corner.minY || p.y > corner.maxY { continue }
                            let expected = inTile || inReach && !inWindow
                            if expected, !inTile { beyond += 1 }
                            if isPerson(image[x, y]) != expected { wrong += 1 }
                        }
                    }
                    XCTAssertEqual(wrong, 0, note)
                    if time == 5, picture.width > pose.camera.width * 1.1 { XCTAssertGreaterThan(beyond, 20, note) }
                }
            }
        }
    }

    /// Without padding the recording reaches the edge of the picture, in its
    /// frame and in a layout: no line of background or black along it. Odd
    /// sizes are stretched by a pixel to an even canvas.
    func testARecordingWithoutPaddingReachesTheEdge() throws {
        for size in [CGSize(width: 480, height: 300), CGSize(width: 645, height: 401), CGSize(width: 401, height: 603)] {
            contentSize = size
            let area = CGRect(origin: .zero, size: size)
            let pixels = CIImage(cgImage: try XCTUnwrap(context.createCGImage(solid(1, 0, 0, area), from: area, format: .RGBA8,
                                                                              colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)))
            for aspect in [VideoAspectRatio.auto, .wide16x9, .vertical9x16] {
                for side in VideoCameraLayoutSegment.Side.allCases {
                    let layout = VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, side: side)
                    let project = project(aspect, [layout]) {
                        $0.look.frame.paddingSides = VideoFramePadding(top: 0, left: 0, bottom: 0, right: 0)
                    }
                    for scale in [1, 0.43, 1.7] as [CGFloat] {
                        let scene = try snapshot(project, scale: scale)
                        // Settled, and as the move begins.
                        for (time, rect) in [(5, CameraStage.tiles(layout: scene.layout, leads: side == .leading, split: 0.36).recording),
                                             (2.0001, scene.layout.videoRect)] {
                            let image = bitmap(VideoSceneRenderer.render(content: pixels, time: time, scene: scene, censors: [], texts: [],
                                                                         webcamFrame: cameraFrame))
                            let edges = [(rect.minX <= 0, CGPoint(x: 0, y: rect.midY)), (rect.minY <= 0, CGPoint(x: rect.midX, y: 0)),
                                         (Int(rect.maxX) >= image.width, CGPoint(x: CGFloat(image.width - 1), y: rect.midY)),
                                         (Int(rect.maxY) >= image.height, CGPoint(x: rect.midX, y: CGFloat(image.height - 1)))]
                                .filter(\.0).map(\.1)
                            XCTAssertFalse(edges.isEmpty)
                            for p in edges {
                                XCTAssertTrue(image[p].isClose(to: .red, 3), "\(image[p]) at \(p) of \(size), \(aspect.label) \(side) \(scale) \(time)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testSideBySideHonorsCropAndMissingFrame() throws {
        // Cropped to the part without the blue corner, and no frame at all.
        let project = project(.auto, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide)]) {
            $0.look.frame.enabled = false
            $0.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        }
        let scene = try snapshot(project)
        let tiles = CameraStage.tiles(layout: scene.layout, leads: false, split: 0.36)
        let image = bitmap(render(scene, at: 5))
        for p in [CGPoint(x: tiles.recording.minX + 2, y: tiles.recording.minY + 2), CGPoint(x: tiles.recording.maxX - 3, y: tiles.recording.maxY - 3)] {
            assertColor(image[p], .red, "\(tiles)")
        }
        assertColor(image[CGPoint(x: tiles.camera.minX + 4, y: tiles.camera.midY)], .green)
        if tiles.recording.minX > 4, tiles.recording.minY > 4 { assertColor(image[1, 1], .black) }
    }

    func testAZoomKeepsWorkingInsideTheTile() throws {
        let zoom = VideoZoomSegment(startTime: 1, endTime: 15, zoomLevel: 3, center: CGPoint(x: 0.02, y: 0.02))
        zoom.followsCursor = false
        zoom.fadeIn = 0
        zoom.fadeOut = 0
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide)]) { $0.zooms = [zoom] }
        let scene = try snapshot(project)
        let tiles = CameraStage.tiles(layout: scene.layout, leads: false, split: 0.36)
        let image = bitmap(render(scene, at: 5))
        // Three times closer, the blue corner covers a good part of the tile
        // and the tile still ends where it did.
        assertColor(image[CGPoint(x: tiles.recording.minX + tiles.recording.width * 0.33, y: tiles.recording.minY + tiles.recording.height * 0.5)], .blue)
        assertColor(image[CGPoint(x: tiles.recording.maxX - 6, y: tiles.recording.maxY - 12)], .red)
        assertColor(image[1, 1], .gray)
    }

    // MARK: Glued to the recording

    func testCensorsTextsAndClicksMoveWithTheRecording() throws {
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, transition: 0.5)])
        let scene = try snapshot(project)
        let censor = VideoCensorSnapshot(VideoCensorSegment(startTime: 0, endTime: 20, rect: CGRect(x: 0.6, y: 0.6, width: 0.2, height: 0.2),
                                                            style: .solid))
        let white = solid(1, 1, 1, CGRect(x: 0, y: 0, width: 40, height: 20))
        let text = EffectsCompositionInstruction.TextSnapshot(id: UUID(), startTime: 0, endTime: 20,
            rect: CGRect(x: 0.3, y: 0.3, width: 0.1, height: 0.1), fadeIn: 0, fadeOut: 0, image: white)
        for time in [2.0, 2.1, 2.25, 2.4, 5, 7.7] {
            let image = bitmap(render(scene, at: time, censors: [censor], texts: [text]))
            let camera = scene.recordingCamera(at: time, laidOut: true)
            let place = camera.transform(canvasSize: scene.layout.canvasSize)
            let hidden = scene.layout.canvasPoint(forContent: CGPoint(x: 0.7, y: 0.7)).applying(place)
            assertColor(image[hidden], .black, "censor at \(time)")
            let label = scene.layout.canvasPoint(forContent: CGPoint(x: 0.35, y: 0.35)).applying(place)
            assertColor(image[label], Color(r: 255, g: 255, b: 255), "text at \(time)")
        }
    }

    /// "Keep size when zooming" leaves out what the zoom adds, not what the
    /// layout takes away: the pointer still belongs to the smaller recording.
    func testAPointerThatKeepsItsSizeGetsSmallerWithTheRecording() throws {
        let header = CursorTelemetry.Header(sourcePointSize: contentSize, pixelSize: contentSize, frameRate: 30,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        let take = CursorRecording(header: header, events: [.start(time: 0), .move(time: 0, x: 0.5, y: 0.5), .move(time: 19, x: 0.5, y: 0.5)])
        /// The dark dot with its white ring, on the red recording.
        func pointer(zoom: Double?, keepsSize: Bool = true) throws -> (width: Int, scale: CGFloat) {
            let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide)]) {
                $0.look.cursor.appearance = .dot
                $0.look.cursor.size = 3
                $0.look.cursor.motionBlur = 0
                $0.look.cursor.keepsSizeWhenZooming = keepsSize
                if let zoom {
                    let segment = VideoZoomSegment(startTime: 1, endTime: 15, zoomLevel: zoom, center: CGPoint(x: 0.5, y: 0.5))
                    segment.fadeIn = 0
                    segment.fadeOut = 0
                    $0.zooms = [segment]
                }
            }
            let scene = try snapshot(project, scale: 2, recording: take)
            let shown = scene.layout.canvasPoint(forContent: CGPoint(x: 0.5, y: 0.5))
                .applying(scene.recordingCamera(at: 5, laidOut: true).transform(canvasSize: scene.layout.canvasSize))
            let image = bitmap(render(scene, at: 5)), row = Int(shown.y)
            let width = (0..<image.width).filter { abs(CGFloat($0) - shown.x) < 120 && !image[$0, row].isClose(to: .red, 60) }.count
            return (width, try XCTUnwrap(scene.cameraMoment(at: 5, zoomed: false)).camera.zoom)
        }
        let plain = try pointer(zoom: nil)
        XCTAssertGreaterThan(plain.width, 12)
        XCTAssertLessThan(plain.scale, 0.8)
        XCTAssertEqual(try pointer(zoom: nil, keepsSize: false).width, plain.width)
        XCTAssertEqual(Double(try pointer(zoom: 2).width), Double(plain.width), accuracy: 1)
        XCTAssertEqual(Double(try pointer(zoom: 2, keepsSize: false).width), Double(plain.width) * 2, accuracy: 3)
    }

    /// What hangs over the recording's edge is cut off there: it belongs to
    /// the recording, not to the camera next to it.
    func testNothingGluedToTheRecordingReachesTheCamera() throws {
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide)])
        let scene = try snapshot(project)
        let wide = EffectsCompositionInstruction.TextSnapshot(id: UUID(), startTime: 0, endTime: 20,
            rect: CGRect(x: 0.5, y: 0.4, width: 1.5, height: 0.2), fadeIn: 0, fadeOut: 0,
            image: solid(1, 1, 1, CGRect(x: 0, y: 0, width: 40, height: 20)))
        let tiles = CameraStage.tiles(layout: scene.layout, leads: false, split: 0.36)
        let image = bitmap(render(scene, at: 5, texts: [wide]))
        assertColor(image[CGPoint(x: tiles.recording.maxX - 6, y: tiles.recording.midY)], Color(r: 255, g: 255, b: 255))
        assertColor(image[CGPoint(x: tiles.camera.minX + 8, y: tiles.camera.midY)], .green)
        let gap = image[CGPoint(x: (tiles.recording.maxX + tiles.camera.minX) / 2, y: tiles.camera.midY)]
        XCTAssertLessThan(gap.r, 128)
    }

    // MARK: Hidden, missing and unused

    func testAHiddenCameraLeavesThePlainRecording() throws {
        let layouts = [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .hidden)]
        let zoom = VideoZoomSegment(startTime: 1, endTime: 15, zoomLevel: 1.7, center: CGPoint(x: 0.3, y: 0.4))
        let plain = try snapshot(project(.wide16x9, []) { $0.zooms = [zoom] }, hasCamera: false)
        let scene = try snapshot(project(.wide16x9, layouts) { $0.zooms = [zoom] })
        XCTAssertEqual(bitmap(render(scene, at: 5)).bytes, bitmap(render(plain, at: 5, hasFrame: false)).bytes)
    }

    func testAMissingCameraFrameFallsBackToThePlainRecording() throws {
        let zoom = VideoZoomSegment(startTime: 1, endTime: 15, zoomLevel: 1.7, center: CGPoint(x: 0.3, y: 0.4))
        let plain = try snapshot(project(.wide16x9, []) { $0.zooms = [zoom] }, hasCamera: false)
        for layout in VideoCameraLayoutSegment.Layout.allCases {
            let scene = try snapshot(project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: layout)]) { $0.zooms = [zoom] })
            for time in [2.2, 5] {
                XCTAssertEqual(bitmap(render(scene, at: time, hasFrame: false)).bytes,
                               bitmap(render(plain, at: time, hasFrame: false)).bytes, "\(layout) at \(time)")
            }
        }
    }

    func testOutsideItsLayoutsAProjectRendersAsWithoutThem() throws {
        let without = try snapshot(project(.wide16x9, []))
        let with = try snapshot(project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide)]))
        XCTAssertNil(without.cameraLayouts)
        for time in [0, 2, 8, 12] {
            XCTAssertEqual(bitmap(render(with, at: Double(time))).bytes, bitmap(render(without, at: Double(time))).bytes, "at \(time)")
        }
    }

    func testAnOffCameraStillFillsItsLayouts() throws {
        let scene = try snapshot(project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8)]) { $0.look.camera.show = false })
        assertColor(bitmap(render(scene, at: 5))[4, 4], .green)
        let plain = try snapshot(project(.wide16x9, []), hasCamera: false)
        XCTAssertEqual(bitmap(render(scene, at: 1)).bytes, bitmap(render(plain, at: 1, hasFrame: false)).bytes)
    }

    // MARK: No pop

    /// The first frame of a move into a layout, and the last one out of it,
    /// look like the frame before and after: the moved recording is drawn
    /// with the same background, shadow, border and corners.
    func testAMoveBeginsWithTheFrameItLeaves() throws {
        for aspect in aspects {
            for layout in VideoCameraLayoutSegment.Layout.allCases {
                for zoomed in [false, true] {
                    let project = project(aspect, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: layout, transition: 0.5)]) {
                        $0.look.frame.border = true
                        $0.look.frame.shadow = 1
                        $0.look.frame.cornerRadius = 40
                        if zoomed {
                            let zoom = VideoZoomSegment(startTime: 0, endTime: 15, zoomLevel: 1.2, center: CGPoint(x: 0.4, y: 0.4))
                            $0.zooms = [zoom]
                        }
                    }
                    let scene = try snapshot(project)
                    for (still, moving) in [(2.0, 2.012), (8.0, 7.988)] {
                        XCTAssertNil(scene.cameraMoment(at: still))
                        XCTAssertNotNil(scene.cameraMoment(at: moving))
                        let difference = bitmap(render(scene, at: moving)).difference(bitmap(render(scene, at: still)))
                        XCTAssertLessThan(difference.mean, 0.35, "\(aspect.label) \(layout) zoom \(zoomed) at \(moving)")
                    }
                }
            }
        }
    }

    /// Two layouts that touch: the move between them starts from the first.
    func testTouchingLayoutsBlendWithoutAStep() throws {
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 5, layout: .fullScreen, transition: 0.5),
                                          VideoCameraLayoutSegment(startTime: 5, endTime: 8, layout: .sideBySide, transition: 0.5)])
        let scene = try snapshot(project)
        let before = bitmap(render(scene, at: 4.99)), after = bitmap(render(scene, at: 5.012))
        XCTAssertLessThan(before.difference(after).mean, 0.35)
        let settling = bitmap(render(scene, at: 5.489)), settled = bitmap(render(scene, at: 5.51))
        XCTAssertLessThan(settling.difference(settled).mean, 0.35)
    }

    /// Mid-move, motion blur darkens nothing: a red recording and a gray
    /// background stay within their colors.
    func testMotionBlurKeepsBrightnessWhileMoving() throws {
        let project = project(.wide16x9, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, transition: 0.4)]) {
            $0.look.zoom.motionBlur = 1
            $0.look.frame.shadow = 0
        }
        let scene = try snapshot(project)
        let image = bitmap(render(scene, at: 2.2))
        let pose = try XCTUnwrap(scene.cameraMoment(at: 2.2)).pose
        assertColor(image[CGPoint(x: pose.window.midX, y: pose.window.midY)], .red)
        assertColor(image[1, 1], .gray)
    }

    /// On its way into a tile the round camera is rounder than the tile's
    /// shadow, and a blurred recording trails behind its own. Only something
    /// soft may show beside them, never the shape that casts the shadow.
    func testNothingHardShowsBesideThePicturesOnTheirWay() throws {
        /// Pixels in the rounded rect or within three pixels of it.
        func cover(_ rect: CGRect, radius: CGFloat, in covered: inout [Bool], width: Int, height: Int) {
            let r = min(radius, min(rect.width, rect.height) / 2), inner = rect.insetBy(dx: r, dy: r), reach = (r + 3) * (r + 3)
            for y in max(0, Int(rect.minY) - 4)..<min(height, Int(rect.maxY) + 4) {
                let py = CGFloat(y) + 0.5, dy = max(inner.minY - py, py - inner.maxY, 0)
                for x in max(0, Int(rect.minX) - 4)..<min(width, Int(rect.maxX) + 4) where !covered[y * width + x] {
                    let px = CGFloat(x) + 0.5, dx = max(inner.minX - px, px - inner.maxX, 0)
                    covered[y * width + x] = dx * dx + dy * dy < reach
                }
            }
        }
        for (aspect, blur) in [(VideoAspectRatio.wide16x9, 1.0), (.vertical9x16, 0)] {
            let project = project(aspect, [VideoCameraLayoutSegment(startTime: 2, endTime: 8, layout: .sideBySide, transition: 0.5)]) {
                $0.look.zoom.motionBlur = blur
                $0.look.frame.shadow = 1
                $0.look.camera.shape = .roundedRect
                $0.look.camera.size = 0.4
            }
            let scene = try snapshot(project)
            for time in [2.2, 2.3, 7.75] {
                let image = bitmap(render(scene, at: time)), width = image.width, height = image.height
                let camera = try XCTUnwrap(scene.cameraMoment(at: time)).pose.camera
                let radius = try XCTUnwrap(scene.cameraMoment(at: time)).pose.cameraRadius * min(camera.width, camera.height)
                var covered = [Bool](repeating: false, count: width * height)
                cover(camera, radius: radius, in: &covered, width: width, height: height)
                for back in stride(from: 0, through: VideoSceneRenderer.maxShutter * blur, by: 0.005) {
                    guard let pose = scene.cameraMoment(at: time - back)?.pose else { continue }
                    cover(pose.window, radius: pose.windowRadius, in: &covered, width: width, height: height)
                }
                var hardest = (step: 0, x: 0, y: 0)
                for y in 1..<height {
                    for x in 1..<width where !covered[y * width + x] {
                        let i = y * width + x, here = Int(image.bytes[i * 4 + 1])
                        let steps = [covered[i - 1] ? 0 : abs(here - Int(image.bytes[(i - 1) * 4 + 1])),
                                     covered[i - width] ? 0 : abs(here - Int(image.bytes[(i - width) * 4 + 1]))]
                        if steps[0] > hardest.step || steps[1] > hardest.step { hardest = (max(steps[0], steps[1]), x, y) }
                    }
                }
                XCTAssertLessThan(hardest.step, 14, "\(aspect.label) blur \(blur) at \(time): \(hardest)")
            }
        }
    }

    // MARK: Old projects

    /// The bubble as it was drawn before layouts, framing, borders and
    /// background effects existed, kept word for word.
    private func oldWebcam(_ frame: CIImage, on image: CIImage, style: VideoCameraStyle, rect: CGRect, short: CGFloat) -> CIImage {
        var cam = frame
        let fe = cam.extent
        if style.mirror {
            cam = cam.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: fe.maxX + fe.minX, ty: 0))
        }
        let fill = max(rect.width / fe.width, rect.height / fe.height)
        let tw = fe.width * fill, th = fe.height * fill
        cam = cam.transformed(by: CGAffineTransform(translationX: -fe.minX, y: -fe.minY)
            .concatenating(CGAffineTransform(scaleX: fill, y: fill))
            .concatenating(CGAffineTransform(translationX: rect.midX - tw / 2, y: rect.midY - th / 2)))
            .cropped(to: rect)
        let radius: CGFloat = style.shape == .circle ? min(rect.width, rect.height) / 2 : min(rect.width, rect.height) * 0.16
        let mask = CIFilter.roundedRectangleGenerator()
        mask.extent = rect
        mask.radius = Float(radius)
        mask.color = CIColor.white
        let maskImage = mask.outputImage!
        let blend = CIFilter.blendWithAlphaMask()
        blend.inputImage = cam
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = maskImage
        var bubble = blend.outputImage!
        var output = image
        if style.shadow {
            let shadow = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45)).cropped(to: rect)
            let shadowMask = CIFilter.blendWithAlphaMask()
            shadowMask.inputImage = shadow
            shadowMask.backgroundImage = CIImage.empty()
            shadowMask.maskImage = maskImage
            let blurred = shadowMask.outputImage!.transformed(by: CGAffineTransform(translationX: 0, y: -short * 0.006))
                .applyingGaussianBlur(sigma: Double(short) * 0.012)
            output = blurred.composited(over: output)
        }
        let rim = CIFilter.roundedRectangleGenerator()
        rim.extent = rect.insetBy(dx: -max(1, short * 0.002), dy: -max(1, short * 0.002))
        rim.radius = Float(radius + max(1, short * 0.002))
        rim.color = CIColor(red: 1, green: 1, blue: 1, alpha: 0.35)
        output = rim.outputImage!.composited(over: output)
        bubble = bubble.composited(over: output)
        return bubble
    }

    private func oldRect(style: VideoCameraStyle, layout: VideoSceneLayout, zoom: CGFloat) -> CGRect {
        let W = layout.canvasSize.width, H = layout.canvasSize.height
        let short = min(W, H)
        let aspect: CGFloat
        switch style.shape {
        case .circle, .roundedSquare: aspect = 1
        case .roundedRect: aspect = 16.0 / 9.0
        case .vertical: aspect = 3.0 / 4.0
        }
        let shrink: CGFloat = style.shrinkOnZoom && zoom > 1.001 ? 1 - 0.35 * min(1, (zoom - 1) / 0.8) : 1
        let size = CGFloat(style.size) * short * shrink
        let bw = size * aspect, bh = size
        let margin = short * 0.035
        let anchor = style.position.anchor
        let x = margin + (W - bw - 2 * margin) * anchor.x
        let yTop = margin + (H - bh - 2 * margin) * anchor.y
        return CGRect(x: x, y: H - yTop - bh, width: bw, height: bh)
    }

    func testOldProjectsRenderPixelForPixelAsBefore() throws {
        for aspect in [VideoAspectRatio.wide16x9, .vertical9x16] {
            for shape in VideoCameraStyle.Shape.allCases {
                for (mirror, shadow, position, size) in [(true, true, VideoOverlayPosition.bottomRight, 0.22), (false, false, .topLeft, 0.41)] {
                    let zoom = VideoZoomSegment(startTime: 3, endTime: 15, zoomLevel: 1.6, center: CGPoint(x: 0.3, y: 0.4))
                    let project = project(aspect, []) {
                        $0.look.camera.shape = shape
                        $0.look.camera.mirror = mirror
                        $0.look.camera.shadow = shadow
                        $0.look.camera.position = position
                        $0.look.camera.size = size
                        $0.zooms = [zoom]
                    }
                    let scene = try snapshot(project), plain = try snapshot(project, hasCamera: false)
                    let H = scene.layout.canvasSize.height, short = min(scene.layout.canvasSize.width, H)
                    for time in [1.0, 3.1, 9] {
                        let expected = oldWebcam(cameraFrame, on: render(plain, at: time, hasFrame: false), style: project.look.camera,
                                                 rect: oldRect(style: project.look.camera, layout: scene.layout, zoom: scene.camera.state(at: time).zoom),
                                                 short: short).cropped(to: CGRect(origin: .zero, size: scene.layout.canvasSize))
                        XCTAssertEqual(bitmap(render(scene, at: time)).bytes, bitmap(expected).bytes, "\(aspect.label) \(shape) at \(time)")
                    }
                }
            }
        }
    }
}
