import XCTest

/// Added sounds run on the edit's clock and are drawn and dragged on the
/// recording's: what the timeline shows must be what is heard.
@MainActor
final class VideoSoundClockTests: XCTestCase {

    /// Ten seconds; 2 to 4 is cut out, 6 to 8 plays at double speed.
    private func project(trim: ClosedRange<Double> = 0...10) -> VideoProject {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.trimStart = trim.lowerBound
        project.trimEnd = trim.upperBound
        project.cuts = [VideoCutSegment(startTime: 2, endTime: 4)]
        project.speeds = [VideoSpeedSegment(startTime: 6, endTime: 8, speedFactor: 2)]
        return project
    }

    private func clip(at start: Double, duration: Double, mediaStart: Double = 0, media: Double = 60, loops: Bool = false) -> VideoAudioClip {
        VideoAudioClip(kind: .music, fileName: "a.m4a", displayName: "a", startTime: start, duration: duration,
                       mediaStart: mediaStart, mediaDuration: media, loops: loops)
    }

    func testASoundEndsWhereItIsLastHeard() {
        let clock = VideoSoundClock(project: project())
        XCTAssertEqual(clock.end(of: clip(at: 1, duration: 1)), 2, accuracy: 0.000_01, "ends at the cut, not after it")
        XCTAssertEqual(clock.end(of: clip(at: 1, duration: 2)), 5, accuracy: 0.000_01, "one second before the cut, one after it")
        XCTAssertEqual(clock.end(of: clip(at: 5, duration: 1.5)), 7, accuracy: 0.000_01, "half a second of double speed")
        XCTAssertEqual(clock.end(of: clip(at: 3, duration: 1.5)), 5.5, accuracy: 0.000_01, "starts at the seam")
        XCTAssertEqual(clock.end(of: clip(at: 1, duration: 100)), 10, accuracy: 0.000_01, "never past the recording")
    }

    func testTheEndCanBeDraggedToAnyMoment() {
        let clock = VideoSoundClock(project: project())
        let sound = clip(at: 1, duration: 1)
        for (moment, duration) in [(1.5, 0.5), (2, 1), (3, 1), (5, 2), (7, 3.5), (10, 6), (0.5, VideoAudioClip.minDuration)] {
            clock.moveEnd(of: sound, to: moment)
            XCTAssertEqual(sound.duration, duration, accuracy: 0.000_01, "to \(moment)")
        }
        let short = clip(at: 1, duration: 1, media: 1.5)
        clock.moveEnd(of: short, to: 10)
        XCTAssertEqual(short.duration, 1.5, accuracy: 0.000_01, "no longer than its file")
        XCTAssertEqual(short.mediaStart, 0)
    }

    func testDraggingTheStartKeepsWhatIsHeardInPlace() {
        let clock = VideoSoundClock(project: project())
        let sound = clip(at: 1, duration: 4, mediaStart: 3)
        let end = clock.end(of: sound)
        // Over the cut: half a second before it and one after it are skipped.
        clock.moveStart(of: sound, to: 5)
        XCTAssertEqual(sound.startTime, 5)
        XCTAssertEqual(sound.mediaStart, 5, accuracy: 0.000_01)
        XCTAssertEqual(sound.duration, 2, accuracy: 0.000_01)
        XCTAssertEqual(clock.end(of: sound), end, accuracy: 0.000_01)
        // And back, further than the file goes: five seconds of it can come
        // back, but only three lie before it in the edit.
        clock.moveStart(of: sound, to: 0)
        XCTAssertEqual(sound.startTime, 0)
        XCTAssertEqual(sound.mediaStart, 2, accuracy: 0.000_01)
        XCTAssertEqual(clock.end(of: sound), end, accuracy: 0.000_01)

        let barely = clip(at: 5, duration: 3, mediaStart: 0.5)
        clock.moveStart(of: barely, to: 0)
        XCTAssertEqual(barely.mediaStart, 0, accuracy: 0.000_01)
        XCTAssertEqual(barely.startTime, 4.5, accuracy: 0.000_01, "the file starts there")
        XCTAssertEqual(barely.duration, 3.5, accuracy: 0.000_01)

        let loop = clip(at: 5, duration: 3, mediaStart: 0.5, media: 1, loops: true)
        clock.moveStart(of: loop, to: 0)
        XCTAssertEqual(loop.startTime, 0)
        XCTAssertEqual(loop.mediaStart, 0.5, "a loop begins at the same place in its file")
        XCTAssertEqual(loop.duration, 6, accuracy: 0.000_01)

        let tiny = clip(at: 5, duration: 1)
        clock.moveStart(of: tiny, to: 9)
        XCTAssertEqual(tiny.duration, VideoAudioClip.minDuration, accuracy: 0.000_01)
        XCTAssertEqual(clock.end(of: tiny), 6, accuracy: 0.000_01)
    }

    func testStretchesTellWhichSecondIsHeardWhere() {
        let clock = VideoSoundClock(project: project(trim: 1...7))
        XCTAssertEqual(clock.edit.upperBound - clock.edit.lowerBound, 3.5, accuracy: 0.000_01)
        // Starts before the trim: with the edit, from its beginning.
        XCTAssertEqual(clock.stretches(of: clip(at: 0.5, duration: 30)), [
            .init(source: 1...2, offset: 0, pace: 1),
            .init(source: 4...6, offset: 1, pace: 1),
            .init(source: 6...7, offset: 3, pace: 0.5),
        ])
        XCTAssertEqual(clock.stretches(of: clip(at: 5, duration: 0.5)), [.init(source: 5...5.5, offset: 0, pace: 1)])
        XCTAssertEqual(clock.stretches(of: clip(at: 0.2, duration: 0.5)), [], "over before the edit starts")
        XCTAssertEqual(clock.stretches(of: clip(at: 8, duration: 1)), [], "starts after its end")
        XCTAssertEqual(clock.secondsLeft(from: 5), 1.5, accuracy: 0.000_01)
        XCTAssertEqual(clock.secondsLeft(from: 0), 3.5, accuracy: 0.000_01)
        XCTAssertEqual(clock.secondsLeft(from: 7), 0, accuracy: 0.000_01)
    }

    // MARK: Changing a sound

    func testLoopingFillsTheEditAndStoppingEndsWithTheFile() {
        let whole = clip(at: 0, duration: 4, mediaStart: 1, media: 5)
        whole.setLoops(true, remaining: 30)
        XCTAssertEqual(whole.duration, 30)
        whole.setLoops(false, remaining: 30)
        XCTAssertEqual(whole.duration, 4)
        let part = clip(at: 0, duration: 2, media: 5)
        part.setLoops(true, remaining: 30)
        XCTAssertEqual(part.duration, 2, "shortened on purpose")
    }

    func testSkippingMoreOfAFileThanItHasLeft() {
        let sound = clip(at: 0, duration: 8, media: 10)
        sound.setMediaStart(5, keeping: 8)
        XCTAssertEqual(sound.duration, 5)
        sound.setMediaStart(1, keeping: 8)
        XCTAssertEqual(sound.duration, 8, "gets its length back within a drag")
        sound.setMediaStart(20, keeping: 8)
        XCTAssertEqual(sound.mediaStart + sound.duration, 10, accuracy: 0.000_01)
        XCTAssertGreaterThanOrEqual(sound.duration, VideoAudioClip.minDuration - 0.000_01)
    }

    func testAReplacedFileKeepsEverythingElse() {
        let whole = clip(at: 3, duration: 4, media: 4)
        whole.volume = 0.5
        whole.fadeOut = 1
        whole.replaceFile("b.wav", displayName: "b", mediaDuration: 9)
        XCTAssertEqual([whole.startTime, whole.volume, whole.fadeOut, whole.duration, whole.mediaDuration], [3, 0.5, 1, 9, 9])
        XCTAssertEqual(whole.fileName, "b.wav")
        let part = clip(at: 3, duration: 2, mediaStart: 6, media: 10)
        part.replaceFile("b.wav", displayName: "b", mediaDuration: 5)
        XCTAssertEqual([part.mediaStart, part.duration], [0, 2], "the new file is shorter than what was skipped")
        let loop = clip(at: 3, duration: 40, media: 10, loops: true)
        loop.replaceFile("b.wav", displayName: "b", mediaDuration: 5)
        XCTAssertEqual(loop.duration, 40)
    }
}
