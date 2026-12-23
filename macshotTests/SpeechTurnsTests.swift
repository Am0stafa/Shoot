import XCTest

/// Two sounds of one recording, as one conversation.
final class SpeechTurnsTests: XCTestCase {
    private typealias Word = CaptionTimeline.Word

    /// What is said in each turn, with "+" before what comes from the Mac.
    private func turns(_ microphone: [Word], _ mac: [Word]) -> [String] {
        // Only the words of the Mac are taken for its own.
        let played = Set(mac.map(\.text)).subtracting(microphone.map(\.text))
        return SpeechTurns.turns(of: [microphone, mac]).map { turn in
            (turn.contains { played.contains($0.text) } ? "+" : "") + turn.map(\.text).joined(separator: " ")
        }
    }

    // MARK: A call

    func testACallIsCaptionedInTurns() {
        // The answers come a tenth of a second after the questions.
        let me = Word.spoken("How are you?", from: 0) + Word.spoken("Good, thanks. Can we start?", from: 3) + Word.spoken("Great.", from: 5.9)
        let other = Word.spoken("Fine, and you?", from: 1.3) + Word.spoken("Sure.", from: 5.1)
        let turns = SpeechTurns.turns(of: [me, other])
        XCTAssertEqual(turns.map { $0.map(\.text).joined(separator: " ") }, ["How are you?", "Fine, and you?", "Good, thanks. Can we start?", "Sure.", "Great."])
        XCTAssertEqual(turns.flatMap { $0 }.map(\.start), (me + other).map(\.start).sorted(), "nobody's words move")
    }

    /// "Right." while the other one goes on: nothing of the story gets lost.
    func testWordsSaidAtTheSameTimeComeRightAfter() {
        let story = Word.spoken("and then we took the train to the coast", from: 0, each: 0.25)
        let turns = SpeechTurns.turns(of: [[Word(text: "Right.", start: 0.8, end: 1.2)], story])
        XCTAssertEqual(turns.map { $0.map(\.text).joined(separator: " ") }, ["and then we took", "Right.", "the train to the coast"])
        XCTAssertEqual(turns[0][3].end, 0.8, accuracy: 0.001, "cut short")
        XCTAssertEqual(turns[2][0].start, 1.2, accuracy: 0.001, "a moment late")
        XCTAssertEqual(turns[2][1].start, 1.25, accuracy: 0.001, "and in time again")
        XCTAssertEqual(turns[2].map(\.start), turns[2].map(\.start).sorted())
    }

    func testWhoTalksForLongOverTheOtherGoesFirst() {
        let me = Word.spoken("I think that we should wait until everybody is here.", from: 2)
        let other = Word.spoken("Well now let me tell you what the others said about it yesterday evening at the meeting.", from: 1.25)
        XCTAssertEqual(turns(me, other), ["+Well now", "I think that we should wait until everybody is here.", "+it yesterday evening at the meeting."])
    }

    func testAShortPauseTakesNoSentenceApart() {
        let me = Word.spoken("So we went to", from: 0) + Word.spoken("the station.", from: 2.2) + Word.spoken("It was closed.", from: 3.6)
        // In the pause within the sentence, and in the one after it.
        XCTAssertEqual(turns(me, [Word(text: "Mhm.", start: 1.7, end: 2)]), ["So we went to the station. It was closed."])
        XCTAssertEqual(turns(me, [Word(text: "Yes.", start: 3.1, end: 3.5)]), ["So we went to the station.", "+Yes.", "It was closed."])
    }

    // MARK: A microphone next to a loudspeaker

    /// It hears everything a moment later, gets a word wrong and misses another.
    func testLoudspeakerIsThereOnce() {
        for delay in [0.04, 0.25] {
            let mac = Word.spoken("Welcome back to the workshop.", from: 1) + Word.spoken("Today we build a small table.", from: 3.5)
            var heard = mac.map { Word(text: $0.text, start: $0.start + delay, end: $0.end + delay) }
            heard[4].text = "work"
            heard.remove(at: 7)
            let me = Word.spoken("I like this one.", from: 6.4)
            XCTAssertEqual(turns(heard + me, mac), ["+Welcome back to the workshop. Today we build a small table.", "I like this one."], "\(delay)")
            XCTAssertEqual(turns(heard, mac), ["+Welcome back to the workshop. Today we build a small table."], "\(delay)")
        }
    }

    /// Words of a real recognizer. The microphone missed ten words, and it has the
    /// ones around them up to a second too early. "Right," which somebody did say,
    /// goes missing with them.
    func testWordsOfARealRecognizer() {
        func words(_ text: String) -> [Word] {
            text.split(separator: " ").map { $0.split(separator: "|") }.map { Word(text: String($0[0]), start: Double($0[1])!, end: Double($0[2])!) }
        }
        let microphone = words("""
            in|18.27|18.37 Berlin.|18.37|18.77 Right,|19.03|20.39 which|20.39|21.24 would|21.24|21.8 save|21.8|22.16 us|22.16|22.34 a|22.34|22.42 \
            lot|22.42|22.63 of|22.63|22.78 money,|22.78|23.15 because|23.15|23.61 the|23.61|23.81 hotels|23.81|24.17
            """)
        let mac = words("""
            in|18.3|18.42 Berlin,|18.42|18.88 and|19.06|19.24 they|19.24|19.45 said|19.45|19.64 that|19.64|19.82 the|19.82|19.96 trip|19.96|20.15 \
            could|20.15|20.4 be|20.4|20.51 moved|20.51|20.78 to|20.78|20.9 March,|20.9|21.34 which|21.52|21.76 would|21.76|22.01 save|22.01|22.22 \
            us|22.22|22.35 a|22.35|22.41 lot|22.41|22.58 of|22.58|22.7 money|22.7|23 because|23|23.51 the|23.51|23.72 hotels|23.72|24.12
            """)
        XCTAssertEqual(turns(microphone, mac), ["+in Berlin, and they said that the trip could be moved to March, which would save us a lot of money because the hotels"])
    }

    func testTheSameWordSaidByBothIsThereTwice() {
        let me = Word.spoken("Perfect, thank you.", from: 0, each: 0.3) + [Word(text: "Bye.", start: 2, end: 2.3)]
        let other = Word.spoken("Thank you.", from: 1.1, each: 0.3) + [Word(text: "Bye.", start: 2.5, end: 2.9)]
        XCTAssertEqual(SpeechTurns.turns(of: [me, other]).map { $0.map(\.text).joined(separator: " ") }, ["Perfect, thank you.", "Thank you.", "Bye.", "Bye."])
    }

    /// Two people who talk at once say "the" at the same time now and then.
    func testOneWordThatHappensToBeTheSameStays() {
        let me = Word.spoken("Could you open the window behind you please", from: 0)
        let other = Word.spoken("yesterday somebody closed the door", from: 0.1)
        XCTAssertEqual(turns(me, other).first, "Could you open the window behind you please")
    }

    // MARK: Any

    func testOneSoundStaysAsItIs() {
        let words = Word.spoken("Only me. Nobody else.", from: 1)
        for sounds in [[words], [words, []], [[], words]] {
            let turns = SpeechTurns.turns(of: sounds)
            XCTAssertEqual(turns.count, 1)
            XCTAssertEqual(turns[0].map(\.text), words.map(\.text))
            XCTAssertEqual(turns[0].map(\.start), words.map(\.start))
            XCTAssertEqual(turns[0].map(\.end), words.map(\.end))
        }
        XCTAssertEqual(SpeechTurns.turns(of: []).count, 0)
        XCTAssertEqual(SpeechTurns.turns(of: [[], []]).count, 0)
    }

    /// Whatever two people say, one word comes after the other, and the
    /// microphone's are all there.
    func testTurnsNeverOverlap() {
        var seed: UInt64 = 41
        func random(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + (range.upperBound - range.lowerBound) * Double(seed >> 33) / Double(1 << 31)
        }
        for round in 0..<200 {
            let sounds = (0..<3).map { sound -> [Word] in
                var at = random(0...2)
                return (0..<40).map { index in
                    let start = at + (random(0...1) < 0.2 ? random(0...3) : 0), end = start + random(0...0.6)
                    at = end
                    return Word(text: "\(sound)-\(index)" + (random(0...1) < 0.2 ? "." : ""), start: start, end: end)
                }
            }
            let turns = SpeechTurns.turns(of: sounds), all = turns.flatMap { $0 }
            for (word, next) in zip(all, all.dropFirst()) {
                XCTAssertLessThanOrEqual(word.start, word.end, "\(round)")
                XCTAssertLessThanOrEqual(word.start, next.start, "\(round)")
            }
            for (turn, next) in zip(turns, turns.dropFirst()) {
                XCTAssertLessThanOrEqual(turn[turn.count - 1].end, next[0].start, "\(round)")
                XCTAssertNotEqual(turn[0].text.first, next[0].text.first, "\(round)")
            }
            XCTAssertEqual(all.filter { $0.text.hasPrefix("0") }.map(\.text), sounds[0].map(\.text), "\(round)")
            for sound in ["1", "2"] {
                let numbers = all.filter { $0.text.hasPrefix(sound) }.compactMap { Int($0.text.dropFirst(2).filter(\.isNumber)) }
                XCTAssertEqual(numbers, numbers.sorted(), "\(round)")
                XCTAssertGreaterThan(numbers.count, 0, "\(round)")
            }
        }
    }
}
