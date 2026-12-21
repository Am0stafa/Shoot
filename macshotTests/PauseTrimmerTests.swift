import XCTest

final class PauseTrimmerTests: XCTestCase {

    private func w(_ text: String, _ start: Double, _ end: Double) -> CaptionTimeline.Word {
        CaptionTimeline.Word(text: text, start: start, end: end)
    }

    private func rounded(_ cuts: [(Double, Double)]) -> [[Double]] {
        cuts.map { [($0.0 * 100).rounded() / 100, ($0.1 * 100).rounded() / 100] }
    }

    func testLongPauseIsCutWithPadding() {
        let words = [w("Hello", 0, 0.5), w("there", 0.6, 1.0), w("friend", 3.0, 3.5)]
        let cuts = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 3.5)
        XCTAssertEqual(rounded(cuts), [[1.15, 2.85]])
    }

    func testShortPausesStay() {
        let words = [w("one", 0, 0.4), w("two", 0.8, 1.2), w("three", 1.5, 2.0)]
        XCTAssertTrue(PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 2.0).isEmpty)
    }

    func testFillerInShortGapIsCut() {
        let words = [w("So", 0, 0.3), w("um,", 0.35, 0.6), w("anyway", 0.7, 1.2)]
        let cuts = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 1.2)
        XCTAssertEqual(rounded(cuts), [[0.35, 0.65]])
    }

    func testLeadingAndTrailingSilenceAreCut() {
        let words = [w("Hi", 2.0, 2.4), w("all", 2.5, 2.9)]
        let cuts = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 6)
        XCTAssertEqual(rounded(cuts), [[0, 1.85], [3.05, 6]])
    }

    func testRespectsTrimRange() {
        let words = [w("a", 1, 1.2), w("b", 5, 5.2)]
        let cuts = PauseTrimmer.cutRanges(words: words, trimStart: 1, trimEnd: 5.2)
        XCTAssertEqual(rounded(cuts), [[1.35, 4.85]])
        XCTAssertTrue(cuts.allSatisfy { $0.0 >= 1 && $0.1 <= 5.2 })
    }

    func testNothingIsCutWithoutRealSpeech() {
        XCTAssertTrue(PauseTrimmer.cutRanges(words: [], trimStart: 0, trimEnd: 30).isEmpty)
        XCTAssertTrue(PauseTrimmer.cutRanges(words: [w("um", 3, 3.4), w("Uh.", 8, 8.3)], trimStart: 0, trimEnd: 30).isEmpty)
    }

    func testFillerDetectionIgnoresCaseAndPunctuation() {
        XCTAssertTrue(PauseTrimmer.isFiller("Um,"))
        XCTAssertTrue(PauseTrimmer.isFiller("uh."))
        XCTAssertFalse(PauseTrimmer.isFiller("umbrella"))
        XCTAssertFalse(PauseTrimmer.isFiller("like"))
    }

    func testAutomaticFlagSurvivesRoundTripAndOldFilesDecode() throws {
        let cut = VideoCutSegment(startTime: 1, endTime: 2, isAutomatic: true)
        let copy = try JSONDecoder().decode(VideoCutSegment.self, from: JSONEncoder().encode(cut))
        XCTAssertTrue(copy.isAutomatic)
        let old = try JSONDecoder().decode(VideoCutSegment.self, from: Data(#"{"startTime":1,"endTime":2}"#.utf8))
        XCTAssertFalse(old.isAutomatic)
    }

    // MARK: Hesitations per language

    func testEnglishHesitationsApplyToEnglishTranscriptsOnly() {
        // "um" is the Portuguese article "a"; "er" is German "he" and Danish "is".
        XCTAssertTrue(PauseTrimmer.isFiller("um", fillers: PauseTrimmer.fillers(forLanguage: "en-US")))
        XCTAssertFalse(PauseTrimmer.isFiller("um", fillers: PauseTrimmer.fillers(forLanguage: "pt-BR")))
        XCTAssertFalse(PauseTrimmer.isFiller("er", fillers: PauseTrimmer.fillers(forLanguage: "de_DE")))
        XCTAssertFalse(PauseTrimmer.isFiller("er", fillers: PauseTrimmer.fillers(forLanguage: "da")))
        XCTAssertFalse(PauseTrimmer.isFiller("um", fillers: PauseTrimmer.fillers(forLanguage: nil)))
    }

    func testLocalHesitationsAreRecognized() {
        XCTAssertTrue(PauseTrimmer.isFiller("Äh,", fillers: PauseTrimmer.fillers(forLanguage: "de-DE")))
        XCTAssertTrue(PauseTrimmer.isFiller("euh…", fillers: PauseTrimmer.fillers(forLanguage: "fr-CA")))
        XCTAssertTrue(PauseTrimmer.isFiller("э-э", fillers: PauseTrimmer.fillers(forLanguage: "ru")))
        XCTAssertTrue(PauseTrimmer.isFiller("呃，", fillers: PauseTrimmer.fillers(forLanguage: "zh-Hans_CN")))
        XCTAssertTrue(PauseTrimmer.isFiller("eh", fillers: PauseTrimmer.fillers(forLanguage: "no")), "Norwegian alias")
        XCTAssertTrue(PauseTrimmer.isFiller("hmm", fillers: PauseTrimmer.fillers(forLanguage: "xx")), "neutral hums")
    }

    func testTheInformalYesIsNeverAHesitation() {
        // 嗯 / 어 / ừ, ờ / อืม / உம் are how people say "yeah" in Chinese, Korean,
        // Vietnamese, Thai and Tamil: "嗯，我们点这里" must keep its agreement.
        let yes = [("zh-Hans", "嗯，"), ("zh-Hant", "嗯"), ("ko-KR", "어"), ("vi-VN", "ừm"), ("vi", "ờ,"),
                   ("th-TH", "อืม"), ("ta-IN", "உம்")]
        for (language, word) in yes {
            XCTAssertFalse(PauseTrimmer.isFiller(word, fillers: PauseTrimmer.fillers(forLanguage: language)),
                           "\(word) in \(language)")
        }
        // Their pure hesitations still go.
        XCTAssertTrue(PauseTrimmer.isFiller("음", fillers: PauseTrimmer.fillers(forLanguage: "ko")))
        XCTAssertTrue(PauseTrimmer.isFiller("ờm", fillers: PauseTrimmer.fillers(forLanguage: "vi")))
        XCTAssertTrue(PauseTrimmer.isFiller("เอ่อ", fillers: PauseTrimmer.fillers(forLanguage: "th")))
        let words = [w("嗯", 0, 0.2), w("我们", 0.5, 0.8), w("点", 0.85, 1.0), w("这里", 1.05, 1.4)]
        XCTAssertTrue(PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 1.4,
                                             fillers: PauseTrimmer.fillers(forLanguage: "zh-Hans")).isEmpty)
    }

    func testThePortugueseArticleIsNeverCutAsAHesitation() {
        // "Eu tenho … um … carro": with English fillers "um" (here "a") would go.
        let words = [w("Eu", 0, 0.3), w("tenho", 0.35, 0.7), w("um", 1.0, 1.15), w("carro", 1.45, 1.9)]
        let portuguese = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 1.9,
                                                fillers: PauseTrimmer.fillers(forLanguage: "pt-PT"))
        XCTAssertTrue(portuguese.isEmpty)
        let english = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 1.9)
        XCTAssertTrue(english.contains { $0.0 <= 1.0 && $0.1 >= 1.15 }, "the English list would remove the word")
    }

    // MARK: On-screen activity

    private let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 800, height: 600),
                                                pixelSize: CGSize(width: 1600, height: 1200), frameRate: 60,
                                                cursorHiddenInVideo: true, overlaysInTelemetry: true)

    /// Pointer moves from 2.0 s to 2.5 s, a click at 4.0–4.1 s, a key at 6.0 s.
    private var demo: CursorRecording {
        var events: [CursorTelemetry.Event] = [.start(time: 100), .move(time: 100, x: 0.2, y: 0.2)]
        for step in 0...10 {
            events.append(.move(time: 102 + Double(step) * 0.05, x: 0.2 + Float(step) * 0.02, y: 0.2))
        }
        events += [.button(time: 104, button: .left, down: true, x: 0.4, y: 0.2),
                   .button(time: 104.1, button: .left, down: false, x: 0.4, y: 0.2),
                   .key(time: 106, down: true, keyCode: 0, modifiers: 0, characters: "a"),
                   .key(time: 106.05, down: false, keyCode: 0, modifiers: 0, characters: "a")]
        return CursorRecording(header: header, events: events)
    }

    func testActivityCoversMovementClicksAndKeysWithLeadAndTail() {
        let activity = PauseTrimmer.activityRanges(in: demo)
        let lead = PauseTrimmer.activityLead, tail = PauseTrimmer.activityTail
        XCTAssertEqual(rounded(activity), rounded([(2.0 - lead, 2.5 + tail), (4.0 - lead, 4.1 + tail),
                                                    (6.0 - lead, 6.0 + tail)]))
    }

    func testARestingHandIsNotActivity() {
        var events: [CursorTelemetry.Event] = [.start(time: 0), .move(time: 0, x: 0.5, y: 0.5)]
        // About 3 points of jitter in total: a hand resting on the mouse.
        for step in 1...4 { events.append(.move(time: Double(step) * 0.1, x: 0.5 + Float(step % 2) * 0.001, y: 0.5)) }
        XCTAssertTrue(PauseTrimmer.activityRanges(in: CursorRecording(header: header, events: events)).isEmpty)
    }

    func testMovementOutsideTheRecordedAreaIsNotActivity() {
        // A long sweep entirely on another display.
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for step in 0...10 { events.append(.move(time: 3 + Double(step) * 0.05, x: 1.5 + Float(step) * 0.05, y: 0.5)) }
        XCTAssertTrue(PauseTrimmer.activityRanges(in: CursorRecording(header: header, events: events)).isEmpty)
        // Leaving the area is visible, though.
        events.insert(.move(time: 2.9, x: 0.9, y: 0.5), at: 1)
        XCTAssertEqual(PauseTrimmer.activityRanges(in: CursorRecording(header: header, events: events)).count, 1)
    }

    func testCutsKeepTheIdlePartsAroundActivity() {
        let activity = [(1.7, 3.1), (3.7, 4.7), (5.7, 6.6)]
        let cuts = [(1.0, 3.0),   // activity starts inside: keep 1.0-1.7
                    (3.8, 4.5),   // entirely during a click: dropped
                    (5.0, 5.9),   // keep 5.0-5.7
                    (6.5, 6.8),   // 6.6-6.8 is too short to bother: dropped
                    (8.0, 9.0)]   // untouched
        let result = PauseTrimmer.excluding(activity, from: cuts)
        XCTAssertEqual(rounded(result.cuts), [[1.0, 1.7], [5.0, 5.7], [8.0, 9.0]])
        XCTAssertEqual(result.kept, 2)
    }

    func testAPauseAroundAnActionLosesOnlyItsIdleEnds() {
        let result = PauseTrimmer.excluding([(3.0, 4.0)], from: [(1.0, 6.0)])
        XCTAssertEqual(rounded(result.cuts), [[1.0, 3.0], [4.0, 6.0]])
        XCTAssertEqual(result.kept, 0)
    }

    /// The narrator stops at 9.45 s, clicks Run at 10.0 s and rests the
    /// pointer while the build log scrolls until 15.7 s; the next word comes
    /// at 16.0 s. The click alone protected only 9.7–10.7 s, so 5 s of build
    /// output was cut: the viewer saw the click, then the finished log.
    func testWhatAClickSetsOffStaysUntilTheScreenSettles() {
        let words = [w("build", 9.0, 9.45), w("done", 16.0, 16.4)]
        let planned = PauseTrimmer.cutRanges(words: words, trimStart: 9.0, trimEnd: 16.4)
        XCTAssertEqual(rounded(planned), [[9.6, 15.85]])
        let click = [(10.0 - PauseTrimmer.activityLead, 10.1 + PauseTrimmer.activityTail)]
        // The log scrolls: a new frame every 0.2 s, 10.2 s to 15.6 s.
        let log = PauseTrimmer.ranges(around: (51...78).map { Double($0) / 5 })
        let result = PauseTrimmer.excluding(click + log, from: planned)
        XCTAssertTrue(result.cuts.isEmpty, "the whole wait is visible: \(result.cuts)")
        XCTAssertEqual(result.kept, 1)
        // Once the log stops at 13 s, the still screen until the next word goes.
        let shortLog = PauseTrimmer.ranges(around: (51...65).map { Double($0) / 5 })
        XCTAssertEqual(rounded(PauseTrimmer.excluding(click + shortLog, from: planned).cuts), [[13.6, 15.85]])
    }

    func testAChunkTheRecognizerGaveUpOnIsNotSilence() {
        XCTAssertEqual(VideoCaptionTranscriber.chunkFailure(forErrorCode: 1110), .noSpeech)
        XCTAssertEqual(VideoCaptionTranscriber.chunkFailure(forErrorCode: 203), .unrecognized)
        XCTAssertNil(VideoCaptionTranscriber.chunkFailure(forErrorCode: 1101))
        // Words end at 49 s, the 50–100 s chunk failed with "Retry", words
        // resume at 101 s: its narration must not go as one 50-second pause.
        let words = [w("before", 48.5, 49.0), w("after", 101.0, 101.5)]
        let planned = PauseTrimmer.cutRanges(words: words, trimStart: 48.5, trimEnd: 101.5)
        let result = PauseTrimmer.excluding([(50, 100)], from: planned)
        XCTAssertEqual(rounded(result.cuts), [[49.15, 50], [100, 100.85]])
    }

    func testScreenChangesAreWidenedLikeActivityAndMerged() {
        let lead = PauseTrimmer.activityLead, tail = PauseTrimmer.activityTail
        XCTAssertEqual(rounded(PauseTrimmer.ranges(around: [5.0, 2.0, 2.4, .nan])),
                       rounded([(2.0 - lead, 2.4 + tail), (5.0 - lead, 5.0 + tail)]))
    }

    /// Slow typing shows as a change every key or two: the still moments
    /// between two changes close together are part of what is going on.
    func testScreenChangesCloseTogetherAreOneStretch() {
        let lead = PauseTrimmer.activityLead, tail = PauseTrimmer.activityTail
        // Changes this far apart leave exactly `changeBridge` between their ranges.
        let apart = PauseTrimmer.changeBridge + lead + tail
        XCTAssertEqual(rounded(PauseTrimmer.ranges(around: [2.0, 2.0 + apart - 0.05])),
                       rounded([(2.0 - lead, 2.0 + apart - 0.05 + tail)]))
        XCTAssertEqual(PauseTrimmer.ranges(around: [2.0, 2.0 + apart + 0.05]).count, 2, "a real pause between them goes")
        // A joined stretch is joined on to the next one as well.
        XCTAssertEqual(PauseTrimmer.ranges(around: (0...5).map { Double($0) * 2 }).count, 1)
    }

    func testTextsZoomsAndFreezeFramesAreLeftWhole() {
        // A title over the silent opening, a zoom, and a freeze at 12 s.
        let edits = PauseTrimmer.editRanges(texts: [(0, 3)], zooms: [(20, 23.5)], freezes: [12])
        let planned = [(0.0, 2.35), (11.35, 13.35), (19.0, 25.0), (30.0, 31.0)]
        let result = PauseTrimmer.excluding(edits, from: planned)
        XCTAssertEqual(rounded(result.cuts), [[11.35, 11.7], [12.6, 13.35], [19.0, 20.0], [23.5, 25.0], [30.0, 31.0]]
            .filter { $0[1] - $0[0] >= PauseTrimmer.minSplitCut })
        XCTAssertFalse(result.cuts.contains { $0.0 < 12 && $0.1 > 12 }, "the freeze must still play")
        XCTAssertFalse(result.cuts.contains { $0.0 < 3 }, "the title keeps its full three seconds")
        XCTAssertEqual(result.kept, 1)
    }

    func testPlannedCutsNeverOverlapActivity() {
        // Deterministic pseudo-random layouts.
        var seed: UInt64 = 0x5EED
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        for _ in 0..<200 {
            let activity = (0..<Int(next() * 6)).map { _ -> (Double, Double) in
                let start = next() * 60
                return (start, start + 0.1 + next() * 3)
            }
            let cuts = PauseTrimmer.merged((0..<Int(next() * 8)).map { _ -> (Double, Double) in
                let start = next() * 60
                return (start, start + 0.1 + next() * 5)
            })
            let result = PauseTrimmer.excluding(activity, from: cuts)
            for cut in result.cuts {
                XCTAssertFalse(activity.contains { $0.0 < cut.1 - 1e-9 && $0.1 > cut.0 + 1e-9 },
                               "\(cut) overlaps \(activity)")
                XCTAssertTrue(cuts.contains { $0.0 <= cut.0 && $0.1 >= cut.1 }, "\(cut) is not inside a planned cut")
            }
        }
    }

    func testMergedJoinsOverlappingAndTouchingRanges() {
        XCTAssertEqual(rounded(PauseTrimmer.merged([(5, 6), (1, 2), (2, 3), (2.5, 4), (7, 7)])), [[1, 4], [5, 6]])
    }
}
