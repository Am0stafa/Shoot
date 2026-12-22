import CoreMedia
import XCTest

/// Where clips, pictures and cards between recorded moments play. Preview,
/// exports, durations, captions and size estimates all walk these pieces, so
/// a mistake here puts something in the wrong place everywhere.
@MainActor
final class VideoInsertPlacementTests: XCTestCase {

    private func project(duration: Double = 10, _ change: (VideoProject) -> Void = { _ in }) -> VideoProject {
        let project = VideoProject(sourceDuration: duration, look: VideoLook())
        change(project)
        return project
    }

    private func card(_ title: String, at time: Double, for seconds: Double = 2) -> VideoInsertSegment {
        var card = VideoInsertSegment.Card()
        card.title = title
        return VideoInsertSegment(kind: .card, atTime: time, duration: seconds, card: card)
    }

    /// The edit in words: "0-4", "0-4@2x", "hold 4 1s", "A 2s over 3.9999".
    private func timeline(_ project: VideoProject, wholeSource: Bool = false) -> [String] {
        let pieces = VideoRenderPlanner.pieces(project: project, from: wholeSource ? 0 : project.trimStart,
                                               to: wholeSource ? project.sourceDuration : project.trimEnd)
        func number(_ value: Double) -> String { String(format: "%g", (value * 10_000).rounded() / 10_000) }
        return pieces.map { piece in
            switch piece.kind {
            case .normal: return "\(number(piece.srcStart))-\(number(piece.srcEnd))"
            case .speed: return "\(number(piece.srcStart))-\(number(piece.srcEnd))@\(number(piece.factor))x"
            case .freeze: return "hold \(number(piece.srcStart)) \(number(piece.compositionDuration))s"
            case .insert:
                let title = project.inserts.first { $0.id == piece.insertID }?.card.title ?? "?"
                return "\(title) \(number(piece.compositionDuration))s over \(piece.heldTime.map(number) ?? "nothing")"
            }
        }
    }

    // MARK: Between recorded moments

    func testAnInsertSplitsTheRecordingWhereItPlays() {
        let project = project { $0.inserts = [self.card("A", at: 4)] }
        XCTAssertEqual(timeline(project), ["0-4", "A 2s over 4", "4-10"])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 12, accuracy: 1e-9)
    }

    func testInsertsAtOneMomentPlayInTheOrderTheyWereAdded() {
        let project = project { $0.inserts = [self.card("B", at: 7), self.card("A", at: 4), self.card("C", at: 4.0002), self.card("D", at: 3.9998)] }
        // C and D are the same moment as A: a playhead time that went through
        // the output clock and back is a little off.
        XCTAssertEqual(timeline(project).filter { !$0.contains("-") }.map { $0.prefix(1) }, ["A", "C", "D", "B"])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 18, accuracy: 1e-9)
        for piece in VideoRenderPlanner.pieces(project: project, from: 0, to: 10) where !piece.holdsSource {
            XCTAssertGreaterThan(piece.sourceDuration, 1, "no sliver of recording flashes between them")
        }
    }

    func testAFreezeAtTheSameMomentComesFirst() {
        let project = project {
            $0.inserts = [self.card("A", at: 4)]
            $0.freezes = [VideoFreezeSegment(atTime: 4, holdDuration: 1)]
        }
        XCTAssertEqual(timeline(project), ["0-4", "hold 4 1s", "A 2s over 4", "4-10"])
    }

    func testAnInsertInsideASpedUpStretchKeepsItsSpeedOnBothSides() {
        let project = project {
            $0.inserts = [self.card("A", at: 5)]
            $0.speeds = [VideoSpeedSegment(startTime: 4, endTime: 8, speedFactor: 2)]
        }
        XCTAssertEqual(timeline(project), ["0-4", "4-5@2x", "A 2s over 5", "5-8@2x", "8-10"])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 4 + 2 + 2 + 2, accuracy: 1e-9)
    }

    // MARK: Around cuts

    /// An insert inside a cut, or on either of its edges, plays at the seam.
    /// It starts on the last frame before the cut and ends on the first after
    /// it: the footage at its own moment was cut away.
    func testAnInsertTouchingACutPlaysAtItsSeam() {
        for moment in [3.0, 4.5, 6.0] {
            let project = project {
                $0.inserts = [self.card("A", at: moment)]
                $0.cuts = [VideoCutSegment(startTime: 3, endTime: 6)]
            }
            XCTAssertEqual(timeline(project), ["0-3", "A 1s over 2.9999", "A 1s over 6", "6-10"], "at \(moment)")
            XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 9, accuracy: 1e-9)
        }
    }

    func testSeveralInsertsAtASeamKeepTheirTimesInOrder() {
        let project = project {
            $0.inserts = [self.card("late", at: 6), self.card("early", at: 3), self.card("middle", at: 4)]
            $0.cuts = [VideoCutSegment(startTime: 3, endTime: 6)]
        }
        XCTAssertEqual(timeline(project), ["0-3", "early 2s over 2.9999", "middle 2s over 2.9999", "late 1s over 2.9999", "late 1s over 6", "6-10"])
    }

    /// A freeze after the cut belongs to the far side; the insert at the cut's
    /// edge still comes after a freeze of its own moment.
    func testAFreezeWhereACutEndsStaysWithItsMoment() {
        let project = project {
            $0.inserts = [self.card("A", at: 4)]
            $0.cuts = [VideoCutSegment(startTime: 3, endTime: 6)]
            $0.freezes = [VideoFreezeSegment(atTime: 6, holdDuration: 1)]
        }
        XCTAssertEqual(timeline(project), ["0-3", "A 1s over 2.9999", "A 1s over 6", "hold 6 1s", "6-10"])
        project.inserts[0].atTime = 6
        XCTAssertEqual(timeline(project), ["0-3", "hold 6 1s", "A 2s over 6", "6-10"])
    }

    func testACutThatReachesATrimEdgeLeavesInsertsWithoutTheOtherSide() {
        let project = project {
            $0.inserts = [self.card("A", at: 1)]
            $0.cuts = [VideoCutSegment(startTime: 0, endTime: 3)]
        }
        XCTAssertEqual(timeline(project), ["A 2s over 3", "3-10"])
        project.cuts = [VideoCutSegment(startTime: 7, endTime: 10)]
        project.inserts[0].atTime = 9
        XCTAssertEqual(timeline(project), ["0-7", "A 2s over 6.9999"])
    }

    // MARK: Intros and outros

    func testIntroPlaysFirstAndOutroLast() {
        let project = project {
            $0.trimStart = 2
            $0.trimEnd = 8
            $0.inserts = [self.card("outro", at: 8), self.card("intro", at: 2), self.card("credits", at: 8), self.card("logo", at: 2)]
            // Freezes at the very edges of the trim don't get in front.
            $0.freezes = [VideoFreezeSegment(atTime: 2, holdDuration: 1)]
        }
        XCTAssertEqual(timeline(project), ["intro 2s over 2", "logo 2s over 2", "hold 2 1s", "2-8", "outro 2s over 7.9999", "credits 2s over 7.9999"])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 15, accuracy: 1e-9)
    }

    /// The preview also builds the footage around the trim, but plays the
    /// same edit.
    func testThePreviewPlacesIntroAndOutroAtTheTrim() {
        let project = project {
            $0.trimStart = 2
            $0.trimEnd = 8
            $0.inserts = [self.card("intro", at: 2), self.card("outro", at: 8), self.card("A", at: 5)]
        }
        XCTAssertEqual(timeline(project, wholeSource: true),
                       ["0-2", "intro 2s over 2", "2-5", "A 2s over 5", "5-8", "outro 2s over 7.9999", "8-10"])
        XCTAssertEqual(timeline(project), ["intro 2s over 2", "2-5", "A 2s over 5", "5-8", "outro 2s over 7.9999"])
    }

    func testInsertsOutsideTheTrimAreNotPlayed() {
        let project = project {
            $0.trimStart = 2
            $0.trimEnd = 8
            $0.inserts = [self.card("before", at: 1), self.card("after", at: 9)]
        }
        XCTAssertEqual(timeline(project), ["2-8"])
        XCTAssertEqual(timeline(project, wholeSource: true), ["0-10"], "nor shown in the preview, where nothing would explain them")
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 6, accuracy: 1e-9)
    }

    func testAnEditOfNothingButInserts() {
        let project = project {
            $0.cuts = [VideoCutSegment(startTime: 0, endTime: 10)]
            $0.inserts = [self.card("A", at: 0), self.card("B", at: 10)]
        }
        XCTAssertEqual(timeline(project), ["A 2s over nothing", "B 2s over nothing"])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 4, accuracy: 1e-9)
    }

    func testAnInsertWithoutAFileOrLengthIsLeftOut() {
        let project = project {
            $0.inserts = [VideoInsertSegment(kind: .clip, atTime: 4, duration: 2), self.card("A", at: .nan), self.card("B", at: 4, for: .infinity)]
        }
        XCTAssertEqual(timeline(project), ["0-10"])
    }

    // MARK: Trim edges

    func testInsertsOnATrimEdgeAreFoundByItsMoment() {
        let project = project {
            $0.trimStart = 2
            $0.inserts = [self.card("intro", at: 2.0004), self.card("A", at: 2.5), self.card("outro", at: 10)]
        }
        XCTAssertEqual(VideoInsertPlan.inserts(at: 2, in: project), [project.inserts[0].id])
        XCTAssertEqual(VideoInsertPlan.inserts(at: 10, in: project), [project.inserts[2].id])
        XCTAssertEqual(VideoInsertPlan.inserts(at: 5, in: project), [])
    }

    // MARK: The output clock

    func testOutputTimesCountInsertsBehindThePlayhead() {
        let project = project { $0.inserts = [self.card("intro", at: 0, for: 3), self.card("A", at: 4), self.card("outro", at: 10)] }
        let pieces = VideoRenderPlanner.pieces(project: project, from: 0, to: 10)
        for (source, output) in [(0.0, 0.0), (0.01, 3.01), (4, 7), (4.01, 9.01), (10, 15)] {
            XCTAssertEqual(VideoOutputClock.time(forSource: source, in: pieces), output, accuracy: 1e-9, "source \(source)")
        }
    }

    func testCaptionsMoveWithInsertsAndHideUnderThem() {
        let project = project {
            $0.inserts = [self.card("intro", at: 0, for: 3), self.card("A", at: 4)]
            $0.cuts = [VideoCutSegment(startTime: 6, endTime: 7)]
            $0.freezes = [VideoFreezeSegment(atTime: 9, holdDuration: 1)]
        }
        let pieces = VideoRenderPlanner.pieces(project: project, from: 0, to: 10)
        func shown(_ start: Double, _ end: Double) -> [[Double]] {
            VideoOutputClock.captions([VideoCaptionSegment(startTime: start, endTime: end, text: "x")], in: pieces)
                .map { [$0.startTime, $0.endTime].map { ($0 * 1000).rounded() / 1000 } }
        }
        XCTAssertEqual(shown(1, 2), [[4, 5]], "after the intro")
        XCTAssertEqual(shown(3, 5), [[6, 7], [9, 10]], "off screen while A plays")
        XCTAssertEqual(shown(4, 5), [[9, 10]], "starts after an insert at its own moment")
        XCTAssertEqual(shown(3, 4), [[6, 7]], "and ends before it")
        XCTAssertEqual(shown(3.9, 5), [[9, 10]], "no flash of a tenth of a second before it")
        XCTAssertEqual(shown(5, 8), [[10, 12]], "a cut inside a caption closes up")
        XCTAssertEqual(shown(6.2, 6.8), [], "cut out")
        XCTAssertEqual(shown(8.5, 9.5), [[12.5, 14.5]], "a freeze keeps it up")
    }

    // MARK: Size estimates

    /// Medium and Low spend what the footage needs. A clip filmed with a
    /// camera needs far more than a screen that hardly changes, and its sound
    /// is one more in the mix.
    func testJoinedClipsCountInTheSizeEstimate() {
        let hd = CGSize(width: 1920, height: 1080)
        func clip(at time: Double, for seconds: Double, bitrate: Double, size: CGSize, sound: Bool = true) -> VideoInsertSegment {
            VideoInsertSegment(kind: .clip, atTime: time, duration: seconds, fileName: "a.mov", displayName: "a.mov", mediaDuration: seconds,
                               mediaSize: size, hasAudio: sound, mediaBitrate: bitrate)
        }
        let recording = VideoExportEncodingPlan.Source(size: hd, averageBitrate: 1_000_000, codec: kCMVideoCodecType_H264,
                                                       nominalFPS: 30, minimumFrameDuration: 1.0 / 30)
        func joined(_ inserts: VideoInsertSegment..., trimEnd: Double = 10) -> (source: VideoExportEncodingPlan.Source, sounds: Int) {
            let project = project { $0.inserts = inserts; $0.trimEnd = trimEnd }
            let pieces = VideoRenderPlanner.pieces(project: project, from: 0, to: trimEnd)
            return (recording.joined(with: inserts, playing: pieces), VideoEditorExporter.insertSoundCount(project, pieces: pieces))
        }
        let filmed = joined(clip(at: 4, for: 9, bitrate: 9_000_000, size: hd), card("A", at: 2, for: 1))
        XCTAssertEqual(filmed.source.averageBitrate, (1_000_000 * 11 + 9_000_000 * 9) / 20, accuracy: 1, "a card costs as little as a still screen")
        XCTAssertEqual(filmed.source.codec, kCMVideoCodecType_H264)
        XCTAssertEqual(filmed.sounds, 1)
        let large = joined(clip(at: 4, for: 10, bitrate: 8_000_000, size: CGSize(width: 3840, height: 2160), sound: false))
        XCTAssertEqual(large.source.averageBitrate, (1_000_000 + 8_000_000 * pow(0.25, 0.75)) / 2, accuracy: 1, "drawn at half its size")
        XCTAssertEqual(large.sounds, 0)
        let hevc = joined(clip(at: 4, for: 1, bitrate: 0, size: hd))
        XCTAssertNil(hevc.source.codec, "nothing to compare with")
        let plan = VideoExportEncodingPlan.make(source: hevc.source, scale: 1, quality: .medium, sourceDuration: 11, outputDuration: 11)
        XCTAssertEqual(plan?.supportsSizeEstimate, false, "so no size is promised")
        XCTAssertGreaterThan(plan?.videoBitrate ?? 0, 2_000_000, "and the clip isn't starved")
        let outside = joined(clip(at: 9, for: 5, bitrate: 9_000_000, size: hd), trimEnd: 8)
        XCTAssertEqual(outside.source.averageBitrate, 1_000_000, "not played, not counted")
        XCTAssertEqual(outside.sounds, 0)
    }
}
