import Foundation

/// Splits recognized speech into captions that are easy to read while someone
/// talks: one ends where a sentence or a clause does or where the speaker
/// pauses, has about a line of text, stays for one to six seconds, and doesn't
/// leave a single word behind.
///
/// These wishes compete, so every way to split the words is priced and the
/// cheapest one wins. Pure.
nonisolated enum CaptionSegmenter {
    struct Limits: Sendable {
        /// What fits on a line that can be read at a glance. Characters as wide
        /// as two others (Chinese, Japanese, Korean) count twice.
        var characters = 42
        /// Seconds on screen.
        var shortest = 1.0
        var longest = 6.0
        /// A silence this long ends a caption, unless a word would be left alone.
        var pause = 0.8
    }

    /// - Parameters:
    ///   - words: In any order; empty ones are ignored.
    ///   - end: Where the recording ends. No caption stays longer than that.
    static func captions(from words: [CaptionTimeline.Word], limits: Limits = Limits(), end: Double = .infinity) -> [VideoCaptionSegment] {
        let words = tidied(words)
        guard !words.isEmpty else { return [] }
        var captions = split(words, limits).map { caption(of: Array(words[$0])) }
        for index in captions.indices {
            let next = index + 1 < captions.count ? captions[index + 1].startTime : end
            captions[index].endTime = shownUntil(captions[index], next: next, limits)
        }
        return captions.filter { $0.endTime > $0.startTime }
    }

    /// Without empty words, in order, each over before the next one starts.
    private static func tidied(_ words: [CaptionTimeline.Word]) -> [CaptionTimeline.Word] {
        var result = words.compactMap { word -> CaptionTimeline.Word? in
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite, word.start >= 0 else { return nil }
            return CaptionTimeline.Word(text: text, start: word.start, end: max(word.start, word.end))
        }.sorted { $0.start < $1.start }
        for index in result.indices.dropLast() { result[index].end = min(result[index].end, result[index + 1].start) }
        return result
    }

    /// When a caption goes: a little after its last word, so that one can finish
    /// reading, and right when the next one comes if that is soon.
    private static func shownUntil(_ caption: VideoCaptionSegment, next: Double, _ limits: Limits) -> Double {
        let spoken = caption.endTime
        let latest = max(spoken, caption.startTime + limits.longest)
        let wanted = min(max(spoken + 0.3, caption.startTime + limits.shortest), latest)
        // Off for a few frames would be a flicker.
        return next <= wanted || next - wanted < 0.3 && next <= latest ? next : wanted
    }

    // MARK: Splitting

    /// What a word means for splitting. Found out once: every word is looked at
    /// for many ways to split.
    private struct Traits {
        let width: Int, endsSentence: Bool, endsClause: Bool, startsSentence: Bool
        /// 1 when a space goes between it and the next one.
        let space: Int

        init(_ index: Int, in words: [CaptionTimeline.Word], after previous: Traits?) {
            let word = words[index].text
            width = CaptionSegmenter.width(word)
            endsSentence = CaptionSegmenter.endsSentence(word)
            endsClause = lastSign(of: word).map(clauseEnds.contains) ?? false
            startsSentence = previous.map { $0.endsSentence || words[index].start - words[index - 1].end > 2 } ?? true
            space = index + 1 < words.count && CaptionWords.needsSpace(between: word, and: words[index + 1].text) ? 1 : 0
        }
    }

    /// Ranges of words that make a caption each.
    private static func split(_ words: [CaptionTimeline.Word], _ limits: Limits) -> [Range<Int>] {
        var traits: [Traits] = []
        traits.reserveCapacity(words.count)
        for index in words.indices { traits.append(Traits(index, in: words, after: traits.last)) }
        let room = Double(limits.characters)
        // The cheapest way to split the first n words, and where its last
        // caption starts.
        var cost = [Double](repeating: .infinity, count: words.count + 1)
        var begins = [Int](repeating: 0, count: words.count + 1)
        cost[0] = 0
        for end in 1...words.count {
            var width = 0
            var inside = 0.0
            for start in (0..<end).reversed() {
                let isLast = start == end - 1
                if !isLast {
                    // What this caption runs over by not ending there.
                    let gap = words[start + 1].start - words[start].end
                    if gap > 2 { break }
                    if gap >= limits.pause { inside += 40 + 60 * gap }
                    if traits[start].endsSentence { inside += 60 }
                    width += traits[start].space
                }
                width += traits[start].width
                let seconds = words[end - 1].end - words[start].start
                if !isLast, Double(width) > room * 1.15 || seconds > limits.longest { break }

                var price = cost[start] + inside + priceOfBreak(after: end - 1, in: words, traits[end - 1])
                price += 4 * max(0, Double(width) - room)
                // Captions of similar length read better than a long and a short one.
                let empty = max(0, room - Double(width)) / room
                price += 10 * empty * empty
                let shown = min(limits.shortest, (end < words.count ? words[end].start : .infinity) - words[start].start)
                price += 150 * max(0, limits.shortest - max(shown, seconds))
                if isLast { price += traits[start].endsSentence && traits[start].startsSentence ? 70 : 100 }
                if price < cost[end] { cost[end] = price; begins[end] = start }
            }
        }
        var ranges: [Range<Int>] = []
        var end = words.count
        while end > 0 {
            ranges.append(begins[end]..<end)
            end = begins[end]
        }
        return ranges.reversed()
    }

    /// How much it disturbs to end a caption after a word.
    private static func priceOfBreak(after index: Int, in words: [CaptionTimeline.Word], _ word: Traits) -> Double {
        guard index + 1 < words.count, !word.endsSentence else { return 0 }
        let gap = words[index + 1].start - words[index].end
        if gap >= 0.3 { return 5 }
        if word.endsClause { return 8 }
        return gap >= 0.15 ? 15 : 25
    }

    // MARK: Text

    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "。", "！", "？", "｡", "؟", "۔", "।", "॥", "։", "።", "។", "။"]
    private static let clauseEnds: Set<Character> = [",", ";", ":", "–", "—", "、", "，", "；", "：", "،", "؛"]
    private static let closing: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]", "」", "』", "）", "›"]

    private static func lastSign(of word: String) -> Character? { word.last { !closing.contains($0) } }

    /// Written with a period that ends nothing.
    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "hr", "fr", "sra"]

    /// Whether a sentence ends with a word: "noon.", but not "Dr.", "J." or "a.m."
    static func endsSentence(_ word: String) -> Bool {
        guard let last = lastSign(of: word), sentenceEnds.contains(last) else { return false }
        guard last == "." else { return true }
        let letters = word.filter { !closing.contains($0) }.dropLast()
        return !(letters.count == 1 && letters.first?.isUppercase == true) && !letters.contains(".")
            && !abbreviations.contains(letters.lowercased())
    }

    private static func width(_ word: String) -> Int {
        word.reduce(0) { $0 + ($1.unicodeScalars.first.map(isWide) == true ? 2 : 1) }
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x20000...0x3FFFD: return true
        default: return false
        }
    }

    // MARK: Putting a caption together

    private static func caption(of words: [CaptionTimeline.Word]) -> VideoCaptionSegment {
        var text = ""
        var places: [(range: NSRange, word: CaptionTimeline.Word)] = []
        for word in words {
            if CaptionWords.needsSpace(between: text, and: word.text) { text += " " }
            places.append((NSRange(location: text.utf16.count, length: word.text.utf16.count), word))
            text += word.text
        }
        // A recognizer's word can be several written ones ("New York"), and the
        // other way round. Each written one gets the time its characters take.
        func time(at character: Int) -> Double? {
            guard let place = places.first(where: { character < NSMaxRange($0.range) }) else { return nil }
            let share = Double(max(0, character - place.range.location)) / Double(place.range.length)
            return place.word.start + (place.word.end - place.word.start) * share
        }
        func timeAfter(_ character: Int) -> Double? {
            guard let place = places.first(where: { character <= NSMaxRange($0.range) }) else { return nil }
            let share = Double(max(0, character - place.range.location)) / Double(place.range.length)
            return share >= 1 ? place.word.end : place.word.start + (place.word.end - place.word.start) * share
        }
        let timed = CaptionWords.ranges(in: text).compactMap { range -> VideoCaptionWord? in
            guard let start = time(at: range.location), let end = timeAfter(NSMaxRange(range)) else { return nil }
            return VideoCaptionWord(range: range, start: start, end: max(start, end))
        }
        return VideoCaptionSegment(startTime: words[0].start, endTime: words[words.count - 1].end, text: text, words: timed)
    }
}

/// Captions of words while they come in. What was said a while ago isn't split
/// again every time: an hour of speech has 9,000 words. Used by one thread at a
/// time.
nonisolated final class CaptionDraft: @unchecked Sendable {
    private var settled: [VideoCaptionSegment] = []
    /// How many words those are, and the last one of them.
    private var count = 0
    private var last: CaptionTimeline.Word?

    /// - Parameter words: Everything heard so far. Only the latest words may have
    ///   changed since the last time; else all of them are looked at again.
    func captions(of words: [CaptionTimeline.Word]) -> [VideoCaptionSegment] {
        if let last, words.count < count || words[count - 1].start != last.start || words[count - 1].text != last.text {
            (settled, count, self.last) = ([], 0, nil)
        }
        let recent = CaptionSegmenter.captions(from: Array(words[count...]))
        let all = settled + recent
        if recent.count > 60, let next = words.indices.dropFirst(count).first(where: { words[$0].start >= recent[40].startTime }), next > count {
            settled += recent[..<40]
            count = next
            last = words[next - 1]
        }
        return all
    }
}
