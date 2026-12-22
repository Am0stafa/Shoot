import XCTest

/// What a recognizer says, as words.
final class SpeechHearingTests: XCTestCase {
    private typealias Run = SpeechHearing.Run

    private func words(_ runs: [(String, ClosedRange<Double>?)], over range: ClosedRange<Double> = 0...10) -> [String] {
        SpeechHearing.words(of: runs.map { Run(text: $0.0, time: $0.1) }, over: range).map { String(format: "%@ %.2f-%.2f", $0.text, $0.start, $0.end) }
    }

    func testRunsAreWords() {
        XCTAssertEqual(words([("Welcome", 0.24...0.78), (" to", 0.78...0.9), (" Paris.", 0.9...1.3)]),
                       ["Welcome 0.24-0.78", "to 0.78-0.90", "Paris. 0.90-1.30"])
        // Spaces can also be runs of their own.
        XCTAssertEqual(words([("Click", 1...1.2), (" ", nil), ("here", 1.3...1.5)]), ["Click 1.00-1.20", "here 1.30-1.50"])
        XCTAssertEqual(words([]), [])
        XCTAssertEqual(words([(" ", 1...2)]), [])
    }

    func testSignsBelongToTheWordTheyAreWrittenOnTo() {
        XCTAssertEqual(words([("Stop", 1...1.4), (".", 1.4...3), (" Now", 3...3.2)]), ["Stop. 1.00-1.40", "Now 3.00-3.20"])
        XCTAssertEqual(words([("50", 1...1.4), ("%", 1.4...1.8)]), ["50% 1.00-1.40"])
        XCTAssertEqual(words([("(", 1...1), ("yes", 1...1.4), (")", nil)]), ["(yes) 1.00-1.40"])
        // Letters written on to letters are the rest of the word.
        XCTAssertEqual(words([("some", 1...1.2), ("thing", 1.2...1.5)]), ["something 1.00-1.50"])
        XCTAssertEqual(words([("don", 1...1.2), ("’", nil), ("t", 1.2...1.3)]), ["don’t 1.00-1.30"])
    }

    func testScriptsWithoutSpacesKeepTheirWordsApart() {
        XCTAssertEqual(words([("東京", 0...0.4), ("に", 0.4...0.5), ("行く", 0.5...0.9), ("。", 0.9...1.2)]),
                       ["東京 0.00-0.40", "に 0.40-0.50", "行く。 0.50-0.90"])
        XCTAssertEqual(words([("iPhone", 0...0.4), ("を", 0.4...0.5)]), ["iPhone 0.00-0.40", "を 0.40-0.50"])
    }

    func testRunOfSeveralWordsSharesItsTime() {
        // By letters: 3, 4 and 1.
        XCTAssertEqual(words([("New York a", 2...2.8)]), ["New 2.00-2.30", "York 2.30-2.70", "a 2.70-2.80"])
        // Without a time it comes right after the one before.
        XCTAssertEqual(words([("One", 1...1.3), (" two", nil)], over: 1...2), ["One 1.00-1.30", "two 1.30-1.30"])
        XCTAssertEqual(words([("One", nil)], over: 1...2), ["One 1.00-1.00"])
    }

    func testWordsOfAGuessStayTogether() {
        // Its only time reaches to where the sound was read. By letters: 5, 2 and 4.
        XCTAssertEqual(words([(" Click in here", 2...40)]), ["Click 2.00-2.55", "in 2.55-2.76", "here 2.76-3.20"])
        // One word can take its time.
        XCTAssertEqual(words([("So", 2...4)]), ["So 2.00-4.00"])
    }

    func testGuessesAreReplacedAndFinalWordsStay() {
        var hearing = SpeechHearing()
        func say(_ text: String, _ range: ClosedRange<Double>, isFinal: Bool = false) -> String {
            hearing.add([Run(text: text, time: range)], over: range, isFinal: isFinal)
            return hearing.words.map(\.text).joined(separator: " ")
        }
        XCTAssertEqual(say("Well", 0...0.4), "Well")
        XCTAssertEqual(say("Welcome too", 0...0.9), "Welcome too")
        XCTAssertEqual(say("Welcome to", 0...1), "Welcome to")
        XCTAssertEqual(say("the show", 1...1.6), "Welcome to the show")
        XCTAssertEqual(say("Welcome to", 0...1, isFinal: true), "Welcome to the show")
        XCTAssertEqual(say("the shore.", 1...1.7, isFinal: true), "Welcome to the shore.")
        // A guess that turns out to be nothing.
        XCTAssertEqual(say("Um", 2...2.2), "Welcome to the shore. Um")
        XCTAssertEqual(say("", 2...2.2), "Welcome to the shore.")
        XCTAssertEqual(say("Um", 2...2.2), "Welcome to the shore. Um")
        XCTAssertEqual(say("", 2...3, isFinal: true), "Welcome to the shore.")
    }
}
