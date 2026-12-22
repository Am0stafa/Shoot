import CoreGraphics
import XCTest

final class CameraStageTests: XCTestCase {
    private struct Case {
        var name: String
        var layout: VideoSceneLayout
    }

    /// A 16:10 and a square take in every aspect ratio the brief names, with
    /// and without a frame, with tight and wide padding, whole and cropped.
    private func cases() throws -> [Case] {
        var result: [Case] = []
        for content in [CGSize(width: 1920, height: 1200), CGSize(width: 1000, height: 1000)] {
            for aspect in [VideoAspectRatio.auto, .wide16x9, .vertical9x16, .square, .portrait4x5] {
                for enabled in [false, true] {
                    for padding in enabled ? [0, 0.08, 0.35] : [0.08] {
                        for crop in [CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 0.3, y: 0.1, width: 0.35, height: 0.8)] {
                            var frame = VideoFrameStyle()
                            frame.enabled = enabled
                            frame.aspect = aspect
                            frame.padding = padding
                            let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: content, crop: crop, frame: frame))
                            result.append(Case(name: "\(content) \(aspect.label) frame \(enabled) padding \(padding) crop \(crop)",
                                               layout: layout))
                        }
                    }
                }
            }
        }
        return result
    }

    private let sides: [(leads: Bool, split: CGFloat)] = [(false, 0.36), (true, 0.36), (false, 0.2), (true, 0.6), (false, 0.6)]

    // MARK: Side by side

    func testSideBySideNeverOverlapsAndStaysInsideTheFrame() throws {
        for item in try cases() {
            let layout = item.layout
            let W = layout.canvasSize.width, H = layout.canvasSize.height
            let stacked = H >= W
            let margin = max(0, min((W - layout.videoRect.width) / 2, (H - layout.videoRect.height) / 2))
            for side in sides {
                let tiles = CameraStage.tiles(layout: layout, leads: side.leads, split: side.split)
                let note = "\(item.name), leads \(side.leads), split \(side.split): \(tiles)"
                let first = side.leads ? tiles.camera : tiles.recording, second = side.leads ? tiles.recording : tiles.camera
                let gap = stacked ? second.minY - first.maxY : second.minX - first.maxX
                XCTAssertGreaterThanOrEqual(gap, min(margin, min(W, H) * CameraStage.gapShare) - 1, note)
                XCTAssertTrue(tiles.recording.intersection(tiles.camera).isEmpty, note)
                for tile in [tiles.recording, tiles.camera] {
                    XCTAssertGreaterThanOrEqual(tile.minX, margin - 1, note)
                    XCTAssertGreaterThanOrEqual(tile.minY, margin - 1, note)
                    XCTAssertLessThanOrEqual(tile.maxX, W - margin + 1, note)
                    XCTAssertLessThanOrEqual(tile.maxY, H - margin + 1, note)
                    XCTAssertGreaterThan(min(tile.width, tile.height), min(W, H) * 0.05, note)
                    XCTAssertGreaterThanOrEqual(min(tile.width, tile.height) / 2, tiles.radius, note)
                }
                // Centered as a group.
                XCTAssertEqual(first.minX + second.maxX, stacked ? first.minX + second.maxX : W, accuracy: 2, note)
                XCTAssertEqual(first.minY + second.maxY, stacked ? H : first.minY + second.maxY, accuracy: 2, note)
                // Each centered across the canvas.
                for tile in [tiles.recording, tiles.camera] {
                    XCTAssertEqual(stacked ? tile.midX : tile.midY, stacked ? W / 2 : H / 2, accuracy: 1, note)
                }
            }
        }
    }

    /// Space set side by side is kept free by both pictures. A side the
    /// recording runs off has none, and doesn't push them together.
    func testSideBySideKeepsThePaddingOfEachSide() throws {
        for aspect in [VideoAspectRatio.auto, .wide16x9, .vertical9x16] {
            var frame = VideoFrameStyle()
            frame.enabled = true
            frame.aspect = aspect
            frame.paddingSides = VideoFramePadding(top: 0.1, left: 0.3, bottom: -0.2, right: 0.05)
            let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1200),
                                                                 crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame))
            let canvas = layout.canvasSize
            let short = min(layout.videoRect.width, layout.videoRect.height)
            let area = CGRect(x: short * 0.3, y: short * 0.1, width: canvas.width - short * 0.35, height: canvas.height - short * 0.1)
            for side in sides {
                let tiles = CameraStage.tiles(layout: layout, leads: side.leads, split: side.split)
                let note = "\(aspect.label), leads \(side.leads), split \(side.split): \(tiles) in \(area)"
                let both = tiles.recording.union(tiles.camera)
                XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(both), note)
                XCTAssertEqual(canvas.height >= canvas.width ? both.midY : both.midX, canvas.height >= canvas.width ? area.midY : area.midX,
                               accuracy: 1, note)
                let gap = canvas.height >= canvas.width
                    ? max(tiles.recording.minY, tiles.camera.minY) - min(tiles.recording.maxY, tiles.camera.maxY)
                    : max(tiles.recording.minX, tiles.camera.minX) - min(tiles.recording.maxX, tiles.camera.maxX)
                XCTAssertEqual(gap, min(canvas.width, canvas.height) * CameraStage.gapShare, accuracy: 1, note)
            }
            let half = layout.scaled(by: 0.5)
            XCTAssertEqual(CameraStage.tiles(layout: half, leads: false, split: 0.36).camera.width,
                           CameraStage.tiles(layout: layout, leads: false, split: 0.36).camera.width / 2, accuracy: 1, "the preview shows the same")
        }
    }

    func testSideBySideKeepsTheRecordingsProportions() throws {
        for item in try cases() {
            for side in sides {
                let tile = CameraStage.tiles(layout: item.layout, leads: side.leads, split: side.split).recording
                let video = item.layout.videoRect
                // Whole pixels move an edge by at most half a pixel.
                XCTAssertEqual(tile.width, tile.height * video.width / video.height, accuracy: 1 + video.width / video.height,
                               "\(item.name)")
                XCTAssertLessThanOrEqual(tile.width, video.width + 1, item.name)
            }
        }
    }

    func testTheCameraTileIsNeverATinyStrip() throws {
        for item in try cases() {
            for side in sides {
                let camera = CameraStage.tiles(layout: item.layout, leads: side.leads, split: side.split).camera
                let ratio = max(camera.width / camera.height, camera.height / camera.width)
                XCTAssertLessThan(ratio, CameraStage.widestTile + 0.05, "\(item.name): \(camera)")
            }
        }
    }

    func testTheCameraIsAsTallAsTheRecordingWhenThereIsRoom() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.aspect = .wide16x9
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1200),
                                                             crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame))
        let tiles = CameraStage.tiles(layout: layout, leads: false, split: 0.36)
        XCTAssertEqual(tiles.camera.height, tiles.recording.height, accuracy: 1)
        XCTAssertEqual(tiles.camera.minY, tiles.recording.minY, accuracy: 1)
        XCTAssertGreaterThan(tiles.recording.width, tiles.camera.width)
        XCTAssertEqual(tiles.radius, layout.cornerRadius, "both have the frame's corners")
    }

    func testATallFrameStacksTheTwo() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.aspect = .vertical9x16
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1200),
                                                             crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame))
        let below = CameraStage.tiles(layout: layout, leads: false, split: 0.36)
        XCTAssertGreaterThan(below.camera.minY, below.recording.maxY)
        XCTAssertEqual(below.camera.width, below.recording.width, accuracy: 1)
        let above = CameraStage.tiles(layout: layout, leads: true, split: 0.36)
        XCTAssertLessThan(above.camera.maxY, above.recording.minY)
    }

    // MARK: Poses

    private let zoomed = CameraState(zoom: 2.2, focus: CGPoint(x: 0.8, y: 0.3))

    private func context(_ layout: VideoSceneLayout, zoom: CameraState = .identity, cutOut: Bool = false) -> CameraStage.Context {
        let short = min(layout.canvasSize.width, layout.canvasSize.height)
        let bubble = CGRect(x: layout.canvasSize.width - short * 0.3, y: layout.canvasSize.height - short * 0.3,
                            width: short * 0.25, height: short * 0.25)
        return .init(layout: layout, zoom: zoom, bubble: bubble, bubbleRadius: cutOut ? 0 : 0.5, isCutOut: cutOut)
    }

    private var looks: [CameraLook] {
        [.bubble, .hidden, .fullScreen, .sideBySide(leads: false, split: 0.36), .sideBySide(leads: true, split: 0.5)]
    }

    private func assertClose(_ a: CGRect, _ b: CGRect, _ accuracy: CGFloat, _ note: String, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: accuracy, note, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: accuracy, note, line: line)
        XCTAssertEqual(a.maxX, b.maxX, accuracy: accuracy, note, line: line)
        XCTAssertEqual(a.maxY, b.maxY, accuracy: accuracy, note, line: line)
    }

    private func assertSame(_ a: CameraPose, _ b: CameraPose, line: UInt = #line) {
        for (p, q) in [(a.window, b.window), (a.area, b.area), (a.camera, b.camera)] { assertClose(p, q, 1e-6, "", line: line) }
        for (p, q) in [(a.recording, b.recording), (a.backdrop, b.backdrop)] {
            XCTAssertEqual(p.scale, q.scale, accuracy: 1e-9, line: line)
            XCTAssertEqual(p.x, q.x, accuracy: 1e-6, line: line)
            XCTAssertEqual(p.y, q.y, accuracy: 1e-6, line: line)
        }
        for (p, q) in [(a.windowRadius, b.windowRadius), (a.areaRadius, b.areaRadius), (a.areaScale, b.areaScale),
                       (a.cameraRadius, b.cameraRadius), (a.cameraOpacity, b.cameraOpacity), (a.framing, b.framing),
                       (a.rim, b.rim), (a.fullness, b.fullness)] {
            XCTAssertEqual(p, q, accuracy: 1e-6, line: line)
        }
    }

    func testTheBubblePoseIsTodaysScene() throws {
        for item in try cases() {
            for zoom in [CameraState.identity, zoomed] {
                let pose = CameraStage.pose(for: .settled(.bubble), in: context(item.layout, zoom: zoom))
                let transform = zoom.transform(canvasSize: item.layout.canvasSize)
                assertClose(pose.window, item.layout.videoRect.applying(transform), 0.01, item.name)
                XCTAssertEqual(pose.recording.transform.a, transform.a, accuracy: 0.0001)
                XCTAssertEqual(pose.fullness, 0)
                XCTAssertEqual(pose.cameraOpacity, 1)
                XCTAssertEqual(pose.area, CGRect(origin: .zero, size: item.layout.canvasSize))
            }
        }
    }

    func testFullScreenCoversTheCanvasAndPausesTheZoom() throws {
        for item in try cases() {
            let pose = CameraStage.pose(for: .settled(.fullScreen), in: context(item.layout, zoom: zoomed))
            XCTAssertEqual(pose.camera, CGRect(origin: .zero, size: item.layout.canvasSize))
            XCTAssertEqual(pose.cameraRadius, 0)
            XCTAssertEqual(pose.fullness, 1)
            XCTAssertEqual(pose.recording, .identity)
        }
    }

    func testSideBySideFillsTheTileWithWhatTheZoomShows() throws {
        for item in try cases() {
            let layout = item.layout
            for side in sides {
                for zoom in [CameraState.identity, zoomed] {
                    let pose = CameraStage.pose(for: .settled(.sideBySide(leads: side.leads, split: side.split)),
                                                in: context(layout, zoom: zoom))
                    let shown = pose.recording.applied(to: layout.videoRect)
                    XCTAssertLessThanOrEqual(shown.minX, pose.window.minX + 0.01, item.name)
                    XCTAssertLessThanOrEqual(shown.minY, pose.window.minY + 0.01, item.name)
                    XCTAssertGreaterThanOrEqual(shown.maxX, pose.window.maxX - 0.01, item.name)
                    XCTAssertGreaterThanOrEqual(shown.maxY, pose.window.maxY - 0.01, item.name)
                    let usual = pose.window.width / layout.videoRect.width
                    XCTAssertEqual(pose.recording.scale, usual * max(1, zoom.zoom), accuracy: usual * 0.02, item.name)
                }
            }
        }
    }

    /// Whatever moves, the recording fills its window: linear blends of two
    /// covered windows stay covered.
    func testNoGapOpensWhileMoving() throws {
        for item in try cases() {
            for from in looks {
                for to in looks where to != from {
                    for zoom in [CameraState.identity, zoomed] {
                        for weight in stride(from: CGFloat(0), through: 1, by: 0.125) {
                            let pose = CameraStage.pose(for: .init(from: from, to: to, weight: weight), in: context(item.layout, zoom: zoom))
                            let shown = pose.recording.applied(to: item.layout.videoRect)
                            XCTAssertTrue(shown.insetBy(dx: -0.01, dy: -0.01).contains(pose.window),
                                          "\(item.name) \(from) \(to) \(weight): \(shown) \(pose.window)")
                        }
                    }
                }
            }
        }
    }

    func testAMoveStartsAndEndsExactlyAtItsLooks() throws {
        for item in try cases() {
            for from in looks where from != .hidden {
                for to in looks where to != from && to != .hidden {
                    let context = context(item.layout, zoom: zoomed)
                    assertSame(CameraStage.pose(for: .init(from: from, to: to, weight: 0), in: context),
                                   CameraStage.pose(for: .settled(from), in: context))
                    assertSame(CameraStage.pose(for: .init(from: from, to: to, weight: 1), in: context),
                                   CameraStage.pose(for: .settled(to), in: context))
                }
            }
        }
    }

    /// The recording stands exactly as without a layout at either end of a
    /// move to or from no camera; only the camera's opacity says it is gone.
    func testHidingTheCameraLeavesTheRecordingWhereItIs() throws {
        for item in try cases() {
            let context = context(item.layout, zoom: zoomed)
            let usual = CameraStage.pose(for: .settled(.bubble), in: context)
            for weight in [CGFloat(0), 0.3, 1] {
                let pose = CameraStage.pose(for: .init(from: .bubble, to: .hidden, weight: weight), in: context)
                XCTAssertEqual(pose.window, usual.window)
                XCTAssertEqual(pose.recording, usual.recording)
                XCTAssertEqual(pose.cameraOpacity, 1 - weight, accuracy: 0.0001)
                XCTAssertTrue(context.bubble.insetBy(dx: -0.01, dy: -0.01).contains(pose.camera))
            }
            XCTAssertEqual(CameraStage.pose(for: .settled(.hidden), in: context).cameraOpacity, 0)
        }
    }

    /// At 60 fps nothing moves farther between two frames than the move
    /// itself allows, right through the borders of touching layouts, a zoom
    /// and a cut.
    func testNothingJumpsAtTheBordersOfLayouts() throws {
        let transition = 0.45
        let path = CameraLayoutPath(segments: [
            .init(start: 1, end: 3, look: .fullScreen, transition: transition),
            .init(start: 3, end: 5, look: .sideBySide(leads: false, split: 0.36), transition: transition),
            .init(start: 5, end: 6.5, look: .hidden, transition: transition),
            .init(start: 7.5, end: 9, look: .sideBySide(leads: true, split: 0.5), transition: transition),
        ], rest: .bubble, cuts: [8.8...9.5], trim: 0...12)
        for item in try cases() where item.name.contains("0.08") {
            let layout = item.layout
            let zooms = CameraPathBuilder.build(zooms: [.init(start: 2, end: 8, level: 2, center: CGPoint(x: 0.7, y: 0.4),
                                                              follows: false, rampIn: 0.4, rampOut: 0.4)],
                                                layout: layout, cursor: nil, connect: true)
            let frame = 1.0 / 60
            func pose(_ t: Double) -> CameraPose {
                CameraStage.pose(for: path.state(at: t) ?? .settled(.bubble), in: context(layout, zoom: zooms.state(at: t)))
            }
            let diagonal = hypot(layout.canvasSize.width, layout.canvasSize.height)
            var t = 0.0
            var last = pose(0)
            while t < 11 {
                t += frame
                if t > 8.8, t < 9.5 { t = 9.5 }
                let next = pose(t)
                // A camera that isn't there may be anywhere.
                let isVisible = last.cameraOpacity > 0.001 && next.cameraOpacity > 0.001
                // Smootherstep's steepest slope is 1.875; the zoom adds its own.
                let limit = diagonal * CGFloat(1.875 * frame / transition) * 2.4
                for (a, b) in [(last.window, next.window), isVisible ? (last.camera, next.camera) : (.zero, .zero),
                               isVisible ? (last.reach, next.reach) : (.zero, .zero)] {
                    XCTAssertLessThan(hypot(a.minX - b.minX, a.minY - b.minY), limit, "\(item.name) at \(t)")
                    XCTAssertLessThan(hypot(a.maxX - b.maxX, a.maxY - b.maxY), limit, "\(item.name) at \(t)")
                }
                let step = CGFloat(1.9 * frame / transition)
                XCTAssertLessThan(abs(last.cameraOpacity - next.cameraOpacity), step, "at \(t)")
                XCTAssertLessThan(abs(last.fullness - next.fullness), step, "at \(t)")
                if isVisible { XCTAssertLessThan(abs(last.cameraRadius - next.cameraRadius), step, "at \(t)") }
                last = next
            }
        }
    }

    func testAPersonWithoutARoomStandsOnTheEdgeBelow() throws {
        for item in try cases() {
            let canvas = item.layout.canvasSize
            for side in sides {
                let look = CameraLook.sideBySide(leads: side.leads, split: side.split)
                let pose = CameraStage.pose(for: .settled(look), in: context(item.layout, cutOut: true))
                let tiles = CameraStage.tiles(layout: item.layout, leads: side.leads, split: side.split)
                let floor = canvas.height >= canvas.width && side.leads ? tiles.recording.minY : canvas.height
                XCTAssertEqual(pose.camera.maxY, floor, accuracy: 0.01, item.name)
                XCTAssertEqual(pose.camera.minY, tiles.camera.minY, item.name)
                XCTAssertTrue(pose.camera.intersection(tiles.recording).isEmpty, item.name)
                XCTAssertEqual(pose.cameraRadius, 0)
            }
        }
    }

    /// Nobody sees the edge of a tile without a room, so nobody is cut off at
    /// it. A bubble keeps the crop the user chose, and a move opens it up.
    func testAPersonWithoutARoomReachesBeyondTheTile() throws {
        for item in try cases() {
            let canvas = item.layout.canvasSize, context = context(item.layout, cutOut: true)
            XCTAssertEqual(CameraStage.pose(for: .settled(.bubble), in: context).reach, context.bubble)
            for side in sides {
                let look = CameraLook.sideBySide(leads: side.leads, split: side.split)
                let pose = CameraStage.pose(for: .settled(look), in: context)
                assertClose(pose.reach, CGRect(x: 0, y: 0, width: canvas.width, height: pose.camera.maxY), 0.01, item.name)
                for other in looks where other != look {
                    for weight in stride(from: CGFloat(0), through: 1, by: 0.125) {
                        for state in [CameraLayoutPath.State(from: other, to: look, weight: weight), .init(from: look, to: other, weight: weight)] {
                            let pose = CameraStage.pose(for: state, in: context)
                            XCTAssertTrue(pose.reach.insetBy(dx: -0.01, dy: -0.01).contains(pose.camera), "\(item.name) \(state)")
                        }
                    }
                }
            }
        }
    }
}
