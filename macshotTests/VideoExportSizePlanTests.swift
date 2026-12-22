import CoreMedia
import XCTest

/// What "Fit under" gives up, and that its arithmetic adds up.
final class VideoExportSizePlanTests: XCTestCase {
    private func goal(_ megabytes: Double, seconds: Double, size: CGSize = CGSize(width: 1920, height: 1080), fps: Int32 = 60,
                      audio: Int = 128_000, codec: VideoCodec = .h264, share: Double = 0.2, readableScale: Double = 0.35) -> VideoExportSizePlan.Goal {
        VideoExportSizePlan.Goal(limit: Int64(megabytes * 1_000_000), size: size, frameDuration: CMTime(value: 1, timescale: fps),
                                 duration: seconds, audioBitrate: audio, codec: codec, readableShare: share, readableScale: readableScale)
    }
    private func pixelsPerSecond(_ plan: VideoExportSizePlan) -> Double { plan.scale * plan.scale / plan.frameDuration.seconds }

    func testAShortVideoLosesNothing() throws {
        let plan = try XCTUnwrap(VideoExportSizePlan.make(goal(500, seconds: 10)))
        XCTAssertEqual(plan.scale, 1)
        XCTAssertEqual(plan.frameDuration, CMTime(value: 1, timescale: 60))
        XCTAssertEqual(plan.audioBitrate, 128_000)
        XCTAssertEqual(Double(plan.videoBitrate), VideoExportEncodingPlan.bestBitrate(width: 1920, height: 1080, fps: 60, codec: .h264),
                       accuracy: 1, "more than High's bitrate buys nothing")
        XCTAssertTrue(plan.isReadable)
    }

    /// Bitrate goes first, then frames, then pixels, then sharpness.
    func testTheTighterTheLimitTheMoreGoes() throws {
        // A Retina screen, one with a pixel to the point, and a size that is
        // too small to lose any.
        for readableScale in [0.35, 0.7, 1] {
            let plans = [200.0, 100, 50, 40, 30, 25, 20, 15, 10, 8, 6, 5, 4, 3].compactMap {
                VideoExportSizePlan.make(goal($0, seconds: 60, readableScale: readableScale))
            }
            XCTAssertGreaterThan(plans.count, 10)
            for (looser, tighter) in zip(plans, plans.dropFirst()) {
                XCTAssertLessThanOrEqual(pixelsPerSecond(tighter), pixelsPerSecond(looser))
                if tighter.scale == looser.scale, tighter.frameDuration == looser.frameDuration {
                    XCTAssertLessThanOrEqual(tighter.videoBitrate, looser.videoBitrate)
                }
                // Never small and at 60 fps: half the frames are missed less
                // than a third of the pixels.
                if tighter.scale < 1 { XCTAssertGreaterThanOrEqual(tighter.frameDuration.seconds, 1.0 / 30) }
                if !looser.isReadable { XCTAssertFalse(tighter.isReadable) }
            }
            XCTAssertEqual(try XCTUnwrap(plans.first).scale, 1)
            XCTAssertLessThan(try XCTUnwrap(plans.last).scale, 0.5)
        }
    }

    /// Two minutes of a quiet screen, 1920 pixels wide, under 10 MB. Retina
    /// text can do with two thirds of its pixels. With one pixel to the point
    /// it can't, and half the frames go instead. Below that the plan says so.
    func testFramesGoBeforePixelsThatTextNeeds() throws {
        func plan(_ megabytes: Double, pixelsPerPoint: Double) throws -> VideoExportSizePlan {
            try XCTUnwrap(VideoExportSizePlan.make(goal(megabytes, seconds: 120, fps: 30, share: 0.0625,
                                                        readableScale: VideoExportSizePlan.readableScale(pixelsPerPoint: pixelsPerPoint))))
        }
        let retina = try plan(10, pixelsPerPoint: 2), plain = try plan(10, pixelsPerPoint: 1)
        XCTAssertEqual(retina.scale * 1920, 1280, accuracy: 1)
        XCTAssertEqual(retina.frameDuration.seconds, 1.0 / 30, accuracy: 0.0001)
        XCTAssertEqual(plain.scale, 1)
        XCTAssertEqual(plain.frameDuration.seconds, 1.0 / 15, accuracy: 0.0001)
        XCTAssertTrue(retina.isReadable && plain.isReadable)
        for pixelsPerPoint in [1.0, 2] {
            let tiny = try plan(3, pixelsPerPoint: pixelsPerPoint)
            XCTAssertLessThan(tiny.scale * pixelsPerPoint, 0.7)
            XCTAssertFalse(tiny.isReadable, "sharp enough, but too small")
        }
        // A size the user picked is not the limit's fault.
        XCTAssertTrue(try plan(100, pixelsPerPoint: 0.3).isReadable)
        for odd in [0, -1, .nan, .infinity] { XCTAssertEqual(VideoExportSizePlan.readableScale(pixelsPerPoint: odd), 1) }
    }

    func testEveryPlanFitsItsLimit() throws {
        for seconds in [0.03, 1, 12, 95, 600, 7200] {
            for megabytes in [1.0, 10, 25, 50, 999] {
                for fps in [Int32(120), 60, 30, 24] {
                    for audio in [0, 64_000, 192_000] {
                        guard let plan = VideoExportSizePlan.make(goal(megabytes, seconds: seconds, fps: fps, audio: audio)) else { continue }
                        let bytes = Double(plan.videoBitrate + plan.audioBitrate) * seconds / 8
                        XCTAssertLessThan(bytes, megabytes * 1_000_000 * VideoExportSizePlan.safety, "\(megabytes) MB, \(seconds) s, \(fps) fps")
                        XCTAssertGreaterThan(plan.videoBitrate, 0)
                        XCTAssertLessThanOrEqual(plan.audioBitrate, audio)
                        XCTAssertEqual(plan.audioBitrate == 0, audio == 0, "sound is never dropped")
                        // Frames go by whole multiples: those left are the recording's.
                        let repeats = plan.frameDuration.seconds * Double(fps)
                        XCTAssertEqual(repeats, repeats.rounded(), accuracy: 0.0001)
                    }
                }
            }
        }
    }

    func testAVideoThatIsTooLongHasNoPlan() {
        XCTAssertNil(VideoExportSizePlan.make(goal(1, seconds: 3600)))
        XCTAssertNil(VideoExportSizePlan.make(goal(0.001, seconds: 10)))
        XCTAssertNotNil(VideoExportSizePlan.make(goal(1000, seconds: 3600)))
    }

    func testGoalsThatMakeNoSenseHaveNoPlan() {
        for odd in [goal(10, seconds: 0), goal(10, seconds: -1), goal(10, seconds: .nan), goal(10, seconds: .infinity),
                    goal(10, seconds: 5, size: .zero), goal(0, seconds: 5), goal(-3, seconds: 5),
                    goal(10, seconds: 5, size: CGSize(width: CGFloat.infinity, height: 100))] {
            XCTAssertNil(VideoExportSizePlan.make(odd))
        }
    }

    // MARK: The second try

    func testTheSecondTryUsesWhatTheFirstOneTook() throws {
        let goal = goal(25, seconds: 60)
        let first = try XCTUnwrap(VideoExportSizePlan.make(goal))
        // 8 % over: the encoder followed the bitrate, only not closely enough.
        let second = try XCTUnwrap(first.retry(after: 27_000_000, goal: goal))
        XCTAssertEqual(second.scale, first.scale)
        XCTAssertEqual(second.frameDuration, first.frameDuration)
        XCTAssertLessThan(Double(second.videoBitrate), Double(first.videoBitrate) * 25 / 27)
        XCTAssertGreaterThan(Double(second.videoBitrate), Double(first.videoBitrate) * 0.7)
        // Twice the size: it ignored the bitrate, so another one won't help.
        let smaller = try XCTUnwrap(first.retry(after: 50_000_000, goal: goal))
        XCTAssertLessThan(pixelsPerSecond(smaller), pixelsPerSecond(first) * 0.5)
        XCTAssertNil(first.retry(after: 10_000_000, goal: goal), "it is under the limit")
    }

    /// Ten times the size (a screen full of noise): less than everything it
    /// can give up is no use.
    func testTheSecondTryGoesAsFarAsItMust() throws {
        let goal = goal(25, seconds: 60)
        let first = try XCTUnwrap(VideoExportSizePlan.make(goal))
        let smallest = try XCTUnwrap(first.retry(after: 250_000_000, goal: goal))
        XCTAssertEqual(smallest.scale * 1920, 640, accuracy: 2)
        XCTAssertEqual(smallest.frameDuration.seconds, 1.0 / 15, accuracy: 0.001)
        XCTAssertLessThan(Double(smallest.videoBitrate) * 60 / 8, 25_000_000 * 0.75, "with room to spare: there is no third try")
        // Nothing left to give up.
        XCTAssertNil(smallest.retry(after: 60_000_000, goal: goal))
    }

    // MARK: How much a picture needs

    func testBusyTakesNeedMoreThanStillOnes() {
        func share(_ megabits: Double, isTake: Bool = true, codec: CMVideoCodecType? = kCMVideoCodecType_H264) -> Double {
            VideoExportSizePlan.readableShare(source: .init(
                size: CGSize(width: 1920, height: 1080), averageBitrate: megabits * 1_000_000, codec: codec, nominalFPS: 30,
                minimumFrameDuration: 1.0 / 30, frameDuration: CMTime(value: 1, timescale: 30)), isTake: isTake)
        }
        XCTAssertLessThan(share(1), share(10))
        XCTAssertLessThanOrEqual(share(10), share(25))
        for value in [share(0.01), share(1), share(25), share(900), share(0), share(.nan), share(-1), share(5, codec: nil),
                      share(3, isTake: false), VideoExportSizePlan.readableShare(source: nil, isTake: true)] {
            XCTAssertGreaterThanOrEqual(value, VideoExportSizePlan.lowestShare)
            XCTAssertLessThanOrEqual(value, 0.2)
        }
        XCTAssertEqual(share(5, codec: kCMVideoCodecType_AppleProRes422), 0.2, "nothing to learn from an editing codec")
    }
}

/// Which frame rate a movie gets.
@MainActor
final class VideoExportFrameRateTests: XCTestCase {
    private func rate(_ setting: VideoExportFrameRate, source: Int32, moves: Bool) -> Double {
        1 / setting.frameDuration(source: CMTime(value: 1, timescale: source), somethingMoves: moves).seconds
    }

    func testARateAboveTheRecordingsNeedsSomethingThatMoves() {
        for moves in [false, true] {
            XCTAssertEqual(rate(.source, source: 30, moves: moves), 30)
            XCTAssertEqual(rate(.fixed(24), source: 60, moves: moves), 24, accuracy: 0.0001)
            XCTAssertEqual(rate(.fixed(30), source: 30, moves: moves), 30)
        }
        XCTAssertEqual(rate(.fixed(60), source: 30, moves: false), 30, "60 would show every frame twice")
        XCTAssertEqual(rate(.fixed(60), source: 30, moves: true), 60)
        for value in VideoExportFrameRate.rates.map(VideoExportFrameRate.fixed) + [.source] {
            XCTAssertEqual(VideoExportFrameRate(storedValue: value.storedValue), value)
        }
        for odd in ["", "0", "-30", "61", "Source", "24.0"] { XCTAssertNil(VideoExportFrameRate(storedValue: odd), odd) }
    }

    func testWhatMovesBetweenTwoRecordedFrames() {
        func moves(pointer: Bool = false, keys: Bool = false, camera: Bool = false, _ change: (VideoProject) -> Void = { _ in }) -> Bool {
            let project = VideoProject(sourceDuration: 10, look: VideoLook())
            change(project)
            return VideoEditorExporter.movesBetweenFrames(project, drawsPointer: pointer, drawsKeystrokes: keys, hasCamera: camera)
        }
        XCTAssertFalse(moves())
        // A cut, a trim, a crop or a slower part shows recorded frames only.
        XCTAssertFalse(moves { $0.trimStart = 1; $0.cuts = [VideoCutSegment(startTime: 2, endTime: 3)] })
        XCTAssertFalse(moves { $0.speeds = [VideoSpeedSegment(startTime: 1, endTime: 2, speedFactor: 0.5)] })
        XCTAssertFalse(moves { $0.freezes = [VideoFreezeSegment(atTime: 1, holdDuration: 1)] })
        XCTAssertTrue(moves { $0.speeds = [VideoSpeedSegment(startTime: 1, endTime: 2, speedFactor: 2)] })
        XCTAssertTrue(moves { $0.zooms = [VideoZoomSegment(startTime: 1, endTime: 2)] })
        XCTAssertTrue(moves(pointer: true) { $0.look.cursor.show = true })
        XCTAssertFalse(moves(pointer: true) { $0.look.cursor.show = false; $0.look.cursor.clickEffect = .none })
        XCTAssertTrue(moves(keys: true) { $0.look.keystrokes.show = true })
        XCTAssertFalse(moves(keys: true) { $0.look.keystrokes.show = false })
        XCTAssertTrue(moves(camera: true) { $0.look.camera.show = true })
        XCTAssertTrue(moves { $0.fadeIn = 0.5 })
    }
}
