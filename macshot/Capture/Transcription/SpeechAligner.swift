import Foundation

/// Puts words where they are said. A recognizer knows much better which words it
/// heard than when: `SpeechTranscriber`'s times are up to half a second off,
/// mostly early, and it often lets a word begin in the pause before it. The
/// sound itself tells to a hundredth of a second when somebody starts and stops
/// speaking. So the words are shared out among the stretches of voice around
/// where they were heard, and between two silences each one takes about the time
/// its letters need.
///
/// Pure: words and levels in, words out. Measured against synthesized speech
/// whose word times are known (six voices, clean, and with noise or music 25 and
/// 15 dB below them), 84 to 92 % of the words then start within 0.1 s of where
/// they should, instead of 38 to 47 %, and 91 to 98 % of those after a pause,
/// instead of 12 to 17 %.
nonisolated enum SpeechAligner {
    typealias Word = CaptionTimeline.Word

    /// How well a recognizer knows when it heard something.
    struct Hearing {
        /// Seconds its words are early, on average.
        var early: Double
        /// How far off they are beyond that.
        var error: Double
        /// What a second of voice without any words costs: less for one that
        /// leaves hesitations out.
        var unheard: Double

        static let transcriber = Hearing(early: 0.1, error: 0.08, unheard: 3)
        static let dictation = Hearing(early: 0, error: 0.03, unheard: 1)
    }

    // MARK: The voice

    /// Levels per second.
    static let rate = 100.0

    /// Stretches of voice, with nothing but silence between them.
    /// - Parameter levels: How loud (RMS) each hundredth of a second is, from the
    ///   start of the sound.
    static func voiced(_ levels: [Float]) -> [ClosedRange<Double>] {
        let second = Int(rate), reach = 5 * second
        // The holes within "back-up" or "stop" are part of the word.
        let hole = Int(0.09 * rate), shortest = Int(0.07 * rate)
        // Hiss flickers from one hundredth to the next, a voice doesn't.
        let smooth = levels.indices.map { index in
            (levels[max(0, index - 1)] + levels[index] + levels[min(levels.count - 1, index + 1)]) / 3
        }
        var spans: [ClosedRange<Int>] = []
        var isSpeaking = false
        for block in stride(from: 0, to: smooth.count, by: second) {
            let end = min(smooth.count, block + second)
            let around = smooth[max(0, block - reach)..<min(smooth.count, end + reach)].sorted()
            let room = max(0.0003, around[around.count / 10]), voice = around[around.count * 95 / 100]
            guard voice > max(0.003, room * 4) else { isSpeaking = false; continue }
            // As close to the room as it lets: the softest sounds of a word are
            // hardly louder.
            let low = min(room * 2, (room * voice).squareRoot())
            for index in block..<end {
                isSpeaking = smooth[index] > (isSpeaking ? low : low * 1.3)
                guard isSpeaking else { continue }
                if let last = spans.last, index - last.upperBound <= hole {
                    spans[spans.count - 1] = last.lowerBound...index
                } else {
                    spans.append(index...index)
                }
            }
        }
        return spans.filter { $0.count >= shortest }.map { Double($0.lowerBound) / rate...Double($0.upperBound + 1) / rate }
    }

    // MARK: The words

    /// A word is said at most this far from where it was heard.
    private static let reach = 0.8

    /// The last word before a silence is drawn out, by this many letters.
    private static let drawl = 1.6

    /// - Parameter words: In order, each with about the time it was heard at.
    static func align(_ words: [Word], to voiced: [ClosedRange<Double>], hearing: Hearing) -> [Word] {
        guard !words.isEmpty, !voiced.isEmpty else { return words }
        let letters = words.map { Self.letters(in: $0.text) }
        var result = words
        // Words nobody was found to say stay where they were heard, between the
        // ones around them.
        var reached = -Double.infinity
        func settle(_ range: Range<Int>, before next: Double) {
            for index in range {
                result[index].start = min(max(words[index].start + hearing.early, reached), max(reached, next))
                result[index].end = min(max(words[index].end + hearing.early, result[index].start), max(result[index].start, next))
                reached = result[index].end
            }
        }
        var settled = 0
        for group in groups(of: words, letters, in: voiced, hearing) {
            let voice = voiced[group.spans.lowerBound].lowerBound...voiced[group.spans.upperBound].upperBound
            place(group.words, in: voice, words, letters, hearing, &result)
            settle(settled..<group.words.lowerBound, before: result[group.words.lowerBound].start)
            settled = group.words.upperBound
            reached = result[settled - 1].end
        }
        settle(settled..<words.count, before: .infinity)
        return result
    }

    /// How much there is to say, in Latin letters. A digit is a word of its own,
    /// and a character that stands for a syllable takes longer than a letter.
    private static func letters(in text: String) -> Double {
        text.unicodeScalars.reduce(0.15) { sum, scalar in
            switch scalar.value {
            case 0x30...0x39: return sum + 4
            case 0x3040...0x30FF, 0xAC00...0xD7AF: return sum + 2   // Kana, Hangul
            case 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return sum + 3   // Han
            default: return CharacterSet.alphanumerics.contains(scalar) ? sum + 1 : sum
            }
        }
    }

    /// Words said without a silence between them, and the stretch they are said
    /// in: several, when there is a hole within them.
    private struct Group { var words: Range<Int>, spans: ClosedRange<Int> }

    /// The likeliest way to share the words out: every silence is close to where
    /// two words were heard to meet, rather after a comma than not, and what
    /// stands between two silences takes as long as it should at this voice's
    /// pace.
    private static func groups(of words: [Word], _ letters: [Double], in voiced: [ClosedRange<Double>], _ hearing: Hearing) -> [Group] {
        let count = words.count
        var total = [0.0]
        for amount in letters { total.append(total[total.count - 1] + amount) }
        let endsPhrase = words.map { word in
            word.text.last { !$0.isWhitespace }.map { $0.isPunctuation && $0 != "'" && $0 != "’" } ?? false
        }
        // The stretches with words in them tell how fast this voice speaks.
        var speech = 0.0, stretches = 0.0, next = 0
        // The first word that may be the last one of a stretch.
        var closing: [Int] = [], close = 0
        for span in voiced {
            while close < count, words[close].end <= span.upperBound - reach { close += 1 }
            closing.append(close)
            while next < count, words[next].end <= span.lowerBound { next += 1 }
            guard next < count, words[next].start < span.upperBound else { continue }
            speech += span.upperBound - span.lowerBound
            stretches += 1
        }
        let pace = min(0.3, max(0.02, speech / (total[count] + drawl * stretches)))

        struct Step { var cost: Double, words = 0, spans = 0 }
        // The best way to have the first words said within the first stretches.
        var best = [[Int: Step]](repeating: [:], count: count + 1)
        best[0][0] = Step(cost: 0)
        func consider(_ words: Int, _ spans: Int, _ step: Step) {
            if step.cost < best[words][spans]?.cost ?? .infinity { best[words][spans] = step }
        }
        /// How far a silence is from where a word was heard to end and the next
        /// one to start.
        func distance(from word: Int, to silence: ClosedRange<Double>) -> Double {
            let end = words[word].end, start = word + 1 < count ? words[word + 1].start : end
            return max(0, silence.lowerBound - max(start, end), min(start, end) - silence.upperBound)
        }
        for word in 0..<count {
            var span = best[word].keys.min() ?? voiced.count
            while span < voiced.count, voiced[span].lowerBound < words[word].end + reach {
                defer { span += 1 }
                guard let cost = best[word][span]?.cost else { continue }
                let voice = voiced[span]
                // Nobody said any of the words there: a cough, a key, another voice.
                let isBefore = word == 0 && voice.upperBound < words[0].start - 0.3
                consider(word, span + 1, Step(cost: cost + (isBefore ? 0 : min(0.5, voice.upperBound - voice.lowerBound) * hearing.unheard), spans: 1))
                guard voice.upperBound > words[word].start - reach else { continue }
                let late = max(0, voice.lowerBound - words[word].end - hearing.early)
                var holes = 0.0
                for last in span..<min(voiced.count, span + 4) {
                    if last > span { holes += 0.05 + max(0, voiced[last].lowerBound - voiced[last - 1].upperBound - 0.08) * 2 }
                    let end = voiced[last].upperBound
                    let silence = end...(last + 1 < voiced.count ? voiced[last + 1].lowerBound : .infinity)
                    for final in max(word, closing[last])..<max(word, closing[last], count) {
                        guard words[final].start < end + reach else { break }
                        let expected = (total[final + 1] - total[word] + drawl) * pace
                        consider(final + 1, last + 1, Step(
                            cost: cost + distance(from: final, to: silence) * 0.5 + abs(end - voice.lowerBound - expected) / max(1, expected.squareRoot()) * 0.6
                                + max(0, words[final].start + hearing.early - end) + late + (endsPhrase[final] ? 0 : 0.3) + holes,
                            words: final + 1 - word, spans: last + 1 - span))
                    }
                }
            }
            // Heard, but not to be found. Voice that is over by then was passed first.
            for (span, step) in best[word] where span == voiced.count || voiced[span].upperBound > words[word].start - reach {
                consider(word + 1, span, Step(cost: step.cost + 0.5, words: 1))
            }
        }

        var groups: [Group] = []
        var word = count, span = best[count].min { ($0.value.cost, $0.key) < ($1.value.cost, $1.key) }?.key ?? 0
        while word > 0 || span > 0, let step = best[word][span], step.words + step.spans > 0 {
            if step.words > 0, step.spans > 0 { groups.append(Group(words: word - step.words..<word, spans: span - step.spans...span - 1)) }
            word -= step.words
            span -= step.spans
        }
        return groups.reversed()
    }

    /// Places words between two silences: each boundary close to where it was
    /// heard, each word about as long as its letters take. Finding the balance of
    /// both, as if every word were a spring, takes a system of equations with
    /// three unknowns in each.
    private static func place(_ range: Range<Int>, in voice: ClosedRange<Double>, _ words: [Word], _ letters: [Double],
                              _ hearing: Hearing, _ result: inout [Word]) {
        let count = range.count
        let first = words[range.lowerBound].start, last = words[range.upperBound - 1].end
        // Voice that goes on far beyond the words is music or noise: its ends say
        // nothing about them.
        let start = voice.lowerBound > first - reach ? voice.lowerBound : first + hearing.early
        let end = max(start + 0.02 * Double(count), voice.upperBound < last + reach ? voice.upperBound : last + hearing.early)
        var lengths = range.map { letters[$0] }
        lengths[count - 1] += drawl
        let pace = (end - start) / lengths.reduce(0, +)
        lengths = lengths.map { $0 * pace }

        var edges = [Double](repeating: 0, count: count + 1)
        (edges[0], edges[count]) = (start, end)
        if count > 1 {
            // The longer a word, the more its length may be off.
            let stiffness = lengths.map { 1 / (0.0064 * max(0.02, $0)) }, pull = 1 / (hearing.error * hearing.error)
            var diagonal = [Double](repeating: 0, count: count), value = diagonal
            for index in 1..<count {
                let word = range.lowerBound + index
                let heard = (words[word - 1].end + words[word].start) / 2 + hearing.early
                diagonal[index] = stiffness[index - 1] + stiffness[index] + pull
                value[index] = pull * heard + stiffness[index - 1] * lengths[index - 1] - stiffness[index] * lengths[index]
                if index == 1 {
                    value[index] += stiffness[0] * start
                } else {
                    let share = stiffness[index - 1] / diagonal[index - 1]
                    diagonal[index] -= share * stiffness[index - 1]
                    value[index] += share * value[index - 1]
                }
            }
            for index in stride(from: count - 1, through: 1, by: -1) {
                edges[index] = (value[index] + stiffness[index] * edges[index + 1]) / diagonal[index]
            }
        }
        var reached = start
        for index in 0..<count {
            result[range.lowerBound + index].start = reached
            reached = min(end, max(reached, edges[index + 1]))
            result[range.lowerBound + index].end = reached
        }
    }
}
