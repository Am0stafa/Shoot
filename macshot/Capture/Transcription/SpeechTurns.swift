import Foundation

/// Puts together what was heard in the sounds a recording keeps apart: in the
/// microphone, and in what the Mac played, such as the others in a call.
///
/// Pure: words in, words out. Measured on a call and on a film somebody talks
/// about, made of synthesized voices, 147 of the 151 words that came from the
/// Mac get captions when they are heard with headphones, and 142 to 144 when the
/// microphone hears them from a loudspeaker as well, none of them twice.
nonisolated enum SpeechTurns {
    typealias Word = CaptionTimeline.Word
    private typealias Said = (word: Word, sound: Int)

    /// - Parameter sounds: What was heard in each, in order of time. Where two
    ///   speak at once, the first of these goes first: the microphone.
    /// - Returns: What is said in one of them until somebody speaks in another.
    static func turns(of sounds: [[Word]]) -> [[Word]] {
        var said: [Said] = (sounds.first ?? []).map { ($0, 0) }
        for (sound, words) in sounds.enumerated().dropFirst() where !words.isEmpty {
            said = withoutEcho(said, of: words)
            let others = placed(words, between: stretches(of: said.map(\.word)))
            var merged: [Said] = [], next = 0
            for one in said {
                while next < others.count, others[next].start < one.word.start {
                    merged.append((others[next], sound))
                    next += 1
                }
                merged.append(one)
            }
            said = merged + others[next...].map { ($0, sound) }
        }
        var turns: [[Word]] = []
        for index in said.indices {
            var word = said[index].word
            if index + 1 < said.count, said[index + 1].sound != said[index].sound { word.end = min(word.end, said[index + 1].word.start) }
            if index > 0, said[index - 1].sound == said[index].sound { turns[turns.count - 1].append(word) } else { turns.append([word]) }
        }
        return turns
    }

    // MARK: At the same time

    /// Nobody says anything in less.
    private static let opening = 0.3

    /// What is said at the same time as something else comes right after it, if
    /// that is at most this much later. Otherwise it is left out.
    private static let latest = 0.6

    /// Speech that nobody else's words go into. A short pause doesn't take a
    /// sentence apart.
    private static func stretches(of words: [Word]) -> [ClosedRange<Double>] {
        var stretches: [ClosedRange<Double>] = [], endsSentence = false
        for word in words {
            // Where the microphone hears a loudspeaker too, a word seems to go on
            // until that is silent.
            let end = max(word.start, min(word.end, word.start + 0.2 + 0.09 * SpeechAligner.letters(in: word.text)))
            if let last = stretches.last, word.start - last.upperBound < (endsSentence ? opening : CaptionSegmenter.Limits().pause) {
                stretches[stretches.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                stretches.append(word.start...end)
            }
            endsSentence = CaptionSegmenter.endsSentence(word.text)
        }
        return stretches
    }

    private static func placed(_ words: [Word], between stretches: [ClosedRange<Double>]) -> [Word] {
        var result: [Word] = [], next = 0, reached = -Double.infinity
        for var word in words {
            while next < stretches.count, stretches[next].upperBound <= word.start { next += 1 }
            // Where somebody else speaks again.
            var limit = next < stretches.count ? stretches[next].lowerBound : .infinity
            if limit <= word.start {
                guard stretches[next].upperBound - word.start <= latest else { continue }
                word.start = stretches[next].upperBound
                limit = next + 1 < stretches.count ? stretches[next + 1].lowerBound : .infinity
            }
            word.start = max(word.start, reached)
            guard word.start < limit else { continue }
            word.end = min(max(word.start, word.end), limit)
            // Several can move to the same moment. They stay in order.
            reached = word.start + 0.001
            result.append(word)
        }
        return result
    }

    // MARK: Loudspeakers

    /// How much later a microphone hears what the Mac plays, with both times
    /// known to a tenth or two.
    private static let delay = -0.25...0.45

    /// What was said into the microphone, without what it heard of a loudspeaker:
    /// words the Mac played at that time, and those among them that it got wrong.
    /// The Mac's own sound has them clearer.
    private static func withoutEcho(_ said: [Said], of others: [Word]) -> [Said] {
        let isSame = echoes(said.map(\.word), of: others), played = stretches(of: others)
        func goesOn(at index: Int) -> Bool {
            said[index].word.start - said[index - 1].word.end < 0.5 && !CaptionSegmenter.endsSentence(said[index - 1].word.text)
        }
        var next = 0
        return said.indices.filter { index in
            var first = index, last = index
            while first > 0, index - first < 2, goesOn(at: first) { first -= 1 }
            while last + 1 < said.count, last - index < 2, goesOn(at: last + 1) { last += 1 }
            let same = isSame[first...last].reduce(0) { $0 + ($1 ? 1 : 0) }, isMost = same * 2 > last - first
            // A single one can be the same by chance.
            if isSame[index] { return !(isMost || same > 1) }
            let middle = (said[index].word.start + said[index].word.end) / 2
            // The echo of a last word goes on for a moment after it.
            while next < played.count, played[next].upperBound + 0.15 < middle { next += 1 }
            return !(isMost && next < played.count && played[next].lowerBound <= middle)
        }.map { said[$0] }
    }

    /// Which words are the same as one that was played at that time.
    private static func echoes(_ words: [Word], of played: [Word]) -> [Bool] {
        let texts = words.map { plain($0.text) }, others = played.map { plain($0.text) }
        var pairs = [Int?](repeating: nil, count: words.count), isTaken = [Bool](repeating: false, count: played.count)
        func pair(_ index: Int, with other: Int) {
            pairs[index] = other
            isTaken[other] = true
        }
        var first = 0
        for index in words.indices {
            while first < played.count, words[index].start - played[first].start > delay.upperBound { first += 1 }
            var other = first
            while other < played.count, words[index].start - played[other].start >= delay.lowerBound {
                if !isTaken[other], texts[index] == others[other] { pair(index, with: other); break }
                other += 1
            }
        }
        // Next to such a pair the times may differ more: where a recognizer misses
        // words, the ones around them are stretched.
        func follow(_ index: Int, _ neighbor: Int, _ step: Int) {
            guard pairs[index] == nil, let other = pairs[neighbor].map({ $0 + step }), others.indices.contains(other), !isTaken[other],
                  texts[index] == others[other], abs(words[index].start - played[other].start) < 1.5 else { return }
            pair(index, with: other)
        }
        for index in words.indices.dropFirst() { follow(index, index - 1, 1) }
        for index in words.indices.dropLast().reversed() { follow(index, index + 1, -1) }
        return pairs.map { $0 != nil }
    }

    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}
