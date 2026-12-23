import XCTest

/// Recognized speech becomes captions one can read.
final class CaptionSegmenterTests: XCTestCase {

    /// Words said one after the other, a third of a second each; "(1.2)" is a
    /// pause of that many seconds.
    private func speech(_ text: String, from start: Double = 0, each seconds: Double = 0.33) -> [CaptionTimeline.Word] {
        var time = start
        return text.split(separator: " ").compactMap { part in
            if part.first == "(", let pause = Double(part.dropFirst().dropLast()) { time += pause; return nil }
            defer { time += seconds }
            return CaptionTimeline.Word(text: String(part), start: time, end: time + seconds)
        }
    }

    private func texts(_ text: String, each seconds: Double = 0.33) -> [String] {
        CaptionSegmenter.captions(from: speech(text, each: seconds)).map(\.text)
    }

    func testSentencesAndPausesEndCaptions() {
        XCTAssertEqual(texts("Welcome to the new project view. Click inbox to see what is waiting for you."),
                       ["Welcome to the new project view.", "Click inbox to see what is waiting for you."])
        XCTAssertEqual(texts("When you are ready (1.0) press the big button"), ["When you are ready", "press the big button"])
        XCTAssertEqual(texts("He said \"this is fine.\" Then he left the room?"), ["He said \"this is fine.\"", "Then he left the room?"])
        XCTAssertEqual(texts("Mr. J. Smith arrived at 5 p.m. on a cold day."), ["Mr. J. Smith arrived at 5 p.m. on a cold day."])
    }

    func testLongSentencesBreakWhereTheyBreathe() {
        let sentence = "If you open the settings and scroll down, you will find a switch that turns the whole thing off again."
        let captions = texts(sentence)
        XCTAssertEqual(captions.joined(separator: " "), sentence)
        XCTAssertTrue(captions.contains { $0.hasSuffix("down,") }, "\(captions)")
        for caption in captions {
            XCTAssertLessThanOrEqual(caption.count, 48, caption)
            XCTAssertGreaterThan(caption.split(separator: " ").count, 2, "\(captions)")
        }
    }

    func testNoWordIsLeftAlone() {
        for text in ["This sentence has exactly one word more than fits here.",
                     "And (0.9) that is it. Thanks for watching.",
                     "We talked about this and then we went on and on and on (0.4) forever",
                     "Okay. Let's look at the numbers. Good. They went up."] {
            for caption in texts(text) { XCTAssertGreaterThan(caption.split(separator: " ").count, 1, "\(texts(text))") }
        }
        // Unless it is all there is.
        XCTAssertEqual(texts("Yes. (3) No. (3) Maybe"), ["Yes.", "No.", "Maybe"])
    }

    func testTimesOnScreen() {
        let captions = CaptionSegmenter.captions(from: speech("Short one. (3) This one is followed by the next right away. Here it comes. (0.5) And this is the last of them."), end: 13)
        XCTAssertEqual(captions.map(\.text), ["Short one.", "This one is followed by the next right away.", "Here it comes.", "And this is the last of them."])
        XCTAssertEqual(captions[0].endTime - captions[0].startTime, 1, accuracy: 0.001, "long enough to read")
        XCTAssertEqual(captions[1].endTime, captions[2].startTime, "no flicker between them")
        XCTAssertEqual(captions[2].endTime, captions[3].startTime, "nor in a short pause")
        for caption in captions {
            XCTAssertTrue((1...6).contains(caption.endTime - caption.startTime + 0.0001), "\(caption)")
            XCTAssertLessThanOrEqual(caption.endTime, 13)
        }
        XCTAssertEqual(captions[0].words.map(\.start.source), [0, 0.33])
        XCTAssertEqual(captions[0].words.last?.end.source ?? 0, 0.66, accuracy: 1e-9, "the word times are the spoken ones")
        // Nothing stays past the recording's end.
        XCTAssertEqual(CaptionSegmenter.captions(from: speech("The end."), end: 0.7).last?.endTime, 0.7)
    }

    /// Whatever is said, however fast: every word once, in order, inside the
    /// limits, and never two captions at a time.
    func testAnySpeech() {
        var random = SeededGenerator(seed: 5)
        for round in 0..<200 {
            var time = 0.0
            var words: [CaptionTimeline.Word] = []
            for index in 0..<Int.random(in: 1...120, using: &random) {
                let length = Double.random(in: 0.08...0.9, using: &random)
                let sign = ["", "", "", "", "", ",", ".", "?", ""][Int.random(in: 0..<9, using: &random)]
                words.append(.init(text: "\(String(repeating: "w", count: Int.random(in: 1...12, using: &random)))\(index)\(sign)", start: time, end: time + length))
                time += length + (Int.random(in: 0..<6, using: &random) == 0 ? Double.random(in: 0...4, using: &random) : 0)
            }
            let captions = CaptionSegmenter.captions(from: words.shuffled(using: &random), end: time)
            XCTAssertEqual(captions.map(\.text).joined(separator: " "), words.map(\.text).joined(separator: " "), "round \(round)")
            XCTAssertEqual(captions.flatMap(\.words).map(\.start.source), words.map(\.start), "round \(round)")
            for (index, caption) in captions.enumerated() {
                let count = caption.words.count
                XCTAssertTrue(count == 1 || caption.text.count <= 49, "round \(round): \(caption.text)")
                XCTAssertTrue(count == 1 || caption.endTime - caption.startTime <= 6.0001, "round \(round): \(caption.text)")
                XCTAssertGreaterThan(caption.endTime, caption.startTime)
                if index > 0 { XCTAssertGreaterThanOrEqual(caption.startTime, captions[index - 1].endTime) }
            }
        }
    }

    func testScriptsWithoutSpaces() {
        let words = ["今日", "は", "新しい", "プロジェクト", "画面", "を", "紹介", "します。", "受信箱", "を", "クリック", "して", "ください。"].enumerated().map {
            CaptionTimeline.Word(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.4)
        }
        let captions = CaptionSegmenter.captions(from: words)
        XCTAssertEqual(captions.map(\.text), ["今日は新しいプロジェクト画面を紹介します。", "受信箱をクリックしてください。"])
        XCTAssertEqual(captions[1].words.first?.start.source ?? 0, 3.2, accuracy: 1e-9)
        XCTAssertFalse(captions[0].words.isEmpty)
        // Arabic and Hindi sentence ends count as well.
        XCTAssertEqual(texts("كيف حالك اليوم؟ أنا بخير شكرا"), ["كيف حالك اليوم؟", "أنا بخير شكرا"])
        XCTAssertEqual(texts("यह एक वाक्य है। यह दूसरा है।"), ["यह एक वाक्य है।", "यह दूसरा है।"])
    }

    /// A recognizer's word can be two written ones, which share its time.
    func testWordsThatAreSeveral() {
        let caption = CaptionSegmenter.captions(from: [.init(text: "in", start: 0, end: 0.5), .init(text: " New York ", start: 0.5, end: 1.3)])[0]
        XCTAssertEqual(caption.text, "in New York")
        XCTAssertEqual(caption.words.map { [$0.start.source, $0.end.source].map { ($0 * 100).rounded() / 100 } }, [[0, 0.5], [0.5, 0.8], [0.9, 1.3]])
    }

    func testNothingSaid() {
        XCTAssertEqual(CaptionSegmenter.captions(from: []), [])
        XCTAssertEqual(CaptionSegmenter.captions(from: [.init(text: "  ", start: 0, end: 1), .init(text: "a", start: .nan, end: 1)]), [])
    }

    /// While somebody talks, captions come out as they will in the end.
    func testWordsAsTheyComeIn() {
        var random = SeededGenerator(seed: 8), time = 0.0
        var words: [CaptionTimeline.Word] = []
        for index in 0..<2_000 {
            let length = Double.random(in: 0.12...0.6, using: &random), isLast = index % 13 == 12
            words.append(.init(text: "word\(index)" + (isLast ? "." : index % 13 == 6 ? "," : ""), start: time, end: time + length))
            time += length + (isLast ? Double.random(in: 0.2...1.5, using: &random) : 0)
        }
        let draft = CaptionDraft()
        for count in stride(from: 5, to: words.count, by: 5) {
            // The latest word is a guess that is corrected later.
            let heard = Array(words[..<count]) + [.init(text: "gues", start: words[count].start, end: words[count].end)]
            let captions = draft.captions(of: heard)
            guard count % 100 == 0 else { continue }
            XCTAssertEqual(captions.map(\.text), CaptionSegmenter.captions(from: heard).map(\.text), "after \(count) words")
        }
        let drafted = draft.captions(of: words), whole = CaptionSegmenter.captions(from: words)
        XCTAssertGreaterThan(whole.count, 150)
        XCTAssertEqual(drafted.map(\.text), whole.map(\.text))
        XCTAssertEqual(drafted.map { [$0.startTime, $0.endTime] }, whole.map { [$0.startTime, $0.endTime] })
        XCTAssertEqual(drafted.map(\.words), whole.map(\.words))
        // Something else altogether: another recognizer starts anew.
        XCTAssertEqual(draft.captions(of: [.init(text: "Hello.", start: 0, end: 1)]).map(\.text), ["Hello."])
        XCTAssertEqual(draft.captions(of: []), [])
    }

    /// An hour of speech takes no noticeable time: it is split again whenever
    /// more of it is recognized.
    func testAnHourIsSplitAtOnce() {
        let words = (0..<9000).map { CaptionTimeline.Word(text: $0 % 11 == 10 ? "end." : "word", start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.38) }
        let start = Date()
        XCTAssertGreaterThan(CaptionSegmenter.captions(from: words).count, 500)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
