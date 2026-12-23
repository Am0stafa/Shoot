import XCTest

/// Words are put where the sound says they are said.
final class SpeechAlignerTests: XCTestCase {
    private typealias Word = CaptionTimeline.Word

    /// Levels of a room, with a voice in it at times. Never quite steady, like a
    /// real one.
    private func levels(_ voice: [ClosedRange<Double>], length: Double, room: Float = 0.001, loudness: Float = 0.08) -> [Float] {
        (0..<Int(length * SpeechAligner.rate)).map { index in
            let time = (Double(index) + 0.5) / SpeechAligner.rate, flicker = 1 + 0.25 * Float(sin(Double(index) * 1.7))
            return (voice.contains { $0.contains(time) } ? loudness : room) * flicker
        }
    }

    private func assertEqual(_ found: [ClosedRange<Double>], _ expected: [ClosedRange<Double>], accuracy: Double = 0.03, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(found)", line: line)
        for (a, b) in zip(found, expected) {
            XCTAssertEqual(a.lowerBound, b.lowerBound, accuracy: accuracy, "\(found)", line: line)
            XCTAssertEqual(a.upperBound, b.upperBound, accuracy: accuracy, "\(found)", line: line)
        }
    }

    // MARK: The voice

    func testFindsTheVoiceBetweenSilences() {
        let voice = [1.0...2.0, 2.5...3.2, 7.0...7.4]
        assertEqual(SpeechAligner.voiced(levels(voice, length: 9)), voice)
        // In a louder room, and a voice that is hardly above it.
        assertEqual(SpeechAligner.voiced(levels(voice, length: 9, room: 0.01)), voice)
        assertEqual(SpeechAligner.voiced(levels(voice, length: 9, room: 0.002, loudness: 0.02)), voice)
    }

    func testNobodySpeaksInHissOrSilence() {
        for level: Float in [0, 0.0005, 0.02, 0.3] {
            XCTAssertEqual(SpeechAligner.voiced(levels([], length: 12, room: level)), [], "\(level)")
        }
        XCTAssertEqual(SpeechAligner.voiced([]), [])
        XCTAssertEqual(SpeechAligner.voiced([0.1]), [])
    }

    func testHoleWithinAWordIsNoSilence() {
        // Lips are closed for a moment in "stopped" and "back-up".
        assertEqual(SpeechAligner.voiced(levels([1.0...1.4, 1.46...2.0], length: 4)), [1.0...2.0])
        assertEqual(SpeechAligner.voiced(levels([1.0...1.4, 1.6...2.0], length: 4)), [1.0...1.4, 1.6...2.0])
        // Clicks of a mouse are no voice.
        assertEqual(SpeechAligner.voiced(levels([1.0...1.4, 2.0...2.02, 2.505...2.535], length: 4)), [1.0...1.4])
    }

    // MARK: Real speech

    /// "Welcome to the new project view. Um, this is where you see every project
    /// that your team is working on.", spoken by a synthesized voice: how loud
    /// each hundredth of a second is, what `SpeechTranscriber` heard, and when
    /// the words really start and end.
    private static let levels = Array(
        "EEDDDDDDEDEDCDDDEDFDDEDDCDDDDCDDDDDDLbghkoppqrsttssrsrpplfYSMIjljkoppnmnmmmlgYXuvxusookgcaYcjmpooommnnnmnopoonnnnnlfYT"
        + "OIFVdeihimqststuutsrsrnheaVlvxywnqrpsrpnhZSMJGEDDacXOUTTYhkkmmoppqqnplnklljjiggfedbWTQLFCCEDDDDDDDDDDDDDDDDDDDCEDDDDDD"
        + "DDDDCDDEDDDDDECEDDDDDCDEDEDDDCDEEEDCDDDEDDDDDDDEDEEDCCDDDDDpssttssrropomljkhhhhggfedbZVSNGEDDDDDEDCEDDDDDDDDDDDDDDDDDD"
        + "DDDCDDIegnppqqpomlqsqooooqplqqqolkmoqoppjagknooopqrsssrrqqqnnnmnnoooqsurpopnllprqoonnjjnqkoqqrrrrrrqqqpoppoprqssqjcacf"
        + "ilnopqqqqpomdVRMHIadfhhimrsrususursqnmfcYUqwzyvonqrqqrqponnljheXRLGCDDEEDDDSVPDDCDDEDDEDCDDDDCDDDDDHeenpqsssrqldZTRnvw"
        + "wxunopppooppngbWQMIouvvvqnopqpppqponnonnopqqolkmnpoqngZgklopppqpqsspjbUQMHhmmmjopqoonmnlnmnpoqqsstrusstrqrqonllihhggfe"
        + "dbXTPIFDEDDDDEDDDDDDDCDCDDDEDEDDDDDDDDEDECEDDCCDDDDDEEBEEEDDC").map { letter -> Float in
            let steps = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
            return Float(pow(10, Double(steps.firstIndex(of: letter)!) / 20 - 4))
        }

    private static let spoken: [(text: String, heard: ClosedRange<Double>, said: ClosedRange<Double>)] = [
        ("Welcome", 0.24...0.78, 0.36...0.80), ("to", 0.78...0.90, 0.80...0.91), ("the", 0.90...1.02, 0.91...1.01),
        ("new", 1.02...1.14, 1.01...1.19), ("project", 1.14...1.38, 1.19...1.72), ("view.", 1.38...2.16, 1.72...2.05),
        ("Um,", 2.82...3.48, 2.95...3.26), ("this", 3.48...3.90, 3.61...3.84), ("is", 3.90...4.02, 3.84...3.98),
        ("where", 4.02...4.20, 3.98...4.18), ("you", 4.20...4.38, 4.18...4.35), ("see", 4.38...4.56, 4.35...4.62),
        ("every", 4.56...4.80, 4.62...4.88), ("project", 4.80...5.04, 4.88...5.50), ("that", 5.04...5.82, 5.72...5.96),
        ("your", 5.82...6.12, 5.96...6.07), ("team", 6.12...6.30, 6.07...6.33), ("is", 6.30...6.48, 6.33...6.47),
        ("working", 6.48...6.60, 6.47...6.82), ("on.", 6.60...7.74, 6.82...7.14),
    ]

    func testRealSpeechIsLitWhenItIsSaid() {
        let heard = Self.spoken.map { Word(text: $0.text, start: $0.heard.lowerBound, end: $0.heard.upperBound) }
        let words = SpeechAligner.align(heard, to: SpeechAligner.voiced(Self.levels), hearing: .transcriber)
        XCTAssertEqual(words.map(\.text), heard.map(\.text))
        for (word, said) in zip(words, Self.spoken.map(\.said)) {
            XCTAssertEqual(word.start, said.lowerBound, accuracy: 0.12, word.text)
            // The voice itself fades out: nobody can say to the hundredth when it ends.
            XCTAssertEqual(word.end, said.upperBound, accuracy: 0.15, word.text)
        }
        // After a silence it is exact, and that is where the recognizer is worst.
        for index in [0, 6, 7, 14] {
            XCTAssertEqual(words[index].start, Self.spoken[index].said.lowerBound, accuracy: 0.03, words[index].text)
        }
        XCTAssertGreaterThan(Self.spoken.filter { abs($0.heard.lowerBound - $0.said.lowerBound) > 0.12 }.count, 5)
    }

    // MARK: Placing words

    func testHesitationNobodyWroteDownIsLeftAlone() {
        // "And" · (ah) · "that is it.", all heard too early.
        let heard = [Word(text: "And", start: 0.9, end: 1.3), Word(text: "that", start: 2.2, end: 2.5), Word(text: "is", start: 2.5, end: 2.6),
                     Word(text: "it.", start: 2.6, end: 3.3)]
        let words = SpeechAligner.align(heard, to: [1.0...1.35, 1.75...1.95, 2.45...3.1], hearing: .transcriber)
        XCTAssertEqual(words[0].start, 1, accuracy: 0.001)
        XCTAssertEqual(words[0].end, 1.35, accuracy: 0.001)
        XCTAssertEqual(words[1].start, 2.45, accuracy: 0.001)
        XCTAssertEqual(words[3].end, 3.1, accuracy: 0.001)
    }

    func testWordsStayWhereTheyWereHeardWhenTheSoundSaysNothing() {
        // Music all the way through.
        let heard = (0..<40).map { Word(text: "word", start: 5 + Double($0) * 0.4, end: 5.4 + Double($0) * 0.4) }
        for (word, before) in zip(SpeechAligner.align(heard, to: [0...60], hearing: .transcriber), heard) {
            XCTAssertEqual(word.start, before.start + 0.1, accuracy: 0.1)
        }
        XCTAssertEqual(SpeechAligner.align(heard, to: [], hearing: .transcriber), heard)
        // The only voice is somewhere else.
        for (word, before) in zip(SpeechAligner.align(heard, to: [40...41], hearing: .transcriber), heard) {
            XCTAssertEqual(word.start, before.start, accuracy: 0.2)
        }
        XCTAssertEqual(SpeechAligner.align([], to: [0...1], hearing: .transcriber), [])
    }

    func testKeepsEveryWordAndTheirOrderWhateverComes() {
        var random = SeededGenerator(seed: 5)
        for round in 0..<300 {
            func times(_ count: Int, _ pause: Double, _ length: Double) -> [ClosedRange<Double>] {
                var time = Double.random(in: 0...2, using: &random)
                return (0..<count).map { _ in
                    let start = time, end = start + .random(in: 0...length, using: &random)
                    time = end + (Bool.random(using: &random) ? .random(in: 0...pause, using: &random) : 0)
                    return start...end
                }
            }
            let heard = times(.random(in: 1...30, using: &random), 1.5, 0.8).enumerated().map {
                Word(text: ["a", "really", "50%", "東京", "stop."].randomElement(using: &random)! + "\($0.offset)", start: $0.element.lowerBound, end: $0.element.upperBound)
            }
            let voiced = times(.random(in: 0...20, using: &random), 2, 3)
            let words = SpeechAligner.align(heard, to: voiced, hearing: Bool.random(using: &random) ? .transcriber : .dictation)
            XCTAssertEqual(words.map(\.text), heard.map(\.text), "round \(round)")
            var reached = -Double.infinity
            for word in words {
                XCTAssertTrue(word.start.isFinite && word.end.isFinite && word.start >= reached - 1e-9 && word.end >= word.start - 1e-9, "round \(round): \(word)")
                reached = word.start
            }
        }
    }

    /// Twice the speech takes twice the time, not four times.
    func testAnHourOfSpeech() {
        // Phrases of eight words, with a second of silence after each.
        var heard: [Word] = [], voiced: [ClosedRange<Double>] = []
        for phrase in 0..<1_000 {
            let start = Double(phrase) * 3.6
            voiced.append(start...start + 2.6)
            for word in 0..<8 {
                let from = start - 0.15 + Double(word) * 0.325
                heard.append(Word(text: word == 7 ? "done." : "again", start: from, end: from + 0.325))
            }
        }
        let words = SpeechAligner.align(heard, to: voiced, hearing: .transcriber)
        for phrase in 0..<1_000 {
            XCTAssertEqual(words[phrase * 8].start, voiced[phrase].lowerBound, accuracy: 0.001)
            XCTAssertEqual(words[phrase * 8 + 7].end, voiced[phrase].upperBound, accuracy: 0.001)
        }
    }
}
