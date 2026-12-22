import CoreGraphics
import XCTest

/// Where the window of a recording that fills the canvas is: its size, how far
/// it goes, and the path it takes after the pointer.
@MainActor
final class VideoFollowWindowTests: XCTestCase {
    private let fullHD = CGSize(width: 1920, height: 1080)
    private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    private func frame(_ aspect: VideoAspectRatio, fills: Bool = true) -> VideoFrameStyle {
        var style = VideoFrameStyle()
        style.aspect = aspect
        style.fillsCanvas = fills
        return style
    }

    private func window(_ aspect: VideoAspectRatio = .vertical9x16, content: CGSize? = nil, crop: CGRect? = nil) throws -> VideoFillWindow {
        try XCTUnwrap(VideoFillWindow(contentSize: content ?? fullHD, crop: crop ?? whole, frame: frame(aspect)))
    }

    /// A pointer that is at `points` at those times and moves straight between
    /// them.
    private func track(_ points: [(t: Double, x: Double, y: Double)]) -> CursorTrack {
        CursorTrack(start: 0, interval: 1, xs: [], ys: [], rawTimes: points.map(\.t), rawXs: points.map { Float($0.x) },
                    rawYs: points.map { Float($0.y) }, burstStarts: [], burstEnds: [])
    }

    private func run(_ from: Double, _ to: Double, rate: Double = 1) -> VideoFollowPathBuilder.Run {
        run(.fresh, from, to, rate: rate)
    }

    private func run(_ start: VideoFollowPathBuilder.Run.Start, _ from: Double, _ to: Double, rate: Double = 1) -> VideoFollowPathBuilder.Run {
        .init(start: start, pieces: [.init(start: from, end: to, rate: rate)])
    }

    /// The fastest it moves between two frames at 60 a second, in shares of the
    /// window's width.
    private func largestStep(_ path: VideoFollowPath, from: Double, to: Double, rate: Double = 1) -> CGFloat {
        let step = rate / 60
        return stride(from: from, to: to - step, by: step).map { t in
            let a = path.origin(at: t), b = path.origin(at: t + step)
            return max(abs(a.x - b.x) / path.window.size.width, abs(a.y - b.y) / path.window.size.height)
        }.max() ?? 0
    }

    // MARK: The window

    func testWindowIsTheLargestOneOfTheCanvasShape() throws {
        let vertical = try window()
        XCTAssertEqual(vertical.size, CGSize(width: 608, height: 1080), "what is exported at the original size")
        XCTAssertEqual(vertical.canvas.width / vertical.canvas.height, 9.0 / 16, accuracy: 0.000_1)
        XCTAssertTrue(vertical.movesHorizontally)
        XCTAssertFalse(vertical.movesVertically)
        XCTAssertEqual(vertical.xs, 0...1312)
        XCTAssertEqual(vertical.magnification, 1920.0 / 608, accuracy: 0.001)

        let square = try window(.square)
        XCTAssertEqual(square.size, CGSize(width: 1080, height: 1080))
        XCTAssertEqual(square.xs, 0...840)

        // A tall recording in a wide canvas moves up and down.
        let wide = try window(.wide16x9, content: CGSize(width: 1080, height: 1920))
        XCTAssertEqual(wide.size, CGSize(width: 1080, height: 608))
        XCTAssertFalse(wide.movesHorizontally)
        XCTAssertTrue(wide.movesVertically)
        XCTAssertEqual(wide.ys, 0...1312)
    }

    func testWindowStaysInTheUsersCrop() throws {
        let crop = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.5)
        let window = try window(crop: crop)
        XCTAssertEqual(window.size, CGSize(width: 304, height: 540))
        XCTAssertEqual(window.xs, 480...1136)
        XCTAssertEqual(window.ys, 108...108)
        for position in [CGPoint(x: 0, y: 0), CGPoint(x: 0.37, y: 0.9), CGPoint(x: 1, y: 1), CGPoint(x: -3, y: 8), CGPoint(x: CGFloat.nan, y: 0)] {
            let origin = window.origin(at: position), shown = window.crop(at: origin)
            XCTAssertGreaterThanOrEqual(shown.minX, crop.minX - 0.000_001)
            XCTAssertLessThanOrEqual(shown.maxX, crop.maxX + 0.000_001)
            XCTAssertGreaterThanOrEqual(shown.minY, crop.minY - 0.000_001)
            XCTAssertLessThanOrEqual(shown.maxY, crop.maxY + 0.000_001)
            XCTAssertEqual(origin.x, origin.x.rounded(), "whole pixels keep a window at rest sharp")
        }
        XCTAssertEqual(window.position(of: window.origin(at: CGPoint(x: 0.3, y: 0.2)), keeping: CGPoint(x: 0, y: 0.2)).x, 0.3, accuracy: 0.001)
        XCTAssertEqual(window.position(of: CGPoint(x: 700, y: 0), keeping: CGPoint(x: 0, y: 0.2)).y, 0.2, "it can't move that way")
    }

    func testThereIsNoWindowWithoutAnotherShape() {
        XCTAssertNil(VideoFillWindow(contentSize: fullHD, crop: whole, frame: frame(.vertical9x16, fills: false)))
        XCTAssertNil(VideoFillWindow(contentSize: fullHD, crop: whole, frame: frame(.auto)))
        XCTAssertNil(VideoFillWindow(contentSize: fullHD, crop: whole, frame: frame(.wide16x9)))
        XCTAssertNil(VideoFillWindow(contentSize: CGSize(width: 1920, height: 1078), crop: whole, frame: frame(.wide16x9)), "as good as the same")
        XCTAssertNil(VideoFillWindow(contentSize: .zero, crop: whole, frame: frame(.square)))
        XCTAssertNil(frame(.square).canvasRatio(otherThan: CGSize(width: 500, height: 500)))
        XCTAssertNotNil(frame(.square).canvasRatio(otherThan: fullHD))
    }

    func testFilledCanvasHasTheRecordingsOwnPixels() throws {
        for (aspect, canvas) in [(VideoAspectRatio.vertical9x16, CGSize(width: 608, height: 1080)),
                                 (.square, CGSize(width: 1080, height: 1080)), (.portrait4x5, CGSize(width: 864, height: 1080))] {
            let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: fullHD, crop: whole, frame: frame(aspect)))
            XCTAssertEqual(layout.canvasSize, canvas)
            XCTAssertEqual(layout.videoRect, CGRect(origin: .zero, size: canvas), "no background shows")
            XCTAssertEqual(layout.contentScale, 1, accuracy: 0.000_001)
            XCTAssertEqual(layout.cornerRadius, 0)
            XCTAssertFalse(layout.drawsBackground)
            // The window rests in the middle of its ways.
            XCTAssertEqual(layout.crop.midX, 0.5, accuracy: 0.001)
            XCTAssertEqual(layout.reach, whole)
            XCTAssertLessThanOrEqual(layout.reachRect.minX, 0)
            XCTAssertGreaterThanOrEqual(layout.reachRect.maxX, canvas.width)
        }
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: fullHD, crop: whole, frame: frame(.vertical9x16)))
        let native = try XCTUnwrap(VideoSceneGeometry.nativeCanvasSize(contentSize: fullHD, crop: whole, frame: frame(.vertical9x16)))
        XCTAssertEqual(native, CGSize(width: 607.5, height: 1080))
        let social = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: fullHD, crop: whole, frame: frame(.vertical9x16),
                                                             scale: 1920 / native.height))
        XCTAssertEqual(social.canvasSize, CGSize(width: 1080, height: 1920))
        // Sliding it keeps everything else.
        let moved = layout.showing(from: CGPoint(x: 100, y: 0))
        XCTAssertEqual(moved.crop.minX * 1920, 100, accuracy: 0.000_1)
        XCTAssertEqual(moved.canvasSize, layout.canvasSize)
        XCTAssertEqual(moved.canvasPoint(forContent: CGPoint(x: 100.0 / 1920, y: 0)).x, 0, accuracy: 0.000_1)
        XCTAssertEqual(layout.scaled(by: 0.5).fill, layout.fill, "the preview shows the same")
    }

    // MARK: Old projects

    func testFillingIsOffInEveryProjectThatDoesntSaySo() throws {
        let old = #"{"enabled":true,"aspect":"vertical9x16","padding":0.1}"#
        let style = try JSONDecoder().decode(VideoFrameStyle.self, from: Data(old.utf8))
        XCTAssertFalse(style.fillsCanvas)
        XCTAssertTrue(style.followsPointer)
        XCTAssertEqual(style.windowPosition, CGPoint(x: 0.5, y: 0.5))
        XCTAssertFalse(VideoFrameStyle().fillsCanvas)
        XCTAssertFalse(VideoLook().frame.fillsCanvas)

        var changed = style
        changed.fillsCanvas = true
        changed.followsPointer = false
        changed.windowPosition = CGPoint(x: 0.2, y: 0.8)
        XCTAssertEqual(try JSONDecoder().decode(VideoFrameStyle.self, from: JSONEncoder().encode(changed)), changed)
        let damaged = #"{"fillsCanvas":"yes","followsPointer":7,"windowPosition":[40,-3]}"#
        let repaired = try JSONDecoder().decode(VideoFrameStyle.self, from: Data(damaged.utf8))
        XCTAssertFalse(repaired.fillsCanvas)
        XCTAssertTrue(repaired.followsPointer)
        XCTAssertEqual(repaired.windowPosition, CGPoint(x: 1, y: 0))
    }

    // MARK: The path

    func testWindowRestsWhileThePointerStaysNearItsMiddle() throws {
        let window = try window()
        // The dead zone is 45% of half of the window: 137 pixels to each side.
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.5, 0.5), (2, 0.56, 0.5), (4, 0.46, 0.5), (8, 0.55, 0.5)]),
                                                      runs: [run(0, 8)]))
        let start = path.origin(at: 0)
        for t in stride(from: 0, through: 8, by: 0.1) { XCTAssertEqual(path.origin(at: t), start, "at \(t)") }
        XCTAssertEqual(start.x, start.x.rounded())
    }

    func testWindowGlidesAfterThePointerAndRestsOnIt() throws {
        let window = try window()
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.2, 0.5), (3, 0.2, 0.5), (3.4, 0.7, 0.5), (9, 0.7, 0.5)]),
                                                      runs: [run(0, 9)]))
        XCTAssertEqual(path.middle(at: 0).x, 384, accuracy: 1)
        XCTAssertEqual(path.middle(at: 2.6).x, 384, accuracy: 1)
        // On its way a moment before the pointer, and there soon after it.
        XCTAssertGreaterThan(path.middle(at: 3.2).x, 388)
        XCTAssertEqual(path.middle(at: 5).x, 1344, accuracy: 3)
        XCTAssertEqual(path.middle(at: 8).x, 1344, accuracy: 0.51)
        XCTAssertEqual(path.origin(at: 8).x, path.origin(at: 8).x.rounded(), "sharp at rest")
        XCTAssertEqual(path.origin(at: 8), path.origin(at: 8.9), "and still")
        // Calm: less than a twentieth of the window from one frame to the next.
        XCTAssertLessThan(largestStep(path, from: 0, to: 9), 0.05)
        // It never turns around on its way.
        var last = path.middle(at: 0).x
        for t in stride(from: 0, through: 9, by: 1.0 / 60) {
            let x = path.middle(at: t).x
            XCTAssertGreaterThanOrEqual(x, last - 0.01, "at \(t)")
            last = x
        }
    }

    func testWindowNeverShowsTheRecordingsEdgeAndStopsSoftlyThere() throws {
        let window = try window()
        let points: [(Double, Double, Double)] = [(0, 0.5, 0.5), (1, 0.5, 0.5), (1.3, 0.01, 0.2), (4, 0.01, 0.9), (4.4, 0.99, 0.1), (9, 0.99, 0.9)]
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track(points.map { (t: $0.0, x: $0.1, y: $0.2) }), runs: [run(0, 9)]))
        for t in stride(from: 0, through: 9, by: 1.0 / 60) {
            let origin = path.origin(at: t)
            XCTAssertGreaterThanOrEqual(origin.x, 0)
            XCTAssertLessThanOrEqual(origin.x, 1312)
            XCTAssertEqual(origin.y, 0)
        }
        XCTAssertEqual(path.origin(at: 3.6).x, 0)
        XCTAssertEqual(path.origin(at: 8.9).x, 1312)
        // Its last tenth of a second before the edge is much slower than the way there.
        let arrival = try XCTUnwrap(stride(from: 1.0, through: 4, by: 1.0 / 60).first { path.origin(at: $0).x < 0.5 })
        let steps = stride(from: 0, to: arrival, by: 0.1).map { abs(path.origin(at: $0 + 0.1).x - path.origin(at: $0).x) }
        XCTAssertLessThan(abs(path.origin(at: arrival - 0.1).x - path.origin(at: arrival).x), (steps.max() ?? 0) / 10)
    }

    func testPointerThatKeepsMovingIsFollowedWithoutJitter() throws {
        let window = try window()
        // Small circles around a button, then a slow drag across the screen.
        var points: [(t: Double, x: Double, y: Double)] = []
        for n in 0...600 {
            let t = Double(n) / 60
            points.append(t < 5 ? (t, 0.3 + 0.02 * sin(t * 9), 0.5 + 0.03 * cos(t * 7)) : (t, 0.3 + (t - 5) * 0.1, 0.5))
        }
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track(points), runs: [run(0, 10)]))
        for t in stride(from: 0, through: 4.5, by: 0.05) { XCTAssertEqual(path.origin(at: t), path.origin(at: 0), "circles don't move it") }
        XCTAssertLessThan(largestStep(path, from: 0, to: 10), 0.02)
        for t in stride(from: 0, through: 10, by: 0.1) {
            let shown = CGRect(origin: path.origin(at: t), size: window.size)
            let p = CGPoint(x: (points.last { $0.t <= t }?.x ?? 0) * 1920, y: 540)
            XCTAssertTrue(shown.contains(p), "the pointer is in the picture at \(t)")
        }
    }

    func testBothDirectionsMoveWhenTheCropLeavesRoom() throws {
        // A canvas of the crop's shape has room to neither side; with zooms a
        // window can go both ways, and it does.
        let window = try window()
        let zoom = CameraPathBuilder.Zoom(start: 0, end: 8, level: 2, center: CGPoint(x: 0.5, y: 0.5), follows: true, rampIn: 0.5, rampOut: 0.5)
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.2, 0.2), (3, 0.2, 0.2), (3.4, 0.8, 0.9), (8, 0.8, 0.9)]),
                                                      runs: [run(0, 8)], zooms: [zoom]))
        XCTAssertEqual(path.middle(at: 2.5).y, 270, accuracy: 1, "half of what a 2x zoom shows")
        XCTAssertEqual(path.middle(at: 6).x, 1536, accuracy: 2)
        XCTAssertEqual(path.middle(at: 6).y, 810, accuracy: 2)
    }

    func testWithoutAPointerItStaysWhereItWasPut() throws {
        let window = try window()
        let empty = VideoFollowPathBuilder.build(.init(window: window, position: CGPoint(x: 0.25, y: 0.5), track: track([]), runs: [run(0, 5)]))
        for t in [0, 2.5, 5] { XCTAssertEqual(empty.origin(at: t), CGPoint(x: 328, y: 0)) }
        let fixed = VideoFollowPath(window: window, at: CGPoint(x: 1, y: 0))
        XCTAssertTrue(fixed.isFixed)
        for t in [-3, 0, 99, Double.nan] { XCTAssertEqual(fixed.origin(at: t), CGPoint(x: 1312, y: 0)) }
    }

    func testPointerOutsideOfTheCropDoesntPullTheWindow() throws {
        let window = try window(crop: CGRect(x: 0, y: 0, width: 0.6, height: 1))
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.2, 0.5), (2, 0.2, 0.5), (2.1, 0.95, 0.5), (6, 0.95, 0.5)]),
                                                      runs: [run(0, 6)]))
        XCTAssertEqual(path.middle(at: 5.5).x, 384, accuracy: 2)
    }

    func testEveryPartAfterACutStartsSettled() throws {
        let window = try window()
        let pointer = track([(0, 0.2, 0.5), (4, 0.2, 0.5), (4.5, 0.8, 0.5), (12, 0.8, 0.5)])
        let path = VideoFollowPathBuilder.build(.init(window: window, track: pointer, runs: [run(0, 3), run(.cut, 6, 12)]))
        XCTAssertEqual(path.middle(at: 2.9).x, 384, accuracy: 1)
        for t in stride(from: 6, through: 7, by: 1.0 / 60) { XCTAssertEqual(path.middle(at: t).x, 1536, accuracy: 1, "no glide after the cut") }
        XCTAssertEqual(path.middle(at: 6 - 0.0005).x, 1536, accuracy: 1, "its first frame, a hair early")
        // A pause that was cut out doesn't move it.
        let paused = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.4, 0.5), (3, 0.4, 0.5), (8, 0.44, 0.5), (12, 0.44, 0.5)]),
                                                        runs: [run(0, 3), run(.cut, 8, 12)]))
        XCTAssertEqual(paused.origin(at: 2.9), paused.origin(at: 8))
        XCTAssertEqual(paused.origin(at: 8), paused.origin(at: 11))
        // Another take has nothing to do with the one before.
        let taken = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.4, 0.5), (3, 0.4, 0.5), (3.01, 0.44, 0.5), (12, 0.44, 0.5)]),
                                                       runs: [run(0, 3), run(.fresh, 3, 12)]))
        XCTAssertEqual(taken.middle(at: 3.1).x, 0.44 * 1920, accuracy: 1)
    }

    func testMotionBlurDoesntReachOverACut() throws {
        let window = try window()
        let pointer = track([(0, 0.2, 0.5), (4, 0.2, 0.5), (4.5, 0.8, 0.5), (12, 0.8, 0.5)])
        let path = VideoFollowPathBuilder.build(.init(window: window, track: pointer, runs: [run(0, 3), run(.cut, 6, 12)]))
        XCTAssertEqual(path.time(5.99, of: 6.005), 6, accuracy: 0.000_1)
        XCTAssertEqual(path.time(2.98, of: 6), 6, accuracy: 0.000_1)
        XCTAssertEqual(path.time(6.98, of: 7), 6.98, accuracy: 0.000_1)
        XCTAssertEqual(path.time(2.4, of: 2.5), 2.4, accuracy: 0.000_1)
        // Two speeds in a row are one movement.
        let fast = VideoFollowPathBuilder.build(.init(window: window, track: pointer, runs: [
            .init(start: .fresh, pieces: [.init(start: 0, end: 2, rate: 1), .init(start: 2, end: 8, rate: 4), .init(start: 8, end: 12, rate: 1)])]))
        XCTAssertEqual(fast.time(1.95, of: 2.02), 1.95, accuracy: 0.000_1)
        XCTAssertEqual(fast.time(7.9, of: 8.01), 7.9, accuracy: 0.000_1)
    }

    func testFastPartsAreJustAsCalm() throws {
        let window = try window()
        // Across the screen and back every four seconds.
        let points = (0...12).map { (t: Double($0) * 2, x: $0 % 2 == 0 ? 0.15 : 0.85, y: 0.5) }
        for rate in [1.0, 2, 4, 8] {
            let path = VideoFollowPathBuilder.build(.init(window: window, track: track(points), runs: [run(0, 24, rate: rate)]))
            let step = largestStep(path, from: 0, to: 24, rate: rate)
            XCTAssertLessThan(step, 0.06, "\(rate)x: \(step)")
        }
    }

    func testVideoThatLoopsEndsWhereItStarts() throws {
        let window = try window()
        let path = VideoFollowPathBuilder.build(.init(window: window, track: track([(0, 0.2, 0.5), (3, 0.2, 0.5), (3.5, 0.8, 0.5), (12, 0.8, 0.5)]),
                                                      runs: [run(0, 10), run(.goesOn, 10, 12)], loop: 0...10))
        XCTAssertEqual(path.middle(at: 10).x, path.middle(at: 0).x, accuracy: 0.01)
        XCTAssertGreaterThan(path.middle(at: 9).x, 1500)
        XCTAssertLessThan(largestStep(path, from: 0, to: 12), 0.08)
    }

    func testHourLongTakeIsBuiltOnceAndReadInConstantTime() throws {
        let window = try window()
        var points: [(t: Double, x: Double, y: Double)] = []
        for n in 0..<36_000 { points.append((Double(n) / 10, 0.5 + 0.45 * sin(Double(n) / 37), 0.5 + 0.4 * cos(Double(n) / 53))) }
        let input = VideoFollowPathBuilder.Input(window: window, track: track(points), runs: [run(0, 3600)])
        let began = Date()
        let path = VideoFollowPathBuilder.build(input)
        let built = Date().timeIntervalSince(began)
        XCTAssertEqual(path.xs.count, 216_001)
        // Debug builds are many times slower than what ships.
        XCTAssertLessThan(built, 6, "took \(built) s")
        let read = Date()
        var sum: CGFloat = 0
        for n in 0..<100_000 { sum += path.origin(at: Double(n) * 0.036).x }
        XCTAssertGreaterThan(sum, 0)
        XCTAssertLessThan(Date().timeIntervalSince(read), 2)
        print("follow path: one hour built in \(built) s")
    }

    // MARK: Runs

    func testRunsAreWhatPlaysWithoutAJump() {
        let project = VideoProject(sourceDuration: 30, look: VideoLook())
        project.trimStart = 2
        project.trimEnd = 28
        project.cuts = [VideoCutSegment(startTime: 10, endTime: 12)]
        project.speeds = [VideoSpeedSegment(startTime: 14, endTime: 18, speedFactor: 4)]
        let runs = VideoFollowPaths.runs(of: project, duration: 30)
        XCTAssertEqual(runs.map(\.start), [.fresh, .fresh, .cut, .goesOn])
        XCTAssertEqual(runs.map { $0.pieces.map(\.start) }, [[0], [2], [12, 14, 18], [28]])
        XCTAssertEqual(runs[2].pieces.map(\.rate), [1, 4, 1])
        XCTAssertEqual(runs.last?.pieces.last?.end, 30)
        // The takes of a joined recording are parts of their own.
        let joined = VideoFollowPaths.runs(of: project, duration: 30, takes: [0, 6, 12, 20])
        XCTAssertEqual(joined.map(\.start), [.fresh, .fresh, .fresh, .fresh, .fresh, .goesOn])
        XCTAssertEqual(joined.map { $0.pieces[0].start }, [0, 2, 6, 12, 20, 28])
    }
}
