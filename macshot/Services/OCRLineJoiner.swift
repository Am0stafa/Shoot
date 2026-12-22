import CoreText
import Foundation

/// A line of recognized text and its box in the picture: pixels, y up. A line
/// the user typed has none.
nonisolated struct OCRTextLine: Equatable, Sendable {
    let text: String
    let frame: CGRect?
}

/// Puts the lines a paragraph was wrapped into back on one line.
///
/// A break goes only when the layout made it: the next line follows directly
/// below, its first word had no room left on this one, and the lines around
/// them read like running text. The breaks between paragraphs, headings, list
/// items, menu entries, table cells and lines of code stay, and so does one
/// that could be either. A space or nothing takes the place of a break, also of
/// the hyphen of a divided word. Nothing else changes, not even the order.
nonisolated struct OCRLineJoiner {

    /// A line of the joined text and the recognized lines it is made of.
    struct Paragraph: Equatable {
        var text: String
        var lines: Range<Int>
    }

    /// `isWord` decides whether a hyphen at the end of a line is a part of the
    /// word.
    static func paragraphs(_ lines: [OCRTextLine], isWord: (String) -> Bool = { _ in false }) -> [Paragraph] {
        let joiner = OCRLineJoiner(rows: lines.map(Row.init))
        var result: [Paragraph] = []
        for (index, row) in joiner.rows.enumerated() {
            if let last = result.last, let joint = joiner.joint(after: index - 1, in: last, isWord: isWord) {
                var text = last.text.trimmedEnd
                if joint.dropsHyphen { text.removeLast() }
                result[result.count - 1] = Paragraph(text: text + (joint.needsSpace ? " " : "") + row.raw.trimmedStart,
                                                     lines: last.lines.lowerBound..<index + 1)
            } else {
                result.append(Paragraph(text: row.raw, lines: index..<index + 1))
            }
        }
        return result
    }

    private let rows: [Row]
    /// Whether the row after this one is the next line of the same column, at
    /// the usual distance and in the same size.
    private let isFollowed: [Bool]
    /// Whether the text puts a space between Chinese and Latin characters.
    private let spacesScripts: Bool

    private init(rows: [Row]) {
        self.rows = rows
        spacesScripts = rows.contains { $0.text.spacesLatinInCJK }
        let distances = rows.indices.map { Self.distance(rows, below: $0) }
        isFollowed = rows.indices.map { index in
            guard let own = distances[index] else { return false }
            // Lines of one paragraph are the closest, and paragraphs further
            // apart. Boxes are not exact, so all the close ones count together.
            let nearby = (max(0, index - 4)...min(rows.count - 1, index + 4)).compactMap {
                rows[$0].hasSameSize(as: rows[index]) ? distances[$0] : nil
            }
            let closest = nearby.min()!
            let inside = nearby.filter { $0 <= 1.3 * closest }
            return own <= 1.3 * inside.reduce(0, +) / CGFloat(inside.count)
                && own <= 2.5 * max(rows[index].box.height, rows[index + 1].box.height)
        }
    }

    /// How far down the next row is; nil when it isn't under this one.
    private static func distance(_ rows: [Row], below index: Int) -> CGFloat? {
        guard index + 1 < rows.count, rows[index].isPlaced, rows[index + 1].isPlaced else { return nil }
        let row = rows[index], next = rows[index + 1]
        guard row.sharesColumn(with: next), next.box.midY < row.box.minY + row.box.height / 4,
              row.hasSameSize(as: next) else { return nil }
        return row.box.midY - next.box.midY
    }

    // MARK: - Which breaks go

    /// What takes the place of the break after a row, the last one of its
    /// paragraph so far; nil when it stays.
    private func joint(after index: Int, in paragraph: Paragraph, isWord: (String) -> Bool) -> Joint? {
        let row = rows[index], next = rows[index + 1]
        guard row.isPlaced, next.isPlaced else { return nil }
        let isInsideParagraph = paragraph.lines.count > 1
        guard isFollowed[index] else {
            // Running text goes on at the top of the next column.
            let isNextColumn = next.box.minY > row.box.maxY && !row.sharesColumn(with: next)
            return isInsideParagraph && isNextColumn && next.startsLowercase
                ? Joint(paragraph.text, next.text, isWord: isWord) : nil
        }
        let isInsideLink = paragraph.text.lastWord.isLink && !next.firstWord.isLink
        guard !startsItem(index + 1), isInsideLink || !row.isEntry(with: next) else { return nil }
        let column = Column(self, around: index)
        let joint = Joint(paragraph.text, next.text, isAtEdge: column.room(after: index) < column.unit,
                          breaksWords: column.breaksWords, spacesScripts: spacesScripts, isWord: isWord)
        if row.endsWithHyphen { return joint }
        // One word a line is a list, unless it is a long link, and columns of
        // less than 16 letters hold labels.
        guard isInsideParagraph || isInsideLink || row.text.contains(where: { $0 == " " || $0.isUnspaced }) else {
            return nil
        }
        guard column.characters >= 16 else { return nil }
        // With room for the next word, the layout had no reason to break.
        guard !column.hasRoom(after: index) else { return nil }

        // Centered rows start anywhere.
        let step = column.isCentered ? 0 : column.isRightToLeft ? row.box.maxX - next.box.maxX
            : next.box.minX - row.box.minX
        if step > 1.5 * column.unit {
            // Further in: the rest of a list item, or a new paragraph.
            return row.marker != nil ? joint : nil
        }
        if step < -1.5 * column.unit, isInsideParagraph || row.marker != nil {
            // Only the indented first line of a paragraph has the next one
            // further out.
            return nil
        }

        let goesOn: Bool
        if next.canStartAnew {
            // A name or a new sentence in the middle of a text, or an entry.
            goesOn = column.earlyRows == 0 && (column.fullRows > 0 || column.isAmongText || column.capitalizesNouns)
        } else if column.characters < 32 {
            // Menu entries are as wide as a narrow column of text, but they
            // don't go on in lowercase or have punctuation inside.
            goesOn = column.earlyRows == 0
                && (next.startsLowercase ? !row.startsLowercase || column.fullRows > 1 : column.isPunctuated)
        } else {
            goesOn = column.fullRows > column.earlyRows
        }
        return goesOn ? joint : nil
    }

    /// Whether the row starts a list item. A dash or a number can also be a
    /// part of the text that happened to wrap in front of it.
    private func startsItem(_ index: Int) -> Bool {
        guard let marker = rows[index].marker else { return false }
        switch marker {
        case .bullet:
            return true
        case .dash:
            return rows[index - 1].endsSentence || rows.indices.contains { $0 != index && rows[$0].marker == marker }
        case .ordinal(let number, let isLetter, let sign):
            // "A. Weber" is a name.
            return rows[index - 1].endsSentence || number <= 1 && !(isLetter && sign == ".")
                || rows[..<index].contains { $0.marker == .ordinal(number - 1, isLetter: isLetter, sign: sign) }
        }
    }

    /// The rows around a break, as far as they follow each other, and the
    /// space their text had.
    private struct Column {
        private let joiner: OCRLineJoiner
        private let breaks: Range<Int>
        private let left: CGFloat, right: CGFloat
        let width: CGFloat
        /// The width of an average character.
        let unit: CGFloat
        let isRightToLeft: Bool, isCentered: Bool
        /// Whether running text stands above or below the rows.
        let isAmongText: Bool
        var characters: CGFloat { width / unit }

        init(_ joiner: OCRLineJoiner, around index: Int) {
            self.joiner = joiner
            let near = max(0, index - 4)...min(joiner.rows.count - 1, index + 5)
            var first = index, last = index + 1
            while first > near.lowerBound, joiner.isFollowed[first - 1] { first -= 1 }
            while last < near.upperBound, joiner.isFollowed[last] { last += 1 }
            breaks = first..<last
            let own = joiner.rows[first...last], row = joiner.rows[index]
            // Not each row's own: a justified line is stretched.
            let unit = own.map(\.unit).sorted()[own.count / 2]
            self.unit = unit
            let isRightToLeft = row.text.isRightToLeft
            self.isRightToLeft = isRightToLeft
            let pairs = zip(own, own.dropFirst())
            isCentered = pairs.allSatisfy { abs($0.box.midX - $1.box.midX) < unit }
                && pairs.contains { abs($0.box.minX - $1.box.minX) > 1.5 * unit }

            // Two rows don't tell how wide the text can get, and rows that all
            // start in uppercase could be entries. The paragraphs around them
            // tell both.
            var others: [Int] = []
            if own.count < 3 || own.dropFirst().allSatisfy(\.canStartAnew) {
                func start(_ row: Row) -> CGFloat { isRightToLeft ? row.box.maxX : row.box.minX }
                others = near.filter {
                    let other = joiner.rows[$0]
                    return !(first...last).contains($0) && other.isPlaced && other.hasSameSize(as: row)
                        && abs(start(other) - start(row)) < 1.5 * unit
                }
            }
            isAmongText = others.contains { joiner.isFollowed[$0] && joiner.rows[$0 + 1].startsLowercase }
            let boxes = own.map(\.box) + others.map { joiner.rows[$0].box }
            left = boxes.map(\.minX).min()!
            right = boxes.map(\.maxX).max()!
            width = isCentered ? boxes.map(\.width).max()! : right - left
        }

        /// The space left at the end of a row.
        func room(after index: Int) -> CGFloat {
            let box = joiner.rows[index].box
            return isCentered ? width - box.width : isRightToLeft ? box.minX - left : right - box.maxX
        }

        /// Whether the first word of the next row would have fit there.
        func hasRoom(after index: Int) -> Bool {
            room(after: index) > joiner.rows[index + 1].firstWordWidth * 1.1 + 1.5 * unit
        }

        /// Rows without room, unless what comes next could also be a new
        /// sentence or entry.
        var fullRows: Int { breaks.filter { !hasRoom(after: $0) && !joiner.rows[$0 + 1].canStartAnew }.count }

        /// Rows that end early without a reason, as entries do. The end of a
        /// sentence or a list item is a reason, and so is a heading.
        var earlyRows: Int {
            breaks.filter { index in
                let isFirst = index == 0 || !joiner.isFollowed[index - 1] || joiner.rows[index - 1].endsSentence
                return hasRoom(after: index) && !joiner.rows[index].endsSentence && !joiner.startsItem(index + 1)
                    && !(isFirst && joiner.rows[index + 1].canStartAnew)
            }.count
        }

        /// Whether a sentence or a part of one ends inside of a row.
        var isPunctuated: Bool {
            joiner.rows[breaks.lowerBound...breaks.upperBound].contains { $0.text.dropLast().contains { "，、。？！,.;?!،؛؟।".contains($0) } }
        }

        /// As in German, where many rows start in uppercase.
        var capitalizesNouns: Bool { joiner.rows[breaks].contains(where: \.capitalizesNouns) }

        /// Whether the text breaks after any character, which Korean can. Then
        /// no row has room for one more.
        var breaksWords: Bool {
            let full = breaks.filter { !hasRoom(after: $0) }
            return full.count > 2 && full.allSatisfy { room(after: $0) < 2.5 * unit }
        }
    }
}

// MARK: - A row

private nonisolated struct Row {
    let raw: String
    let text: String
    let box: CGRect
    /// Whether it is somewhere in the picture. An empty line isn't.
    let isPlaced: Bool
    /// The width of an average character.
    let unit: CGFloat
    let firstWord: String
    let firstWordWidth: CGFloat
    let marker: Marker?
    let startsLowercase: Bool
    /// Uppercase or a number: a new sentence, a name, or an entry of a list.
    let canStartAnew: Bool
    let endsSentence: Bool, endsWithHyphen: Bool
    let capitalizesNouns: Bool

    init(_ line: OCRTextLine) {
        raw = line.text
        let text = line.text.trimmingCharacters(in: .whitespaces)
        self.text = text
        box = line.frame ?? .zero
        isPlaced = !box.isEmpty && !text.isEmpty
        unit = box.width / max(1, Self.width(of: text))
        marker = Marker(text)
        firstWord = text.firstWord
        firstWordWidth = unit * Self.width(of: firstWord)

        let first = text.first { $0.isLetter || $0.isNumber }
        startsLowercase = first?.isLowercase == true
        canStartAnew = first?.isUppercase == true || first?.digit != nil
        let last = text.last { !"\"'”’»«)]）」』】".contains($0) }
        endsSentence = last.map { ".!?…:。！？：؟۔।".contains($0) } == true
        endsWithHyphen = text.last.map { Joint.hyphens.contains($0) } == true && text.dropLast().last?.isLetter == true
        let words = text.split(separator: " ").dropFirst()
        let capitalized = words.filter { $0.first?.isUppercase == true }.count
        capitalizesNouns = capitalized >= 2 && capitalized * 5 <= words.count * 2
    }

    /// Whether the two look like entries of a list, lines of code or what a
    /// command printed. Those often start both with a label, or alike, or have
    /// signs that text hardly has. Two lines of a text can start with the same
    /// word, but hardly with more in common.
    func isEntry(with next: Row) -> Bool {
        firstWord.isLabel && next.firstWord.isLabel || text.looksLikeCode && next.text.looksLikeCode
            || text.commonPrefix(with: next.text).count > 8
    }

    func sharesColumn(with other: Row) -> Bool {
        min(box.maxX, other.box.maxX) - max(box.minX, other.box.minX) > min(box.width, other.box.width) / 2
    }

    /// Compares the width of the letters: boxes hug them, so the heights of
    /// equal lines differ a lot. A justified line is stretched up to the edge of
    /// the column, as far as the word that didn't fit is long, and a short line
    /// can't tell.
    func hasSameSize(as other: Row) -> Bool {
        let (wide, narrow) = unit > other.unit ? (self, other) : (other, self)
        let isStretched = wide.box.width / narrow.unit - wide.box.width / wide.unit < 20
            && wide.box.minX < narrow.box.minX + 4 * narrow.unit && wide.box.maxX > narrow.box.maxX - narrow.unit
        let isShort = min(wide.box.width / wide.unit, narrow.box.width / narrow.unit) < 8
        return wide.unit < 1.3 * narrow.unit || isStretched || isShort
    }

    /// In half ems, about the width of an average letter, as the system font
    /// draws the text. Most fonts come close to its proportions.
    private static func width(of text: String) -> CGFloat {
        let attributes = [kCTFontAttributeName: CTFontCreateUIFontForLanguage(.system, 20, nil)!] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 10
    }
}

/// What a list item starts with.
private nonisolated enum Marker: Equatable {
    case bullet
    case dash(Character)
    /// A number, or the place of a letter in the alphabet, and the sign after it.
    case ordinal(Int, isLetter: Bool, sign: Character)

    init?(_ text: String) {
        guard let first = text.first else { return nil }
        if "•◦▪▫●○■□◆◇▶►▸‣⁃・※✓✔✗☐☑☒①②③④⑤⑥⑦⑧⑨⑩".contains(first) {
            self = .bullet
            return
        }
        if "-–—*+>·".contains(first) {
            self = .dash(first)
            return
        }
        // 1. 2) (3) 4- a) 5、 （六）
        let body = text.drop { "(（".contains($0) }.prefix(5)
        guard let end = body.firstIndex(where: { ".)-、）．".contains($0) }) else { return nil }
        let label = body[..<end], sign = body[end], after = body[end...].dropFirst().first
        guard !label.isEmpty, "、）．".contains(sign) || after == nil || after == " " else { return nil }
        let digits = label.compactMap(\.digit)
        if digits.count == label.count, digits.count <= 3 {
            self = .ordinal(digits.reduce(0) { $0 * 10 + $1 }, isLetter: false, sign: sign)
        } else if label.count == 1, let letter = label.lowercased().unicodeScalars.first?.value, (97...122).contains(letter) {
            self = .ordinal(Int(letter) - 96, isLetter: true, sign: sign)
        } else if label.allSatisfy({ "一二三四五六七八九十".contains($0) }) {
            self = .bullet
        } else {
            return nil
        }
    }
}

// MARK: - What takes the place of a break

private nonisolated struct Joint {
    var dropsHyphen = false
    var needsSpace = true

    /// Hyphen-minus, hyphen, soft hyphen.
    static let hyphens = "-\u{2010}\u{AD}"

    /// `isAtEdge` is whether the first line fills the column to its last
    /// character.
    init(_ before: String, _ right: String, isAtEdge: Bool = false, breaksWords: Bool = false, spacesScripts: Bool = false,
         isWord: (String) -> Bool) {
        let left = before.trimmedEnd
        guard let last = left.last, let first = right.first else { return }
        let start = left.lastWord, end = String(right.prefix { $0 != " " })
        let isAttached = start.count > 1  // to a word, unlike a dash between two

        if Self.hyphens.contains(last), isAttached {
            // "Vor- und Nachteile": two words share an ending.
            let conjunctions = ["and", "or", "to", "und", "oder", "bis", "et", "ou", "y", "o", "e", "en", "of", "och", "og", "eller"]
            needsSpace = conjunctions.contains(end)
            dropsHyphen = !needsSpace && first.isLowercase && Self.divides(start, end, isWord)
        } else if "/–—".contains(last), isAttached {
            needsSpace = false
        } else if start.isAddress, isAtEdge, end.contains(where: { !$0.isLetter }) || start == left {
            needsSpace = false
        } else if last.isCJK || first.isCJK {
            // Some writers put a space between Chinese and Latin characters.
            needsSpace = spacesScripts && (last.isLatinOrDigit || first.isLatinOrDigit)
        } else if last.isUnspaced, first.isUnspaced {
            needsSpace = false
        } else if last.isHangul, first.isHangul {
            // Most breaks are inside a word then, and a missing space is easier
            // to read than one in the middle of a word.
            needsSpace = !breaksWords
        }
    }

    /// Whether the hyphen only divides a word at the end of the line. It can
    /// also be a part of the word ("well-known") or of an address.
    private static func divides(_ start: String, _ end: String, _ isWord: (String) -> Bool) -> Bool {
        guard start.last != "\u{AD}" else { return true }
        let left = start.dropLast(), right = end.trimmingCharacters(in: .punctuationCharacters)
        guard !(left + right).contains(where: { "/@_.".contains($0) || $0.isNumber }) else { return false }
        let halves = [String(left.drop { !$0.isLetter }), String(right.prefix { $0.isLetter })]
        return isWord(halves.joined()) || !halves.allSatisfy(isWord)
    }
}

// MARK: - Characters

private nonisolated extension Character {
    private func isIn(_ ranges: ClosedRange<UInt32>...) -> Bool {
        guard let value = unicodeScalars.first?.value else { return false }
        return ranges.contains { $0.contains(value) }
    }

    /// The value of a digit of any script. 一 is a number too, but starts any word.
    var digit: Int? { unicodeScalars.first?.properties.generalCategory == .decimalNumber ? wholeNumberValue : nil }
    /// Chinese characters, kana and the full-width signs used with them.
    var isCJK: Bool {
        isIn(0x2E80...0x312F, 0x31C0...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF)
    }
    var isHangul: Bool { isIn(0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF) }
    /// Scripts without spaces between words, where a line can break nearly
    /// anywhere: also Thai, Lao, Burmese and Khmer.
    var isUnspaced: Bool { isCJK || isIn(0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF) }
    var isLatinOrDigit: Bool { isIn(0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F) }
}

private nonisolated extension String {
    var trimmedStart: String { String(drop(while: \.isWhitespace)) }
    var trimmedEnd: String { String(self[..<(lastIndex { !$0.isWhitespace }.map(index(after:)) ?? startIndex)]) }

    /// Up to the first space, or in a script without spaces as the system
    /// divides it, together with the signs that can't start a line.
    var firstWord: String {
        guard first?.isUnspaced == true else { return String(prefix { $0 != " " }) }
        var end = endIndex
        enumerateSubstrings(in: startIndex..., options: .byWords) { _, _, wordAndSigns, stop in
            end = wordAndSigns.upperBound
            stop = true
        }
        return String(self[..<end])
    }
    var lastWord: String { String(self[(lastIndex(of: " ").map(index(after:)) ?? startIndex)...]) }

    var isLink: Bool { contains("://") || hasPrefix("www.") }
    /// A link or a path, or a piece of one.
    var isAddress: Bool { isLink || filter { $0 == "/" }.count >= 2 }

    /// A word that entries start with. In a text it is seldom the first of a
    /// line, and hardly of two in a row.
    var isLabel: Bool {
        contains { ":/\\_=@#$%&*~|<>".contains($0) }  // "Anna:", a time, a path
            || dropLast().contains { ".,".contains($0) }  // a file, a version
            || filter { $0 == "-" }.count > 1  // a date, "drwxr-xr-x"
            || contains { $0.digit != nil } && contains(where: \.isLetter)  // the id of a commit
    }

    /// An assignment, a block, a statement or a call: "load(path)".
    var looksLikeCode: Bool {
        contains { "{}=".contains($0) } || hasSuffix(";")
            || zip(self, dropFirst()).contains { $0.isLetter && $1 == "(" }
    }

    var isRightToLeft: Bool {
        let letters = unicodeScalars.filter { $0.properties.isAlphabetic }
        return letters.filter { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) }.count * 2 > letters.count
    }

    /// Whether somewhere a space stands between a Chinese or Japanese
    /// character and a Latin one.
    var spacesLatinInCJK: Bool {
        zip(self, zip(dropFirst(), dropFirst(2))).contains { before, rest in
            rest.0 == " " && (before.isCJK && rest.1.isLatinOrDigit || before.isLatinOrDigit && rest.1.isCJK)
        }
    }
}
