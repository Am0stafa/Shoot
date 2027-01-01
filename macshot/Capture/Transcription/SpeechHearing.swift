import Foundation

/// Collects what a recognizer hears: phrases it is sure of and, after them,
/// guesses that it replaces as it hears more. Pure.
nonisolated struct SpeechHearing {
    typealias Word = CaptionTimeline.Word

    /// A piece of a phrase that has a time of its own, as the recognizer writes
    /// it: a word with the space before it, a part of one, or just a comma.
    struct Run {
        var text: String
        var time: ClosedRange<Double>?
    }

    private var sure: [Word] = []
    private var guesses: [(range: ClosedRange<Double>, words: [Word])] = []

    /// Everything heard so far.
    var words: [Word] { sure + guesses.flatMap(\.words) }

    /// - Parameter range: The part of the sound the phrase is about. It takes the
    ///   place of every guess about it.
    mutating func add(_ runs: [Run], over range: ClosedRange<Double>, isFinal: Bool) {
        let words = Self.words(of: runs, over: range)
        if isFinal {
            sure += words
            guesses.removeAll { $0.range.lowerBound < range.upperBound }
        } else {
            guesses.removeAll { $0.range.lowerBound < range.upperBound && range.lowerBound < $0.range.upperBound || $0.range == range }
            if !words.isEmpty { guesses.append((range, words)) }
            guesses.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
    }

    // MARK: Words

    /// The words in a phrase. What is written on to a word belongs to it ("50"
    /// and "%", "stop" and "."); scripts without spaces keep every run as a word.
    static func words(of runs: [Run], over range: ClosedRange<Double>) -> [Word] {
        var words: [Word] = []
        // Whether the text before this ends in a space.
        var isApart = true
        for run in runs {
            let pieces = pieces(of: run.text), count = pieces.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
            var time = run.time ?? { let at = words.last?.end ?? range.lowerBound; return at...at }()
            // A guess has one time for all of its words, up to where the sound was read:
            // a minute, at times. They are taken to be said one after the other.
            if count > 1 { time = time.lowerBound...min(time.upperBound, time.lowerBound + 0.4 * Double(count)) }
            let length = max(1, run.text.filter { !$0.isWhitespace }.count)
            var said = 0
            for piece in pieces {
                guard let text = piece else { isApart = true; continue }
                let start = time.lowerBound + (time.upperBound - time.lowerBound) * Double(said) / Double(length)
                said += text.count
                let end = time.lowerBound + (time.upperBound - time.lowerBound) * Double(said) / Double(length)
                if !isApart, let last = words.last, belongs(text, to: last.text) {
                    words[words.count - 1].text += text
                    // A sign takes no time, whatever the recognizer says.
                    if isSpoken(text) { words[words.count - 1].end = max(last.end, end) }
                } else {
                    words.append(Word(text: text, start: start, end: end))
                }
                isApart = false
            }
        }
        return words
    }

    /// The text between spaces; nil stands for a space.
    private static func pieces(of text: String) -> [String?] {
        var pieces: [String?] = []
        for character in text {
            if character.isWhitespace {
                pieces.append(nil)
            } else if let last = pieces.last, let last {
                pieces[pieces.count - 1] = last + String(character)
            } else {
                pieces.append(String(character))
            }
        }
        return pieces
    }

    private static func belongs(_ text: String, to word: String) -> Bool {
        guard isSpoken(text), isSpoken(word), let last = word.unicodeScalars.last, let first = text.unicodeScalars.first else { return true }
        return !CaptionWords.isUnspaced(last) && !CaptionWords.isUnspaced(first)
    }

    private static func isSpoken(_ text: String) -> Bool { text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }
}
