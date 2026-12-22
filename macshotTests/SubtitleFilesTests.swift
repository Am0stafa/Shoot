import XCTest

/// What real subtitle files hold beyond the plain cases of
/// `CaptionImportTests`, and the files Studio writes.
@MainActor
final class SubtitleFilesTests: XCTestCase {

    // MARK: Reading

    func testCommentsAndStylesAreNotCues() {
        let vtt = """
        WEBVTT - Talk
        Kind: captions
        Language: en

        NOTE
        00:00:01.000 --> 00:00:02.000
        Taken out

        STYLE
        ::cue(v) { content: "-->" }

        REGION
        id:fred
        00:00:01.000 --> 00:00:02.000

        intro
        00:03.000 --> 00:04.000 line:90% position:50%
        Stays

        NOTE the end
        """
        XCTAssertEqual(CaptionImport.parse(vtt), [CaptionCue(start: 3, end: 4, text: "Stays")])
        XCTAssertEqual(CaptionImport.parse("00:00:01,000 --> 00:00:02,000\nNOTED: this is text").map(\.text), ["NOTED: this is text"])
    }

    /// Without empty lines between them, the next cue's number stands under
    /// this one's text.
    func testNumbersBetweenCuesAreNotText() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nFirst\n2\n00:00:02,000 --> 00:00:03,000\n1984\n3\n00:00:03,000 --> 00:00:04,000\n7"
        XCTAssertEqual(CaptionImport.parse(srt).map(\.text), ["First", "1984", "7"])
        XCTAssertEqual(CaptionImport.parse("00:01.000 --> 00:02.000\n42\n00:02.000 --> 00:03.000\n43").map(\.text), ["42", "43"])
    }

    func testMarkupGoesAndTextThatLooksLikeItStays() {
        func text(_ line: String) -> String? { CaptionImport.parse("00:01.000 --> 00:02.000\n" + line).first?.text }
        XCTAssertEqual(text(##"{\an8}<font color="#ffffff">Save &amp; close</font> &lt;file&gt;"##), "Save & close <file>")
        XCTAssertEqual(text("<v.loud Mary>Hi</v> <c.yellow>there</c>, <00:00:01.500><i>you</I>"), "Hi there, you")
        XCTAssertEqual(text("One<br>Two<br />Three"), "One\nTwo\nThree")
        for line in ["If a < b and b > c, I <3 it", "List<String> and Map<K, V>", "File --> Save", "{ return 1 }", "AT&T, R&D"] {
            XCTAssertEqual(text(line), line)
        }
    }

    func testAMalformedCueCostsOnlyItself() {
        let bad = ["00:00:0x,000 --> 00:00:02,000", "00:00:03,000 -->", "00:99:00,000 --> 01:00:00,000", "00:00:75,000 --> 00:00:80,000",
                   "nan:nan:nan --> inf:inf:inf", "-00:00:05,000 --> 00:00:06,000", "0x1:00 --> 0x2:00", "5 --> 6", "::: --> :::",
                   "99999999999999999999:00:00,000 --> 99999999999999999999:00:01,000", "00:00:02,000 --> 00:00:02,000",
                   "00:00:01,000 --> 00:00:02,000 --> 00:00:03,000"]
        for separator in ["\n\n", "\n"] {
            let file = (["1\n00:00:01,000 --> 00:00:02,000\nFirst"] + bad.map { "2\n\($0)\nBad" } + ["9\n00:00:08,000 --> 00:00:09,000\nLast"])
                .joined(separator: separator)
            let cues = CaptionImport.parse(file)
            XCTAssertTrue(cues.contains(CaptionCue(start: 8, end: 9, text: "Last")))
            XCTAssertEqual(cues.first?.start, 1)
            XCTAssertEqual(cues.first?.text.hasPrefix("First"), true)
            XCTAssertEqual(cues.count, 2, "\(cues)")
        }
    }

    func testFilesOfWindowsPrograms() throws {
        let file = "1\r\n00:00:01,000 --> 00:00:02,500\r\nDéjà vu – naïve café “ok”\r\nzwei Zeilen: Grüße\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\nÇa va très bien, merci\r\n"
        let expected = CaptionImport.parse(file)
        XCTAssertEqual(expected.map(\.text), ["Déjà vu – naïve café “ok”\nzwei Zeilen: Grüße", "Ça va très bien, merci"])
        for (encoding, mark) in [(String.Encoding.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF]), (.utf8, [0xEF, 0xBB, 0xBF]),
                                 (.utf16LittleEndian, []), (.utf16BigEndian, []), (.utf8, []), (.windowsCP1252, [])] as [(String.Encoding, [UInt8])] {
            let data = Data(mark) + (try XCTUnwrap(file.data(using: encoding)))
            XCTAssertEqual(CaptionImport.parse(data: data), expected, "\(encoding), \(mark.count) bytes of a mark")
        }
        let russian = "1\r\n00:00:01,000 --> 00:00:02,500\r\nПривет, как дела? Сегодня мы посмотрим, как это работает.\r\n"
        XCTAssertEqual(CaptionImport.parse(data: try XCTUnwrap(russian.data(using: .windowsCP1251))), CaptionImport.parse(russian))
    }

    /// YouTube writes a space for an empty first line.
    func testAnEmptyFirstLine() {
        XCTAssertEqual(CaptionImport.parse("WEBVTT\n\n00:00:00.160 --> 00:00:02.389 align:start\n \nso<00:00:00.480><c> today</c>\n\n").map(\.text), ["so today"])
        XCTAssertEqual(CaptionImport.parse("1\n00:00:01,000 --> 00:00:02,000\n\n2\n00:00:03,000 --> 00:00:04,000\nReal").map(\.text), ["Real"])
    }

    func testReadingFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("captions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("talk.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHi\n".utf8).write(to: file)
        XCTAssertEqual(try CaptionImport.read(file).map(\.text), ["Hi"])
        try Data("Dear diary".utf8).write(to: file)
        XCTAssertThrowsError(try CaptionImport.read(file)) { XCTAssertEqual($0 as? CaptionImport.Failure, .noCues) }
        try Data(count: CaptionImport.largestFile + 1).write(to: file)
        XCTAssertThrowsError(try CaptionImport.read(file)) { XCTAssertEqual($0 as? CaptionImport.Failure, .tooLarge) }
        XCTAssertThrowsError(try CaptionImport.read(folder.appendingPathComponent("gone.srt")))
    }

    // MARK: Captions of a file

    func testOverlappingCues() {
        let captions = CaptionImport.captions(from: [
            CaptionCue(start: 1, end: 5, text: "- Hi"), CaptionCue(start: 1, end: 5.5, text: "- Hello"),
            CaptionCue(start: 5, end: 9, text: "A sign"), CaptionCue(start: 7, end: 8, text: "Speech"),
            CaptionCue(start: 8, end: 9, text: "Twice"), CaptionCue(start: 8, end: 9, text: "Twice"),
        ])
        XCTAssertEqual(captions.map(\.text), ["- Hi\n- Hello", "A sign", "Speech", "Twice"])
        XCTAssertEqual(captions.map(\.startTime), [1, 5, 7, 8])
        XCTAssertEqual(captions.map(\.endTime), [5, 7, 8, 9])
    }

    private func edited() -> VideoProject {
        let project = VideoProject(sourceDuration: 20, look: VideoLook())
        project.cuts = [VideoCutSegment(startTime: 4, endTime: 6)]
        project.speeds = [VideoSpeedSegment(startTime: 8, endTime: 12, speedFactor: 2)]
        return project
    }

    func testAFileIsTimedForTheEditOrForTheRecording() {
        let cues = [CaptionCue(start: 5, end: 7, text: "a"), CaptionCue(start: 15.5, end: 30, text: "b"), CaptionCue(start: 25, end: 26, text: "c")]
        let project = edited()
        let forEdit = VideoEditorWindowController.captions(from: cues, timedForRecording: false, in: project)
        XCTAssertEqual(forEdit.captions.map(\.text), ["a", "b"], "the video is 16 s long")
        XCTAssertEqual(forEdit.captions[0].startTime, 7, accuracy: 0.001)
        XCTAssertEqual(forEdit.captions[0].endTime, 10, accuracy: 0.001)
        XCTAssertEqual(forEdit.captions[1].startTime, 19.5, accuracy: 0.001)
        XCTAssertEqual(forEdit.captions[1].endTime, 20, accuracy: 0.001)
        XCTAssertEqual(forEdit.hidden, 1)
        let forRecording = VideoEditorWindowController.captions(from: cues, timedForRecording: true, in: project)
        XCTAssertEqual(forRecording.captions.map(\.startTime), [5, 15.5])
        XCTAssertEqual(forRecording.captions.map(\.endTime), [7, 20])
        XCTAssertEqual(forRecording.hidden, 1)
    }

    func testOnlyAnEditThatMovesMomentsAsksWhichVideo() {
        let project = VideoProject(sourceDuration: 20, look: VideoLook())
        XCTAssertFalse(VideoEditorWindowController.changesTiming(project))
        project.trimEnd = 12
        XCTAssertFalse(VideoEditorWindowController.changesTiming(project))
        project.trimStart = 2
        XCTAssertTrue(VideoEditorWindowController.changesTiming(project))
        XCTAssertTrue(VideoEditorWindowController.changesTiming(edited()))
    }

    // MARK: Writing

    private func caption(_ start: Double, _ end: Double, _ text: String) -> VideoCaptionSegment {
        VideoCaptionSegment(startTime: start, endTime: end, text: text)
    }

    func testTheThreeFormats() {
        let captions = [caption(3661.5, 3663.25, "R&D: a < b\n\n--> c"), caption(0.5, 1.5, "Hello there."), caption(1.5, 1.5, "never"),
                        caption(1.6, 2.5, " \n "), caption(2, 3, "How are you?"), caption(5, 6, "- Fine\n- Me too")]
        XCTAssertEqual(SubtitleFormat.srt.file(of: captions), """
            1
            00:00:00,500 --> 00:00:01,500
            Hello there.

            2
            00:00:02,000 --> 00:00:03,000
            How are you?

            3
            00:00:05,000 --> 00:00:06,000
            - Fine
            - Me too

            4
            01:01:01,500 --> 01:01:03,250
            R&D: a < b
            --> c

            """)
        XCTAssertEqual(SubtitleFormat.vtt.file(of: captions), """
            WEBVTT

            00:00:00.500 --> 00:00:01.500
            Hello there.

            00:00:02.000 --> 00:00:03.000
            How are you?

            00:00:05.000 --> 00:00:06.000
            - Fine
            - Me too

            01:01:01.500 --> 01:01:03.250
            R&amp;D: a &lt; b
            --&gt; c

            """)
        XCTAssertEqual(SubtitleFormat.text.file(of: captions), "Hello there. How are you?\n\n- Fine\n- Me too\n\nR&D: a < b --> c\n")
        XCTAssertEqual(SubtitleFormat.text.file(of: []), "")
        XCTAssertEqual(SubtitleFormat.text.file(of: [caption(0, 1, "今日は"), caption(1, 2, "いい天気")]), "今日はいい天気\n")
    }

    /// An insert interrupts a caption: the video shows it twice, its text is
    /// written once.
    func testATextHoldsEachCaptionOnce() {
        let project = edited()
        var card = VideoInsertSegment.Card()
        card.title = "card"
        project.inserts = [VideoInsertSegment(kind: .card, atTime: 2, duration: 3, card: card)]
        project.captions = [caption(1, 3, "Before and after"), caption(3, 4, "the card")]
        let pieces = VideoRenderPlanner.pieces(project: project, from: 0, to: 20)
        let shown = VideoOutputClock.captions(project.captions, in: pieces)
        XCTAssertEqual(shown.map(\.text), ["Before and after", "Before and after", "the card"])
        XCTAssertEqual(SubtitleFormat.text.file(of: shown), "Before and after the card\n")
    }

    /// Both formats say when a caption is seen: read in again they give the
    /// captions of the project back.
    func testWrittenFilesReadBack() {
        let project = edited()
        project.freezes = [VideoFreezeSegment(atTime: 14, holdDuration: 2)]
        project.trimStart = 1
        project.captions = [caption(1.2, 3.5, "One & two"), caption(6.5, 9, "over <three>"), caption(9, 13, "four --> five"), caption(13.5, 19, "six\nseven")]
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        let shown = VideoOutputClock.captions(project.captions, in: pieces)
        for format in [SubtitleFormat.srt, .vtt] {
            let back = VideoEditorWindowController.captions(from: CaptionImport.parse(format.file(of: shown)), timedForRecording: false, in: project)
            XCTAssertEqual(back.hidden, 0)
            XCTAssertEqual(back.captions.map(\.text), project.captions.map(\.text), format.rawValue)
            for (read, original) in zip(back.captions, project.captions) {
                XCTAssertEqual(read.startTime, original.startTime, accuracy: 0.0021)
                XCTAssertEqual(read.endTime, original.endTime, accuracy: 0.0021)
            }
        }
    }
}
