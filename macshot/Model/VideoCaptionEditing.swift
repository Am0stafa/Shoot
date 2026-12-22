import Foundation

/// Changing captions without losing when their words are said.
nonisolated extension VideoCaptionSegment {
    /// Its words with their times: the recognized ones, or an even split of the
    /// time it is on screen.
    var timedWords: [VideoCaptionWord] {
        words.isEmpty ? CaptionWords.even(CaptionWords.ranges(in: text), from: start, to: end) : words
    }

    // MARK: Text

    /// Changes the text. Words that stay keep their times, others share the
    /// time of the words they stand in for. A word typed in where nobody paused
    /// has no time left to take and is never lit.
    mutating func edit(_ newText: String) {
        guard newText != text else { return }
        set(newText, words: words.isEmpty ? [] : retimed(for: newText))
    }

    private func retimed(for newText: String) -> [VideoCaptionWord] {
        let oldString = text as NSString, newString = newText as NSString
        let ranges = CaptionWords.ranges(in: newText)
        let anchors = Self.unchanged(words.map { Self.plain(oldString.substring(with: $0.range)) },
                                     ranges.map { Self.plain(newString.substring(with: $0)) })
        var result: [VideoCaptionWord] = []
        // Each stretch between two unchanged words, and what stood there.
        var old = 0, new = 0
        for anchor in anchors + [(words.count, ranges.count)] {
            let replaced = words[old..<anchor.0], typed = ranges[new..<anchor.1]
            if replaced.count == typed.count {
                result += zip(replaced, typed).map { VideoCaptionWord(range: $1, start: $0.start, end: $0.end) }
            } else if !typed.isEmpty {
                let from: CaptionMoment, to: CaptionMoment
                if let first = replaced.first, let last = replaced.last {
                    (from, to) = (first.start, last.end)
                } else {
                    let next = anchor.0 < words.count ? words[anchor.0].start : end
                    from = old > 0 ? min(words[old - 1].end, next) : start
                    to = max(from, next)
                }
                result += CaptionWords.even(Array(typed), from: from, to: to)
            }
            if anchor.0 < words.count {
                let word = words[anchor.0]
                result.append(VideoCaptionWord(range: ranges[anchor.1], start: word.start, end: word.end))
            }
            (old, new) = (anchor.0 + 1, anchor.1 + 1)
        }
        return result
    }

    /// A word as it sounds: a new capital or comma doesn't make it another one.
    private static func plain(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters).folding(options: .caseInsensitive, locale: nil)
    }

    /// Pairs of places of the words both lists have in the same order, as many
    /// as possible.
    private static func unchanged(_ old: [String], _ new: [String]) -> [(Int, Int)] {
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var oldEnd = old.count, newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] { oldEnd -= 1; newEnd -= 1 }
        var pairs = (0..<start).map { ($0, $0) }
        let rows = oldEnd - start, columns = newEnd - start
        // A caption pasted full of text isn't worth a table of millions.
        if rows > 0, columns > 0, rows * columns <= 1_000_000 {
            var length = [[Int]](repeating: [Int](repeating: 0, count: columns + 1), count: rows + 1)
            for row in (0..<rows).reversed() {
                for column in (0..<columns).reversed() {
                    length[row][column] = old[start + row] == new[start + column] ? length[row + 1][column + 1] + 1
                        : max(length[row + 1][column], length[row][column + 1])
                }
            }
            var row = 0, column = 0
            while row < rows, column < columns {
                if old[start + row] == new[start + column] {
                    pairs.append((start + row, start + column))
                    row += 1; column += 1
                } else if length[row + 1][column] >= length[row][column + 1] {
                    row += 1
                } else {
                    column += 1
                }
            }
        }
        return pairs + zip(oldEnd..<old.count, newEnd..<new.count).map { ($0, $1) }
    }

    // MARK: Splitting and joining

    /// Shorter than this a caption only flashes.
    private static let shortest = 0.05

    /// The captions before and after a place in the text (in UTF-16 units). The
    /// second one starts with its first word. Nil when a side would be empty.
    func split(at offset: Int) -> (VideoCaptionSegment, VideoCaptionSegment)? {
        let string = text as NSString
        guard offset > 0, offset < string.length else { return nil }
        // Never through the middle of a character.
        let place = string.rangeOfComposedCharacterSequence(at: offset).location
        let space = CharacterSet.whitespacesAndNewlines.inverted
        let lastBefore = string.rangeOfCharacter(from: space, options: .backwards, range: NSRange(location: 0, length: place))
        let firstAfter = string.rangeOfCharacter(from: space, range: NSRange(location: place, length: string.length - place))
        guard lastBefore.location != NSNotFound, firstAfter.location != NSNotFound else { return nil }

        let timed = timedWords
        var moment = timed.last?.end ?? start.moment(Double(place) / Double(string.length), to: end)
        if let word = timed.first(where: { NSMaxRange($0.range) > place }) {
            let share = Double(max(0, place - word.range.location)) / Double(word.range.length)
            moment = word.start.moment(share, to: word.end)
        }
        if !(moment.seconds(since: start) >= Self.shortest && end.seconds(since: moment) >= Self.shortest) {
            moment = start.moment(0.5, to: end)
        }

        var first = self, second = self
        second.id = UUID()
        first.end = moment
        second.start = moment
        let shift = firstAfter.location
        func part(_ word: VideoCaptionWord, from: Int, to: Int) -> VideoCaptionWord? {
            let start = max(word.range.location, from), end = min(NSMaxRange(word.range), to)
            guard end > start else { return nil }
            var part = word
            part.range = NSRange(location: start - from, length: end - start)
            if start > word.range.location { part.start = moment }
            if end < NSMaxRange(word.range) { part.end = moment }
            return part
        }
        let end = NSMaxRange(lastBefore)
        first.set(string.substring(to: end), words: words.compactMap { part($0, from: 0, to: end) })
        second.set(string.substring(from: shift), words: words.compactMap { part($0, from: shift, to: string.length) })
        return (first, second)
    }

    /// Where to split the caption: at the cursor, else in front of the word being
    /// said at `moment`, else between the two words closest to its middle. Nil
    /// when it is a single word.
    func splitPlace(cursor: Int?, at moment: CaptionMoment) -> Int? {
        if let cursor, split(at: cursor) != nil { return cursor }
        let timed = timedWords
        if start <= moment, moment < end, let index = CaptionWords.lit(at: moment, in: timed), index > 0 {
            return timed[index].range.location
        }
        let middle = Double(text.utf16.count) / 2
        return timed.dropFirst().map(\.range.location).min { abs(Double($0) - middle) < abs(Double($1) - middle) }
    }

    /// This caption and the one after it as one.
    func joined(with next: VideoCaptionSegment) -> VideoCaptionSegment {
        let before = text.trimmingCharacters(in: .whitespacesAndNewlines), after = next.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = (text as NSString).range(of: before).location, nextLeading = (next.text as NSString).range(of: after).location
        let gap = CaptionWords.needsSpace(between: before, and: after) ? " " : ""
        let shift = (before + gap).utf16.count
        var whole = self
        whole.end = max(end, next.end)
        // Each part keeps its own pace, and the pause between them stays one.
        whole.set(before + gap + after, words: timedWords.map { word in
            var word = word
            word.range.location -= before.isEmpty ? 0 : leading
            return word
        } + next.timedWords.map { word in
            var word = word
            word.range.location += shift - (after.isEmpty ? 0 : nextLeading)
            return word
        })
        return whole
    }

    // MARK: Moving

    /// Gives it a new place on the recording's clock. Moved as a whole it takes
    /// its words along; a dragged edge leaves them where they are said.
    mutating func place(start newStart: Double, end newEnd: Double) {
        let stays = VideoInsertPlan.sameMoment
        let isMoved = abs((newEnd - newStart) - (endTime - startTime)) < stays
        guard isMoved else {
            if newStart != startTime { start = CaptionMoment(source: newStart) }
            if newEnd != endTime { end = CaptionMoment(source: newEnd) }
            return
        }
        let shift = newStart - startTime
        guard shift != 0 else { return }
        // Away from its freeze, one that was over within it needs a length.
        let from = start
        let length = end.seconds(since: from)
        let moved = words.map { word -> VideoCaptionWord in
            guard from.held > 0 || end.held > 0 else {
                return VideoCaptionWord(range: word.range, start: word.start.source + shift, end: word.end.source + shift)
            }
            return VideoCaptionWord(range: word.range, start: newStart + word.start.seconds(since: from),
                                    end: newStart + word.end.seconds(since: from))
        }
        start = CaptionMoment(source: newStart)
        end = CaptionMoment(source: newStart + max(length, newEnd - newStart))
        set(text, words: moved)
    }
}

/// Find and replace over all captions.
nonisolated enum CaptionSearch {
    /// Where `query` stands in a text, whatever its case.
    static func matches(of query: String, in text: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let string = text as NSString
        var found: [NSRange] = []
        var from = 0
        while from < string.length {
            let range = string.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: string.length - from))
            guard range.location != NSNotFound, range.length > 0 else { break }
            found.append(range)
            from = NSMaxRange(range)
        }
        return found
    }

    /// `captions` with every match replaced, and how many there were. A caption
    /// that has nothing left is dropped.
    static func replacing(_ query: String, with replacement: String,
                          in captions: [VideoCaptionSegment]) -> (captions: [VideoCaptionSegment], count: Int) {
        var count = 0
        let result = captions.compactMap { caption -> VideoCaptionSegment? in
            let matches = matches(of: query, in: caption.text)
            guard !matches.isEmpty else { return caption }
            count += matches.count
            var changed = caption
            changed.edit(replaced(caption.text, matches, with: replacement))
            return changed.text.isEmpty ? nil : changed
        }
        return (result, count)
    }

    static func replaced(_ text: String, _ matches: [NSRange], with replacement: String) -> String {
        let string = NSMutableString(string: text)
        for match in matches.reversed() {
            var range = match
            // A word that goes takes one of the spaces around it along.
            if replacement.isEmpty, range.location > 0, string.character(at: range.location - 1) == 32,
               NSMaxRange(range) == string.length || string.character(at: NSMaxRange(range)) == 32 {
                range = NSRange(location: range.location - 1, length: range.length + 1)
            }
            string.replaceCharacters(in: range, with: replacement)
        }
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Goes through the matches of a search, from caption to caption.
nonisolated struct CaptionFinder {
    struct Match: Equatable {
        /// Which of the captions it is in.
        let row: Int
        let range: NSRange
    }

    private(set) var query = ""
    private(set) var matches: [Match] = []
    /// Which match the user is at.
    private(set) var current: Int?

    var match: Match? { current.map { matches[$0] } }

    /// Searches again and stays where it was, or goes on to what comes next.
    mutating func update(query: String, captions: [VideoCaptionSegment]) {
        let place = match
        self.query = query.allSatisfy(\.isWhitespace) ? "" : query
        matches = captions.enumerated().flatMap { row, caption in
            CaptionSearch.matches(of: self.query, in: caption.text).map { Match(row: row, range: $0) }
        }
        move(toRow: place?.row ?? 0, location: place?.range.location ?? 0)
    }

    /// Goes to the first match from a place on; after the last one, to the first.
    mutating func move(toRow row: Int, location: Int) {
        current = matches.isEmpty ? nil : matches.firstIndex { ($0.row, $0.range.location) >= (row, location) } ?? 0
    }

    mutating func step(_ direction: Int) {
        guard let current else { return }
        self.current = (current + direction + matches.count) % matches.count
    }

    func ranges(inRow row: Int) -> [(range: NSRange, isCurrent: Bool)] {
        matches.indices.filter { matches[$0].row == row }.map { (matches[$0].range, $0 == current) }
    }
}
