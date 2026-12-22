import Foundation

/// A moment a caption is tied to: a time of the recording and, where a freeze
/// holds the picture, how long it has been held by then. Someone can speak over
/// a frozen frame for a while, so the recording's time alone can't tell the
/// captions there apart. Everywhere else `held` is zero.
nonisolated struct CaptionMoment: Comparable, Sendable {
    var source: Double
    var held = 0.0

    /// Whether both lie on the same frame of the recording. Word times are
    /// stored in milliseconds, so one that belongs to a frozen frame comes back
    /// a rounding error off.
    func isAt(_ other: CaptionMoment) -> Bool { abs(source - other.source) < VideoInsertPlan.sameMoment }

    static func < (a: CaptionMoment, b: CaptionMoment) -> Bool {
        if a.held != 0 || b.held != 0, a.isAt(b) { return a.held < b.held }
        return a.source < b.source
    }

    /// Seconds from `earlier` to this. Leaves out how long a freeze between
    /// the two holds the picture: only `CaptionClock` knows.
    func seconds(since earlier: CaptionMoment) -> Double {
        isAt(earlier) ? source - earlier.source + held - earlier.held : source - earlier.source
    }

    /// The moment `share` (0 to 1) of the way to `end`.
    func moment(_ share: Double, to end: CaptionMoment) -> CaptionMoment {
        if isAt(end) { return CaptionMoment(source: source, held: held + (end.held - held) * share) }
        let source = source + (end.source - source) * share
        if share == 0 { return self }
        return share == 1 ? end : CaptionMoment(source: source)
    }
}

/// When one word of a caption is said.
nonisolated struct VideoCaptionWord: Equatable, Sendable {
    /// Its characters in the caption's text, in UTF-16 units.
    var range: NSRange
    var start: CaptionMoment
    var end: CaptionMoment

    init(range: NSRange, start: CaptionMoment, end: CaptionMoment) {
        self.range = range; self.start = start; self.end = end
    }

    init(range: NSRange, start: Double, end: Double) {
        self.init(range: range, start: CaptionMoment(source: start), end: CaptionMoment(source: end))
    }
}

/// The words of a caption's text, and which one is being said.
nonisolated enum CaptionWords {
    /// The words in a text: what stands between spaces, together with the
    /// punctuation written on to it. Scripts that leave no spaces (Chinese,
    /// Japanese, Thai…) are taken apart by the system's dictionaries. Signs that
    /// stand alone, such as a dash or an emoji, aren't said and are left out.
    static func ranges(in text: String) -> [NSRange] {
        let chunks = text.split(whereSeparator: \.isWhitespace)
        return chunks.flatMap { chunk -> [NSRange] in
            guard chunk.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return [] }
            let whole = NSRange(chunk.startIndex..<chunk.endIndex, in: text)
            guard chunk.unicodeScalars.contains(where: isUnspaced) else { return [whole] }
            var starts: [Int] = []
            text.enumerateSubstrings(in: chunk.startIndex..<chunk.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
                starts.append(NSRange(range, in: text).location)
            }
            guard starts.count > 1 else { return [whole] }
            starts[0] = whole.location
            return starts.indices.map { index in
                let end = index + 1 < starts.count ? starts[index + 1] : NSMaxRange(whole)
                return NSRange(location: starts[index], length: end - starts[index])
            }
        }
    }

    /// Whether a character belongs to a script that is written without spaces
    /// between its words.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: return true   // Thai, Lao, Burmese, Khmer
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: return true   // Kana
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true   // Han
        default: return false
        }
    }

    /// Whether a space goes between two parts of a text.
    static func needsSpace(between first: String, and second: String) -> Bool {
        guard let last = first.unicodeScalars.last, let next = second.unicodeScalars.first else { return false }
        func joins(_ scalar: Unicode.Scalar) -> Bool {
            // Their punctuation is as wide as a character and brings its own room.
            isUnspaced(scalar) || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFF65).contains(scalar.value)
        }
        // One of them is enough: "iPhone を" and "iPhoneを" are both right.
        return !(joins(last) && joins(next))
    }

    /// Words that share the time from `start` to `end` evenly.
    static func even(_ ranges: [NSRange], from start: CaptionMoment, to end: CaptionMoment) -> [VideoCaptionWord] {
        let count = Double(ranges.count)
        return ranges.enumerated().map { index, range in
            VideoCaptionWord(range: range, start: start.moment(Double(index) / count, to: end),
                             end: start.moment(Double(index + 1) / count, to: end))
        }
    }

    /// `words`, if they can belong to `text`: in order, on whole characters of
    /// it and at real times. Empty when anything is wrong, so a damaged file
    /// costs the word times and never the caption.
    static func valid(_ words: [VideoCaptionWord], for text: String) -> [VideoCaptionWord] {
        let string = text as NSString
        var reached = 0
        var last = CaptionMoment(source: -.infinity)
        for word in words {
            guard word.range.location >= reached, word.range.length > 0, word.range.length <= string.length,
                  word.range.location <= string.length - word.range.length,
                  [word.start.source, word.start.held, word.end.source, word.end.held].allSatisfy(\.isFinite),
                  word.start >= last, word.end >= word.start,
                  NSEqualRanges(string.rangeOfComposedCharacterSequences(for: word.range), word.range) else { return [] }
            reached = NSMaxRange(word.range)
            last = word.start
        }
        return words
    }

    // MARK: The word being said

    /// How long a word stays lit after its end when nothing follows. Between
    /// words that follow each other the light doesn't go out at all.
    static let afterglow = 0.35

    /// Which of `words` is being said at `moment`; nil before the first one and
    /// in longer pauses.
    static func lit(at moment: CaptionMoment, in words: [VideoCaptionWord]) -> Int? {
        // A word typed in where nobody paused has no time of its own.
        guard let index = words.lastIndex(where: { $0.start <= moment && $0.start < $0.end }) else { return nil }
        let word = words[index]
        return moment < word.end || moment.seconds(since: word.end) < afterglow ? index : nil
    }

    // MARK: Storage

    /// The words as text for the project file: for each one where it stands in
    /// the caption's text, how long it is, and when it starts and ends in
    /// milliseconds after the caption's start. An hour of speech has some 9,000
    /// words, and every undo step holds a copy of them. Words over a frozen
    /// frame also say how long it has been held at both ends.
    static func stored(_ words: [VideoCaptionWord], after start: Double) -> String {
        func milliseconds(_ seconds: Double) -> String { String(Int((seconds * 1000).rounded())) }
        return words.map { word in
            var numbers = [String(word.range.location), String(word.range.length),
                           milliseconds(word.start.source - start), milliseconds(word.end.source - start)]
            if word.start.held != 0 || word.end.held != 0 {
                numbers += [milliseconds(word.start.held), milliseconds(word.end.held)]
            }
            return numbers.joined(separator: " ")
        }.joined(separator: ",")
    }

    /// The words in a project file; empty when they can't be read.
    static func restored(_ stored: String, after start: Double) -> [VideoCaptionWord] {
        // Far more than an hour-long caption could have.
        guard stored.utf8.count < 1_000_000 else { return [] }
        var words: [VideoCaptionWord] = []
        for entry in stored.utf8.split(separator: UInt8(ascii: ",")) {
            let numbers = entry.split(separator: UInt8(ascii: " ")).compactMap { Int(Substring($0)) }
            guard numbers.count == 4 || numbers.count == 6, numbers.allSatisfy({ abs($0) < 1_000_000_000 }) else { return [] }
            let held = numbers.count == 6 ? (Double(numbers[4]) / 1000, Double(numbers[5]) / 1000) : (0, 0)
            words.append(VideoCaptionWord(
                range: NSRange(location: numbers[0], length: numbers[1]),
                start: CaptionMoment(source: start + Double(numbers[2]) / 1000, held: held.0),
                end: CaptionMoment(source: start + Double(numbers[3]) / 1000, held: held.1)))
        }
        return words
    }
}
