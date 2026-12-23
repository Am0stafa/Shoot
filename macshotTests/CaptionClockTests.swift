import XCTest

/// Captions are tied to moments of the recording, and people see them at times
/// of the finished video. These go both ways, through every kind of edit.
@MainActor
final class CaptionClockTests: XCTestCase {

    private func project(duration: Double = 20, _ change: (VideoProject) -> Void = { _ in }) -> VideoProject {
        let project = VideoProject(sourceDuration: duration, look: VideoLook())
        change(project)
        return project
    }

    private func pieces(_ project: VideoProject) -> [VideoSpeeds.Piece] {
        VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
    }

    private func card(at time: Double, for seconds: Double) -> VideoInsertSegment {
        var card = VideoInsertSegment.Card()
        card.title = "card"
        return VideoInsertSegment(kind: .card, atTime: time, duration: seconds, card: card)
    }

    private func caption(_ start: Double, _ end: Double, _ text: String = "one two") -> VideoCaptionSegment {
        VideoCaptionSegment(startTime: start, endTime: end, text: text)
    }

    /// Starts and ends, to the millisecond a subtitle file holds.
    private func times(_ captions: [VideoCaptionSegment]) -> [[Double]] {
        captions.map { [$0.startTime, $0.endTime].map { ($0 * 1000).rounded() / 1000 } }
    }

    /// 0-4 at 1x, 4-8 at 2x (2 s), hold 10 for 3 s, 12-14 cut, a 5 s card at 16.
    /// The video: 0-4, 4-6, 6-8, [8-11 held], 11-13, 13-15, [15-20 card], 20-24.
    private func everything() -> VideoProject {
        project {
            $0.speeds = [VideoSpeedSegment(startTime: 4, endTime: 8, speedFactor: 2)]
            $0.freezes = [VideoFreezeSegment(atTime: 10, holdDuration: 3)]
            $0.cuts = [VideoCutSegment(startTime: 12, endTime: 14)]
            $0.inserts = [self.card(at: 16, for: 5)]
        }
    }

    // MARK: From the finished video to the recording

    func testTimesOfTheVideoGoBackToTheRecording() {
        let pieces = pieces(everything())
        func recorded(_ start: Double, _ end: Double) -> [Double]? {
            VideoOutputClock.recorded([caption(start, end)], in: pieces).captions.first.map {
                [$0.start.source, $0.start.held, $0.end.source, $0.end.held].map { ($0 * 1000).rounded() / 1000 }
            }
        }
        XCTAssertEqual(recorded(1, 3), [1, 0, 3, 0], "as recorded")
        XCTAssertEqual(recorded(4.5, 5.5), [5, 0, 7, 0], "twice as fast")
        XCTAssertEqual(recorded(3, 7), [3, 0, 9, 0], "over a change of speed")
        XCTAssertEqual(recorded(7, 12), [9, 0, 11, 0], "over a freeze")
        XCTAssertEqual(recorded(9, 10.5), [10, 1, 10, 2.5], "within a freeze")
        XCTAssertEqual(recorded(9, 12), [10, 1, 11, 0], "out of a freeze")
        XCTAssertEqual(recorded(7, 9), [9, 0, 10, 1], "into a freeze")
        XCTAssertEqual(recorded(12, 14), [11, 0, 15, 0], "over a cut: the end comes from behind it")
        XCTAssertEqual(recorded(12.5, 13), [11.5, 0, 12, 0], "up to a cut, not to its far side")
        XCTAssertEqual(recorded(13, 13.5), [14, 0, 14.5, 0], "from a cut on")
        XCTAssertEqual(recorded(14, 21), [15, 0, 17, 0], "over an insert")
        XCTAssertEqual(recorded(14, 17), [15, 0, 16, 0], "ends under an insert")
        XCTAssertEqual(recorded(17, 21), [16, 0, 17, 0], "starts under an insert")
        XCTAssertEqual(recorded(23, 30), [19, 0, 20, 0], "past the end")
        XCTAssertEqual(recorded(11, 12), [10, 3, 11, 0], "right after a freeze, not on it")
        XCTAssertEqual(recorded(7, 8), [9, 0, 10, 0], "right before a freeze")
    }

    func testWhatIsOnlySeenUnderAnInsertOrAfterTheEndIsCounted() {
        let result = VideoOutputClock.recorded([caption(1, 2), caption(15.5, 19), caption(15, 20), caption(24, 26), caption(30, 31)],
                                               in: pieces(everything()))
        XCTAssertEqual(times(result.captions), [[1, 2]])
        XCTAssertEqual(result.hidden, 4)
        XCTAssertEqual(VideoOutputClock.recorded([caption(0, 1)], in: []).hidden, 1, "nothing is left of the recording")
    }

    /// A trimmed start moves everything, and an intro and an outro play around it.
    func testATrimmedEditWithAnIntro() {
        let project = everything()
        project.trimStart = 2; project.trimEnd = 18
        project.inserts.insert(card(at: 2, for: 4), at: 0)
        project.inserts.append(card(at: 18, for: 2))
        let pieces = pieces(project)
        let result = VideoOutputClock.recorded([caption(0, 5), caption(5, 5.9), caption(4, 4.5), caption(23.5, 28)], in: pieces)
        XCTAssertEqual(times(result.captions), [[2, 3], [2, 2.5], [3, 3.9], [17.5, 18]])
        XCTAssertEqual(result.hidden, 0)
    }

    // MARK: And forth again

    /// What an exported file holds comes back as it was, whatever the edit: read
    /// in and written out again, the times don't move.
    func testAnImportedFileIsExportedTheSame() {
        var random = SeededGenerator(seed: 11)
        for round in 0..<60 {
            let project = project(duration: 60) { project in
                func moment() -> Double { (Double.random(in: 0...60, using: &random) * 1000).rounded() / 1000 }
                var at = Double.random(in: 1...6, using: &random)
                while at < 54 {
                    let length = Double.random(in: 0.5...5, using: &random)
                    switch Int.random(in: 0..<4, using: &random) {
                    case 0: project.cuts.append(VideoCutSegment(startTime: at, endTime: at + length))
                    case 1: project.speeds.append(VideoSpeedSegment(startTime: at, endTime: at + length, speedFactor: [0.5, 1.5, 3, 8][round % 4]))
                    case 2: project.freezes.append(VideoFreezeSegment(atTime: at, holdDuration: length))
                    default: project.inserts.append(self.card(at: at, for: length))
                    }
                    // Sometimes they touch, or share a moment.
                    at += Bool.random(using: &random) ? length : length + Double.random(in: 0...4, using: &random)
                }
                if round % 3 == 0 { project.trimStart = 3.21; project.trimEnd = 55.5 }
            }
            let pieces = pieces(project)
            // Subtitles as another program would write them for the finished video.
            let length = pieces.reduce(0) { $0 + $1.compositionDuration }
            var cues: [VideoCaptionSegment] = []
            var time = 0.2
            while time < length - 3 {
                let end = time + Double.random(in: 0.4...4, using: &random)
                cues.append(caption((time * 1000).rounded() / 1000, (end * 1000).rounded() / 1000, "caption \(cues.count)"))
                time = Bool.random(using: &random) ? end : end + Double.random(in: 0.01...2, using: &random)
            }
            let first = VideoOutputClock.recorded(cues, in: pieces)
            let written = VideoOutputClock.captions(first.captions, in: pieces)
            // Everything that isn't under an insert is on screen when it should be.
            for cue in cues {
                let parts = written.filter { $0.text == cue.text }
                let seen = visible(cue.startTime, cue.endTime, in: pieces)
                XCTAssertEqual(parts.isEmpty, seen.isEmpty, "round \(round), \(cue)")
                // Parts too short to read are left out.
                let expected = seen.filter { $0[1] - $0[0] >= 0.3 }
                guard !expected.isEmpty else { continue }
                XCTAssertEqual(parts.count, expected.count, "round \(round), \(cue) \(parts)")
                for (part, wanted) in zip(parts, expected) {
                    XCTAssertEqual(part.startTime, wanted[0], accuracy: 0.0021, "round \(round), \(cue)")
                    XCTAssertEqual(part.endTime, wanted[1], accuracy: 0.0021, "round \(round), \(cue)")
                }
            }
            let second = VideoOutputClock.recorded(written, in: pieces)
            XCTAssertEqual(second.hidden, 0)
            let again = VideoOutputClock.captions(second.captions, in: pieces)
            XCTAssertEqual(again.map(\.text), written.map(\.text), "round \(round)")
            for (a, b) in zip(again, written) {
                XCTAssertEqual(a.startTime, b.startTime, accuracy: 0.0021, "round \(round)")
                XCTAssertEqual(a.endTime, b.endTime, accuracy: 0.0021, "round \(round)")
            }
        }
    }

    /// The parts of a stretch of the video that no insert covers.
    private func visible(_ start: Double, _ end: Double, in pieces: [VideoSpeeds.Piece]) -> [[Double]] {
        var parts: [[Double]] = []
        var cursor = 0.0
        for piece in pieces {
            let range = [max(start, cursor), min(end, cursor + piece.compositionDuration)]
            cursor += piece.compositionDuration
            guard piece.kind != .insert, range[1] - range[0] > 0.001 else { continue }
            if let last = parts.last, range[0] - last[1] < 0.001 { parts[parts.count - 1][1] = range[1] } else { parts.append(range) }
        }
        return parts
    }

    /// One caption over an insert is two in the file, and one again after
    /// reading it back. Two that say the same stay two.
    func testAnInterruptedCaptionComesBackWhole() {
        let pieces = pieces(everything())
        let written = VideoOutputClock.captions([caption(14.5, 17.5, "Here we go")], in: pieces)
        XCTAssertEqual(times(written), [[13.5, 15], [20, 21.5]])
        XCTAssertEqual(times(VideoOutputClock.recorded(written, in: pieces).captions), [[14.5, 17.5]])
        let twice = VideoOutputClock.recorded([caption(1, 2, "No."), caption(2, 3, "No.")], in: pieces).captions
        XCTAssertEqual(times(twice), [[1, 2], [2, 3]], "nothing plays between them")
        let gap = VideoOutputClock.recorded([caption(13.5, 14.5, "No."), caption(20, 21.5, "No.")], in: pieces).captions
        XCTAssertEqual(gap.count, 2, "the recording goes on between them")
    }

    /// Someone speaks over a frozen frame: three captions at one moment of the
    /// recording, each on screen at its own time.
    func testCaptionsWithinAFreeze() throws {
        let pieces = pieces(everything())
        let spoken = [caption(8, 9, "one"), caption(9.2, 10, "two"), caption(10, 11, "three")]
        let recorded = VideoOutputClock.recorded(spoken, in: pieces)
        XCTAssertEqual(recorded.captions.map { [$0.startTime, $0.endTime] }, [[10, 10], [10, 10], [10, 10]])
        XCTAssertEqual(times(VideoOutputClock.captions(recorded.captions.reversed(), in: pieces)), [[8, 9], [9.2, 10], [10, 11]])
        // They survive the project file.
        let project = everything()
        project.captions = recorded.captions
        let reopened = try XCTUnwrap(project.copy())
        XCTAssertEqual(times(VideoOutputClock.captions(reopened.captions, in: pieces)), [[8, 9], [9.2, 10], [10, 11]])
        for (read, written) in zip(reopened.captions, recorded.captions) {
            XCTAssertEqual([read.start, read.end], [written.start, written.end])
            XCTAssertEqual(read.words[0].start.held, written.words[0].start.held, accuracy: 0.001)
        }
        // Without the freeze there is no time for them.
        project.freezes = []
        XCTAssertTrue(VideoOutputClock.captions(recorded.captions, in: self.pieces(project)).isEmpty)
    }

    func testMomentsAndTimesAreInverse() {
        let project = everything()
        let clock = CaptionClock(entries: VideoSoundPlacement.timeMap(of: pieces(project)))
        for step in 0..<960 {
            let time = Double(step) / 40 + 0.0031
            let underInsert = time > 15 && time < 20
            XCTAssertEqual(clock.time(of: clock.moment(at: time, .start), .start), underInsert ? 20 : time, accuracy: 0.001, "start at \(time)")
            XCTAssertEqual(clock.time(of: clock.moment(at: time, .end), .end), underInsert ? 15 : time, accuracy: 0.001, "end at \(time)")
        }
    }

    // MARK: On screen

    private func opacity(_ caption: VideoCaptionSegment, at time: Double, in project: VideoProject) -> CGFloat {
        let clock = CaptionClock(entries: VideoSoundPlacement.timeMap(of: pieces(project)))
        let source = VideoTimelineMapping(entries: clock.entries).sourceTime(at: time)
        return clock.active(at: time, source: source, in: [caption])?.opacity ?? 0
    }

    func testACaptionOverAFreezeIsSeenAllAlong() {
        let project = everything()
        // Its start is the frozen frame, or lies just before it.
        for start in [10.0, 9.95] {
            let caption = caption(start, 11)
            let from = start == 10 ? 8.0 : 7.95
            XCTAssertEqual(opacity(caption, at: from + 0.06, in: project), 0.5, accuracy: 0.01)
            for time in [8.2, 9.5, 10.99, 11, 11.01, 11.1, 11.8] {
                XCTAssertEqual(opacity(caption, at: time, in: project), 1, "from \(start), at \(time)")
            }
            XCTAssertEqual(opacity(caption, at: 11.94, in: project), 0.5, accuracy: 0.01)
            XCTAssertEqual(opacity(caption, at: 12, in: project), 0)
        }
        // One that is over right after it doesn't fade before it.
        XCTAssertEqual(opacity(caption(9, 10.05), at: 10.5, in: project), 1)
    }

    /// Captions from before keep their look to the last frame, odd as it is
    /// where one starts on a frozen frame.
    func testCaptionsOfOlderProjectsFadeAsBefore() throws {
        let json = #"{"startTime": 10, "endTime": 11, "text": "old"}"#
        let old = try JSONDecoder().decode(VideoCaptionSegment.self, from: Data(json.utf8))
        XCTAssertNil(old.startHeld)
        let project = everything()
        XCTAssertEqual(opacity(old, at: 9, in: project), 0)
        XCTAssertEqual(opacity(old, at: 11.06, in: project), 0.5, accuracy: 0.001)
        // Nor does opening and saving change them.
        let stored = try JSONDecoder().decode([String: AnyValue].self, from: JSONEncoder().encode(old))
        XCTAssertEqual(Set(stored.keys), ["id", "startTime", "endTime", "text"])
    }

    private struct AnyValue: Decodable { init(from decoder: Decoder) throws {} }

    /// Cutting into a caption, or trimming the video to where it is on screen.
    func testAtTheEdgesOfTheEdit() {
        let project = everything()
        project.trimStart = 1; project.trimEnd = 19
        XCTAssertEqual(opacity(caption(0, 3), at: 0, in: project), 1, "it was there before the video starts")
        XCTAssertEqual(opacity(caption(1, 3), at: 0.06, in: project), 0.5, accuracy: 0.01)
        XCTAssertEqual(opacity(caption(18, 20), at: 22.99, in: project), 1, "and stays when it ends")
        // 13-15 is seen from the cut on, at 12 of this video.
        XCTAssertEqual(opacity(caption(13, 15), at: 12.06, in: project), 0.5, accuracy: 0.01)
    }

    func testTheWordBeingSaidWithinAFreeze() throws {
        let pieces = pieces(everything())
        let spoken = VideoCaptionSegment(startTime: 8.5, endTime: 12, text: "stop right here", words: [
            VideoCaptionWord(range: NSRange(location: 0, length: 4), start: 8.5, end: 9),
            VideoCaptionWord(range: NSRange(location: 5, length: 5), start: 10, end: 10.8),
            VideoCaptionWord(range: NSRange(location: 11, length: 4), start: 11.2, end: 11.8)])
        let recorded = try XCTUnwrap(VideoOutputClock.recorded([spoken], in: pieces).captions.first)
        let clock = CaptionClock(entries: VideoSoundPlacement.timeMap(of: pieces))
        func said(at time: Double) -> Int? {
            let source = VideoTimelineMapping(entries: clock.entries).sourceTime(at: time)
            return clock.active(at: time, source: source, in: [recorded]).flatMap { CaptionWords.lit(at: $0.moment, in: $0.caption.words) }
        }
        XCTAssertEqual([8.4, 8.6, 9.2, 9.5, 10.1, 10.79, 10.99, 11.19, 11.3, 11.9].map(said), [nil, 0, 0, nil, 1, 1, 1, 1, 2, 2])
        // Without times of its own, a caption in a freeze shares the freeze.
        let plain = try XCTUnwrap(VideoOutputClock.recorded([caption(8, 11, "one two three")], in: pieces).captions.first)
        XCTAssertEqual(plain.words.map { [$0.start.held, $0.end.held].map { ($0 * 100).rounded() / 100 } }, [[0, 1], [1, 2], [2, 3]])
    }
}
