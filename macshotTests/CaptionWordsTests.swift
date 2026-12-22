import XCTest

/// The words of captions: where they stand in the text, when they are said, and
/// what editing does to them.
final class CaptionWordsTests: XCTestCase {

    private func words(_ text: String) -> [String] {
        CaptionWords.ranges(in: text).map { (text as NSString).substring(with: $0) }
    }

    /// "word start-end" for each word.
    private func timed(_ caption: VideoCaptionSegment) -> [String] {
        caption.words.map { word in
            func number(_ value: Double) -> String { String(format: "%g", (value * 1000).rounded() / 1000) }
            return "\((caption.text as NSString).substring(with: word.range)) \(number(word.start.source))-\(number(word.end.source))"
        }
    }

    /// A caption whose words take the given seconds, one after the other, with
    /// a dash for a pause.
    private func caption(_ words: [(String, Double)], from start: Double = 10) -> VideoCaptionSegment {
        var text = "", time = start
        var timed: [VideoCaptionWord] = []
        for (word, seconds) in words {
            defer { time += seconds }
            guard word != "-" else { continue }
            if !text.isEmpty { text += " " }
            timed.append(VideoCaptionWord(range: NSRange(location: text.utf16.count, length: word.utf16.count), start: time, end: time + seconds))
            text += word
        }
        return VideoCaptionSegment(startTime: start, endTime: time, text: text, words: timed)
    }

    // MARK: Words of a text

    func testWordsKeepTheirPunctuation() {
        XCTAssertEqual(words("Hello there, it's 50% done."), ["Hello", "there,", "it's", "50%", "done."])
        XCTAssertEqual(words("  two\nlines\u{2028}and\tmore "), ["two", "lines", "and", "more"])
        XCTAssertEqual(words("well – you 🎉 know …"), ["well", "you", "know"], "signs on their own aren't said")
        XCTAssertEqual(words("e\u{301}te\u{301} 👩‍👩‍👧x «Привет» مرحبا، 안녕하세요."), ["e\u{301}te\u{301}", "👩‍👩‍👧x", "«Привет»", "مرحبا،", "안녕하세요."])
        XCTAssertEqual(words(""), [])
        XCTAssertEqual(words(" \n "), [])
    }

    /// Scripts without spaces have words all the same, and nothing is lost.
    func testWordsOfScriptsWithoutSpaces() {
        for text in ["今日は東京に行きます。", "我们今天去北京。", "สวัสดีครับผมชื่อสมชาย", "「はい」と言った。"] {
            let found = words(text)
            XCTAssertGreaterThan(found.count, 1, text)
            XCTAssertEqual(found.joined(), text, "every character belongs to a word")
        }
        XCTAssertEqual(words("iPhoneを買う。").joined(), "iPhoneを買う。")
        XCTAssertFalse(CaptionWords.needsSpace(between: "今日は", and: "東京"))
        XCTAssertFalse(CaptionWords.needsSpace(between: "行きます。", and: "はい"))
        XCTAssertTrue(CaptionWords.needsSpace(between: "Hello", and: "there"))
        XCTAssertTrue(CaptionWords.needsSpace(between: "안녕", and: "하세요"))
    }

    // MARK: The word being said

    func testAWordIsLitFromWhenItIsSaidUntilTheNextOne() {
        // One 0.3 s, a pause of 0.2, two 0.5, a pause of 1, three 0.4.
        let words = caption([("one", 0.3), ("-", 0.2), ("two", 0.5), ("-", 1), ("three", 0.4), ("-", 1)]).words
        func lit(_ time: Double) -> Int? { CaptionWords.lit(at: CaptionMoment(source: time), in: words) }
        XCTAssertNil(lit(9.999), "nothing before the first word")
        XCTAssertEqual([10, 10.29, 10.4, 10.499].map(lit), [0, 0, 0, 0], "a short pause doesn't make it flicker")
        XCTAssertEqual([10.5, 10.99, 11.3].map(lit), [1, 1, 1])
        XCTAssertEqual([11.36, 11.99].map(lit), [nil, nil], "but it goes out when nobody speaks for a while")
        XCTAssertEqual([12, 12.7].map(lit), [2, 2])
        XCTAssertNil(lit(12.8))
        XCTAssertNil(CaptionWords.lit(at: CaptionMoment(source: 1), in: []))
    }

    func testWithoutTimesWordsShareTheCaptionEvenly() {
        let caption = VideoCaptionSegment(startTime: 2, endTime: 6, text: "a longer word – here")
        XCTAssertTrue(caption.words.isEmpty)
        XCTAssertEqual(caption.timedWords.map(\.start.source), [2, 3, 4, 5])
        XCTAssertEqual(caption.timedWords.map(\.end.source), [3, 4, 5, 6])
        XCTAssertEqual([2, 2.99, 3, 5.99].map { CaptionWords.lit(at: CaptionMoment(source: $0), in: caption.timedWords) }, [0, 0, 1, 3])
        XCTAssertEqual(VideoCaptionSegment(startTime: 2, endTime: 6, text: "♪ ♪").timedWords, [])
    }

    // MARK: Storage

    func testWordTimesSurviveTheProjectFile() throws {
        var caption = caption([("Größe", 0.3), ("-", 0.217), ("👍🏽okay,", 0.5), ("done.", 1.0 / 3)], from: 1234.56789)
        caption.start.held = 1.25
        caption.end.held = 0.5
        let read = try JSONDecoder().decode(VideoCaptionSegment.self, from: JSONEncoder().encode(caption))
        XCTAssertEqual(read.text, caption.text)
        XCTAssertEqual(read.start, caption.start)
        XCTAssertEqual(read.end, caption.end)
        XCTAssertEqual(read.words.map(\.range), caption.words.map(\.range))
        for (a, b) in zip(read.words, caption.words) {
            XCTAssertEqual(a.start.source, b.start.source, accuracy: 0.000_501)
            XCTAssertEqual(a.end.source, b.end.source, accuracy: 0.000_501)
        }
        // Saved again, nothing moves any more.
        let again = try JSONDecoder().decode(VideoCaptionSegment.self, from: JSONEncoder().encode(read))
        XCTAssertEqual(again, read)
    }

    /// Whatever is wrong with the stored words, the caption stays.
    func testDamagedWordTimesCostOnlyTheTimes() throws {
        func read(_ words: String) throws -> VideoCaptionSegment {
            try JSONDecoder().decode(VideoCaptionSegment.self, from: Data(#"{"startTime":1,"endTime":3,"text":"one two","words":\#(words)}"#.utf8))
        }
        XCTAssertEqual(timed(try read(#""0 3 0 500,4 3 500 900""#)), ["one 1-1.5", "two 1.5-1.9"])
        for damaged in [#""0 3 0""#, #""0 3 0 x""#, #""0 9 0 500""#, #""4 3 0 500,0 3 500 900""#, #""0 3 500 400""#, #""4 3 500 900,4 3 900 999""#,
                        #""0 3 900 950,4 3 500 900""#, #""-1 3 0 500""#, #""0 0 0 500""#, #""99999999999999999999 3 0 5""#, "[0, 3]", "7", "null", #""""#, #""0 3 0 500 1""#] {
            let caption = try read(damaged)
            XCTAssertEqual(caption.text, "one two", damaged)
            XCTAssertEqual(caption.words, [], damaged)
        }
        // Half a character is no word.
        let emoji = try JSONDecoder().decode(VideoCaptionSegment.self, from: Data(#"{"startTime":1,"endTime":3,"text":"👍 a","words":"0 1 0 5"}"#.utf8))
        XCTAssertEqual(emoji.words, [])
    }

    /// An hour of speech doesn't make every undo step slow or large.
    func testAnHourOfWordsStaysSmall() throws {
        let captions = (0..<1100).map { index in
            caption([("Everything", 0.4), ("someone", 0.3), ("says", 0.3), ("in", 0.2), ("an", 0.2), ("hour,", 0.5), ("word", 0.3), ("by", 0.2), ("word.", 0.6)],
                    from: Double(index) * 3.2)
        }
        let data = try JSONEncoder().encode(captions)
        let plain = try JSONEncoder().encode(captions.map { VideoCaptionSegment(startTime: $0.startTime, endTime: $0.endTime, text: $0.text) })
        XCTAssertLessThan(data.count - plain.count, 200_000)
        XCTAssertEqual(try JSONDecoder().decode([VideoCaptionSegment].self, from: data).last?.words.count, 9)
    }

    // MARK: Editing

    private let spoken: [(String, Double)] = [("we", 0.2), ("met", 0.3), ("abdul", 0.4), ("rahman", 0.5), ("-", 0.6), ("at", 0.1), ("noon.", 0.5)]

    func testUnchangedWordsKeepTheirTimes() {
        var caption = caption(spoken)
        XCTAssertEqual(timed(caption), ["we 10-10.2", "met 10.2-10.5", "abdul 10.5-10.9", "rahman 10.9-11.4", "at 12-12.1", "noon. 12.1-12.6"])
        caption.edit("We met Abdelrahman at noon!")
        XCTAssertEqual(timed(caption), ["We 10-10.2", "met 10.2-10.5", "Abdelrahman 10.5-11.4", "at 12-12.1", "noon! 12.1-12.6"])
        caption.edit("We met Abdel Rahman Mostafa at noon!")
        XCTAssertEqual(timed(caption), ["We 10-10.2", "met 10.2-10.5", "Abdel 10.5-10.8", "Rahman 10.8-11.1", "Mostafa 11.1-11.4", "at 12-12.1", "noon! 12.1-12.6"])
        XCTAssertEqual([caption.startTime, caption.endTime], [10, 12.6])
    }

    func testTypedAndRemovedWords() {
        var caption = caption(spoken)
        caption.edit("we met abdul rahman today at noon.")
        XCTAssertEqual(timed(caption)[4], "today 11.4-12", "a new word takes the pause it stands in")
        caption.edit("we met with abdul rahman today at noon.")
        XCTAssertEqual(timed(caption)[2], "with 10.5-10.5", "or no time at all")
        XCTAssertEqual(timed(caption)[1], "met 10.2-10.5")
        XCTAssertEqual(CaptionWords.lit(at: CaptionMoment(source: 10.5), in: caption.words), 3, "and is passed over")
        caption.edit("met at noon.")
        XCTAssertEqual(timed(caption), ["met 10.2-10.5", "at 12-12.1", "noon. 12.1-12.6"])
        caption.edit("So met at noon. Bye")
        XCTAssertEqual(timed(caption), ["So 10-10.2", "met 10.2-10.5", "at 12-12.1", "noon. 12.1-12.6", "Bye 12.6-12.6"])
        caption.edit("MET AT NOON.")
        XCTAssertEqual(timed(caption), ["MET 10.2-10.5", "AT 12-12.1", "NOON. 12.1-12.6"])
        caption.edit("")
        XCTAssertEqual(caption.words, [])
    }

    /// The same word twice: the one that stays is the one that was there.
    func testRepeatedWords() {
        var caption = caption([("no", 1), ("no", 1), ("no", 1), ("yes", 1)])
        caption.edit("no no maybe no yes")
        XCTAssertEqual(timed(caption).last, "yes 13-14")
        XCTAssertEqual(timed(caption).filter { $0.hasPrefix("no") }, ["no 10-11", "no 11-12", "no 12-13"])
        caption.edit("yes")
        XCTAssertEqual(timed(caption), ["yes 13-14"])
        // Nothing to measure stays nothing to measure.
        var plain = VideoCaptionSegment(startTime: 1, endTime: 2, text: "a b")
        plain.edit("a b c")
        XCTAssertEqual(plain.words, [])
        XCTAssertEqual(plain.text, "a b c")
    }

    func testSplittingAtTheCursor() throws {
        let whole = caption(spoken)
        let (first, second) = try XCTUnwrap(whole.split(at: "we met abdul rahman".utf16.count))
        XCTAssertEqual([first.text, second.text], ["we met abdul rahman", "at noon."])
        XCTAssertEqual([first.startTime, first.endTime, second.startTime, second.endTime], [10, 12, 12, 12.6], "the second starts with its first word")
        XCTAssertEqual(timed(first), ["we 10-10.2", "met 10.2-10.5", "abdul 10.5-10.9", "rahman 10.9-11.4"])
        XCTAssertEqual(timed(second), ["at 12-12.1", "noon. 12.1-12.6"])
        XCTAssertEqual(first.id, whole.id)
        XCTAssertNotEqual(second.id, whole.id)

        // In the middle of a word both halves get their share of it.
        let (left, right) = try XCTUnwrap(whole.split(at: "we met ab".utf16.count))
        XCTAssertEqual(timed(left).last, "ab 10.5-10.66")
        XCTAssertEqual(timed(right).first, "dul 10.66-10.9")
        XCTAssertEqual(right.startTime, 10.66, accuracy: 1e-9)

        for place in [0, -1, whole.text.utf16.count, 500] { XCTAssertNil(whole.split(at: place)) }
        XCTAssertNil(VideoCaptionSegment(startTime: 0, endTime: 1, text: "one  ").split(at: 4))
        // Not between the halves of an emoji.
        let family = VideoCaptionSegment(startTime: 0, endTime: 4, text: "a 👩‍👩‍👧 b")
        XCTAssertEqual(try XCTUnwrap(family.split(at: 5)).1.text, "👩‍👩‍👧 b")
    }

    func testSplittingWithoutWordTimes() throws {
        let (first, second) = try XCTUnwrap(VideoCaptionSegment(startTime: 0, endTime: 4, text: "one two three four").split(at: 8))
        XCTAssertEqual([first.endTime, second.startTime, second.endTime], [2, 2, 4])
        XCTAssertEqual([first.words, second.words], [[], []])
        let signs = try XCTUnwrap(VideoCaptionSegment(startTime: 0, endTime: 4, text: "♪ ♪").split(at: 1))
        XCTAssertEqual([signs.0.text, signs.1.text], ["♪", "♪"])
        XCTAssertLessThan(signs.0.startTime, signs.0.endTime)
        XCTAssertLessThan(signs.1.startTime, signs.1.endTime)
    }

    func testJoiningWithTheNextOne() throws {
        let whole = caption(spoken)
        let (first, second) = try XCTUnwrap(whole.split(at: 7))
        XCTAssertEqual(first.joined(with: second), whole, "splitting and joining changes nothing")
        // Only one side has times: the other's words share its own.
        let plain = VideoCaptionSegment(startTime: 14, endTime: 16, text: " See you ")
        let joined = second.joined(with: plain)
        XCTAssertEqual(joined.text, "abdul rahman at noon. See you")
        XCTAssertEqual(timed(joined).suffix(3), ["noon. 12.1-12.6", "See 14-15", "you 15-16"])
        XCTAssertEqual(joined.endTime, 16)
        let japanese = VideoCaptionSegment(startTime: 0, endTime: 1, text: "東京に").joined(with: .init(startTime: 1, endTime: 2, text: "行きます。"))
        XCTAssertEqual(japanese.text, "東京に行きます。")
        XCTAssertEqual(japanese.words.last?.range.upperBound, 8)
    }

    func testMovingTakesTheWordsAlongAndTrimmingDoesNot() {
        var caption = caption([("one", 1), ("two", 1)])
        caption.place(start: 20, end: 22)
        XCTAssertEqual(timed(caption), ["one 20-21", "two 21-22"])
        caption.place(start: 20.5, end: 22)
        caption.place(start: 20.5, end: 23)
        XCTAssertEqual([caption.startTime, caption.endTime], [20.5, 23])
        XCTAssertEqual(timed(caption), ["one 20-21", "two 21-22"])
    }

    // MARK: Find and replace

    func testFindAndReplace() {
        let captions = [caption(spoken), caption([("Abdul", 0.5), ("spoke.", 0.5)], from: 20), caption([("um", 1)], from: 30)]
        let (named, count) = CaptionSearch.replacing("ABDUL", with: "Abdel", in: captions)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(named.map(\.text), ["we met Abdel rahman at noon.", "Abdel spoke.", "um"])
        XCTAssertEqual(timed(named[0])[2], "Abdel 10.5-10.9")
        XCTAssertEqual(named.map(\.id), captions.map(\.id))

        let cleaned = CaptionSearch.replacing("um", with: "", in: captions + [caption([("I", 1), ("um", 1), ("think", 1), ("um", 1)], from: 40)])
        XCTAssertEqual(cleaned.captions.map(\.text), ["we met abdul rahman at noon.", "Abdul spoke.", "I think"], "no double spaces, no empty captions")
        XCTAssertEqual(cleaned.count, 3)
        XCTAssertEqual(CaptionSearch.replacing("", with: "x", in: captions).count, 0)
        // Replacing something by a longer version of itself ends.
        XCTAssertEqual(CaptionSearch.replacing("no", with: "nono", in: [caption([("nono", 1)])]).captions[0].text, "nononono")
    }
}
