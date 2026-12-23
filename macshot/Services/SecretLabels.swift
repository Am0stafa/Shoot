import CoreGraphics
import Foundation

/// A secret's name in one place and its value in another: a form, a page of
/// settings, a table, a request in a browser's tools. The value alone says
/// nothing, so what stands beside or below a name has to look like one, and not
/// like a button, a type, the next setting or a sentence.
nonisolated enum SecretLabels {
    typealias Line = SensitiveTextDetector.Line
    typealias Match = SensitiveTextDetector.Match

    static func matches(in lines: [Line], kinds: Set<SensitiveTextDetector.Kind>) -> [Match] {
        guard kinds.contains(.secretAssignment) || kinds.contains(.bearer) else { return [] }
        var page = Page(lines)
        return page.cells.indices.flatMap { index -> [Match] in
            let label = Label(page.cells[index].text)
            let kind = label?.kind ?? .secretAssignment
            guard kinds.contains(kind) else { return [] }
            let found = label.map { page.values(of: $0, at: index) }
                ?? page.passwordOfAccount(at: index).map { [(index, $0)] } ?? []
            return found.map { Match(lineIndex: page.cells[$0.cell].line, kind: kind, range: $0.range) }
        }
    }

    // MARK: - Places

    /// How sure it is that what stands in a place is a value.
    private enum Certainty: Int, Comparable {
        /// Beside or below a name: only what looks like a secret is one.
        case possible
        /// Alone beside it in its row: any single word.
        case alone
        /// Further down a column that has one already: any lowercase words.
        case likely
        /// After a colon, or in a table under its head.
        case certain

        static func < (lhs: Certainty, rhs: Certainty) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The text of a page, a table's rows divided at the lines drawn between their
    /// cells. Vision reads such a row in one piece or in several, and drops most of
    /// those lines.
    private struct Page {
        struct Cell {
            let line: Int
            let text: Substring
            /// Whether there is such a line beside it.
            let isFramed: Bool
        }

        private(set) var cells: [Cell] = []
        /// Each cell as a line of its own, to look around from there.
        private var places: [Line] = []
        /// The cells from the bottom up with the heights of their middles, to find the
        /// close ones without looking at all.
        private var order: [Int] = []
        private var middles: [CGFloat] = []
        private var rows: [Int: [Int]] = [:]
        /// Where a column is called "Value", as Vault prints it.
        private var valueHeads: [CGRect] = []

        init(_ lines: [Line]) {
            for (index, line) in lines.enumerated() where SecretContinuation.isUsable(line.bounds) {
                var parts = line.text.split(omittingEmptySubsequences: false, whereSeparator: isSeparator)
                let isFramed = parts.count > 1
                // The frame around the table.
                if isFramed, parts.first?.allSatisfy(\.isWhitespace) == true { parts.removeFirst() }
                if isFramed, parts.last?.allSatisfy(\.isWhitespace) == true { parts.removeLast() }
                let width = line.bounds.width / CGFloat(max(1, line.text.count))
                for part in parts {
                    let start = isFramed ? line.text.distance(from: line.text.startIndex, to: part.startIndex) : 0
                    cells.append(Cell(line: index, text: part, isFramed: isFramed))
                    let bounds = CGRect(x: line.bounds.minX + CGFloat(start) * width, y: line.bounds.minY,
                                        width: CGFloat(max(1, part.count)) * width, height: line.bounds.height)
                    places.append(Line(text: String(part), bounds: bounds))
                    if part.count < 12, part.trimmingCharacters(in: .whitespaces).lowercased() == "value" { valueHeads.append(bounds) }
                }
            }
            order = places.indices.sorted { places[$0].bounds.midY < places[$1].bounds.midY }
            middles = order.map { places[$0].bounds.midY }
        }

        /// The cells whose middle is at most `distance` above or below that of this one.
        private func close(to index: Int, within distance: CGFloat) -> ArraySlice<Int> {
            func position(of height: CGFloat) -> Int {
                var low = 0, high = middles.count
                while low < high {
                    let middle = (low + high) / 2
                    if middles[middle] < height { low = middle + 1 } else { high = middle }
                }
                return low
            }
            let height = places[index].bounds.midY
            return order[position(of: height - distance)..<position(of: (height + distance).nextUp)]
        }

        /// The cells beside each other, this one included, from the left.
        private mutating func row(of index: Int) -> [Int] {
            if let row = rows[index] { return row }
            let bounds = places[index].bounds
            let row = close(to: index, within: bounds.height)
                .filter { $0 == index || PIIRedactionPlanner.sameRow(places[$0].bounds, bounds) }
                .sorted { places[$0].bounds.minX < places[$1].bounds.minX }
            rows[index] = row
            return row
        }

        private func neighbor(of index: Int, down: Bool, within gaps: CGFloat) -> Int? {
            let near = Array(close(to: index, within: places[index].bounds.height * (gaps + 1.5)))
            guard let here = near.firstIndex(of: index) else { return nil }
            return SecretContinuation.neighbor(of: here, down: down, in: near.map { places[$0] }, within: gaps).map { near[$0] }
        }

        private func isAligned(_ index: Int, _ other: Int) -> Bool {
            SecretContinuation.sameColumn(places[index].bounds, places[other].bounds)
        }

        /// The cell of the same column in the next row down, and whether a rule stands
        /// between them. The spaces are gone from a row that was read in one piece, so
        /// in a table with lines the cells are counted.
        private mutating func below(_ index: Int) -> (cell: Int, isRuled: Bool)? {
            let row = row(of: index), isFramed = row.contains { cells[$0].isFramed }
            for start in isFramed ? [index] + row : [index] {
                guard var next = neighbor(of: start, down: true, within: 2.5) else { continue }
                let isRuled = isRule(cells[next].text)
                if isRuled {
                    guard let after = neighbor(of: next, down: true, within: 2.5) else { continue }
                    next = after
                }
                let nextRow = self.row(of: next)
                if nextRow.count == row.count, isFramed || isRuled || nextRow.contains(where: { cells[$0].isFramed }),
                   let column = row.firstIndex(of: index) { return (nextRow[column], isRuled) }
                if start == index, !isRuled { return (next, isRuled) }
                let x = places[index].bounds.minX
                if let aligned = nextRow.filter({ isAligned($0, index) })
                    .min(by: { abs(places[$0].bounds.minX - x) < abs(places[$1].bounds.minX - x) }) { return (aligned, isRuled) }
            }
            return nil
        }

        /// Whether no row of the same table stands above it.
        private mutating func isInFirstRow(_ index: Int) -> Bool {
            var above = neighbor(of: index, down: false, within: 2.5)
            if let rule = above, isRule(cells[rule].text) { above = neighbor(of: rule, down: false, within: 2.5) }
            guard let above else { return true }
            let count = row(of: above).count
            let startsThere = abs(places[above].bounds.minX - places[index].bounds.minX) < places[index].bounds.height
            return count < 2 || count != row(of: index).count && !startsThere
        }

        /// Whether the cells beside it are names as well: the head of a table. The next
        /// row has as many, divided by lines or below each other. All the names of a
        /// database are identifiers, and in a list of settings the name comes first.
        private mutating func isHead(_ index: Int) -> Bool {
            let row = row(of: index)
            guard let column = row.firstIndex(of: index), let below = below(index)?.cell else { return false }
            let nextRow = self.row(of: below), next = column + 1 < row.count ? cells[row[column + 1]].text : nil
            if next.map(PlainSecret.isType) == true { return false }
            if cells[index].isFramed { return nextRow.count == row.count }
            if row.count > 1, row.allSatisfy({ cells[$0].text.range(of: identifier, options: .regularExpression) != nil }) { return true }
            return column > 0 && next.map(PlainSecret.isState) != true && nextRow.count == row.count
                && zip(row, nextRow).allSatisfy { isAligned($0, $1) }
        }

        private func isUnderValue(_ index: Int) -> Bool {
            let bounds = places[index].bounds
            return valueHeads.contains { $0.minY > bounds.midY && SecretContinuation.sameColumn($0, bounds) }
        }

        mutating func values(of label: Label, at index: Int) -> [(cell: Int, range: Range<String.Index>)] {
            let bounds = places[index].bounds, row = row(of: index)
            // Beside it. Some windows put a value at their other edge.
            if let next = row.first(where: { places[$0].bounds.midX > bounds.maxX }),
               places[next].bounds.minX - bounds.maxX < bounds.height * 60,
               let range = label.value(in: cells[next].text, label.isOpen || isUnderValue(next) ? .certain
                   : row.count == 2 ? .alone : .possible) {
                return [(next, range)]
            }
            // Below it: one value, or all of them under the head of a column.
            let isColumn = !label.isOpen && row.count > 1
            let isFirst = !label.isOpen && isInFirstRow(index)
            var isTable = isFirst && isHead(index)
            var found: [(cell: Int, range: Range<String.Index>)] = []
            var current = index, misses = 0
            while found.count < 200, let (next, isRuled) = below(current) {
                current = next
                let text = cells[next].text
                if isRuled { isTable = isFirst }
                let isCertain = label.isOpen && found.isEmpty || isTable && [.password, .phrase].contains(label.content)
                let range = label.value(in: text, isCertain ? .certain : isColumn && !found.isEmpty ? .likely : .possible)
                if let range { found.append((next, range)) }
                misses = range == nil ? misses + 1 : 0
                // The words of a passphrase can fill more than one line, and the next
                // name starts a column of its own.
                guard range != nil && (isTable || label.content == .phrase)
                        || isColumn && misses < 4 && (range != nil || Label(text) == nil) && self.row(of: next).count > 1
                else { break }
            }
            return found
        }

        /// `password hunter2` next to `login jane` in a .netrc, and `PASS: hunter2`
        /// next to `USER: jane`, where the name alone could be a test's result.
        func passwordOfAccount(at index: Int) -> Range<String.Index>? {
            let text = String(cells[index].text)
            func matches(_ regex: NSRegularExpression?, _ text: String) -> NSTextCheckingResult? {
                regex?.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count))
            }
            for (password, account) in passwordsOfAccounts {
                guard let match = matches(password, text), let range = Range(match.range(at: 1), in: text),
                      !PlainSecret.isState(text[range]) else { continue }
                let isBesideAccount = [true, false].contains { down in
                    neighbor(of: index, down: down, within: 1.5)
                        .map { matches(account, places[$0].text) != nil } ?? false
                }
                guard isBesideAccount else { continue }
                let start = cells[index].text.startIndex
                return cells[index].text.index(start, offsetBy: text.distance(from: text.startIndex, to: range.lowerBound))
                    ..< cells[index].text.index(start, offsetBy: text.distance(from: text.startIndex, to: range.upperBound))
            }
            return nil
        }
    }

    private static func isSeparator(_ character: Character) -> Bool { "|│┃".contains(character) }

    private static func hasContent(_ text: some StringProtocol) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    /// The line under a head. Vision reads some dashes as 一.
    private static func isRule(_ text: some StringProtocol) -> Bool {
        text.count >= 3 && text.allSatisfy { "-─━═=+┼├┤┬┴╪╞╡–—一ー_ :".contains($0) }
    }

    /// Vision can see a letter in the line beside one.
    private static let identifier = #"^\s*(?:\S\s+)?[a-z][a-z0-9_]*(?:\s+\S)?\s*$"#

    private static let passwordsOfAccounts = [
        (#"^\s*password\s+(\S+)\s*$"#, #"^\s*(?:machine|login|user|account|default)(?:\s+\S+)*\s*$"#),
        (#"^\W*PASS\s*:\s*(\S.*?)\s*$"#, #"^\W*(?:USER(?:NAME)?|LOGIN|E-?MAIL|ACCOUNT|HOST|SERVER)\s*:"#),
    ].map { (try? NSRegularExpression(pattern: $0), try? NSRegularExpression(pattern: $1)) }

    // MARK: - Labels

    /// A line that is a secret's name, or ends in one.
    private struct Label {
        enum Content { case password, phrase, key, authorization, cookie }

        let content: Content
        /// Ends in a colon or an equals sign, so that a value has to follow.
        let isOpen: Bool
        /// As on a form, or `DB_PASSWORD` in a list of settings: a lowercase word
        /// beside it is its value, and not more code.
        private let isWritten: Bool

        var kind: SensitiveTextDetector.Kind { content == .authorization ? .bearer : .secretAssignment }

        init?(_ line: Substring) {
            var text = line.trimmingCharacters(in: .whitespaces)
            // The line beside a name in a table, read as a letter.
            if text.range(of: #"^\S{4,} [\[\]Il¡]$"#, options: .regularExpression) != nil { text.removeLast(2) }
            guard text.count >= 2, text.count <= 80, let regex = Self.pattern,
                  let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else { return nil }
            func has(_ group: Int) -> Bool { match.range(at: group).location != NSNotFound }
            let contents: [Content] = [.phrase, .password, .password, .authorization, .cookie, .key]
            // An option in a list of arguments has its value in the next one.
            isOpen = has(8) || text.range(of: #"^\W*--[\w\-]+["',]*$"#, options: .regularExpression) != nil
            // After a comma comes the next name of a list, unless it is one of those
            // or `"name": "DB_PASSWORD",`.
            guard let group = (1...6).first(where: has), group != 3 || isOpen,
                  // "Show password" is a button, not a name.
                  isOpen || text.range(of: Self.action, options: [.regularExpression, .caseInsensitive]) == nil,
                  !has(7) || isOpen || text.range(of: #"name["']?\s*[:=]"#, options: [.regularExpression, .caseInsensitive]) != nil
            else { return nil }
            content = contents[group - 1]
            let isVariable = text.range(of: #"^\W*[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\W*$"#, options: .regularExpression) != nil
            isWritten = isVariable || text.first { $0.isLetter }?.isUppercase == true && !text.contains("_")
        }

        /// Up to four words before the name: "jane@db1's password:". The short
        /// names need a sign after them.
        private static let pattern = try? NSRegularExpression(
            pattern: #"^\W*(?:name["']?\s*[:=]\s*["']?|key>)?(?:[\w.@'’\-]+\s+){0,4}[\w.@\-]*?(?:((?:pass|seed|recovery)[ _\-]?phrase)"#
                + #"|((?<!1)"# + PlainSecret.password + #"|(?<=[_.])pass)|((?<![a-z])(?:pass|pwd?))|(?<![\w\-])(authorization)"#
                + #"|(?<![\w\-])((?:set-)?cookie)|("# + PlainSecret.key + #"))["'”’]?(,)?\??\s*(?:\*|\([^)]{1,24}\))?"#
                + #"\s*([:=：]\s*[|>]?[\-+]?|</key>)?$"#,
            options: [.caseInsensitive])

        private static let action = #"^\W*(?:forgot|lost|reset|show|hide|change|save|remember|copy|generate|create|update|requires?|uses?"#
            + #"|delete|remove|add|manage|view|edit|has|no|without)\b"#

        // MARK: - Values

        /// The part of a line that can be this label's value.
        func value(in line: Substring, _ certainty: Certainty) -> Range<String.Index>? {
            // `= hunter2` beside `password`, `value: hunter2` below
            // `name: DB_PASSWORD`, `<string>hunter2</string>` below `<key>password</key>`.
            let line = line[(line.range(of: #"^\s*-\s+"#, options: .regularExpression)?.upperBound ?? line.startIndex)...]
            let sign = line.range(of: #"^\s*(?:["']?value["']?\s*:|[:=](?=\s)|<string>)"#, options: [.regularExpression, .caseInsensitive])
            var rest = line[(sign?.upperBound ?? line.startIndex)...]
            if let end = rest.range(of: "</string>") { rest = rest[..<end.lowerBound] }
            func isPart(_ character: Character) -> Bool { !character.isWhitespace && !isSeparator(character) }
            guard let first = rest.firstIndex(where: isPart), let last = rest.lastIndex(where: isPart) else { return nil }
            let text = rest[first...last]
            guard text.count >= 3, hasContent(text), accepts(text, sign == nil ? certainty : .certain) else { return nil }
            return first..<rest.index(after: last)
        }

        private func accepts(_ text: Substring, _ certainty: Certainty) -> Bool {
            func matches(_ pattern: String, _ options: String.CompareOptions = []) -> Bool {
                text.range(of: pattern, options: options.union(.regularExpression)) != nil
            }
            let words = text.split(whereSeparator: \.isWhitespace)
            let isLowercase = text.allSatisfy { $0.isLowercase || $0.isWhitespace }
            switch content {
            case .cookie: return matches(#"^[\w.\-]+=\S"#)
            case .authorization:
                guard let scheme = words.first?.lowercased(), Self.schemes.contains(scheme), words.count > 1 else {
                    return words.count == 1 && text.count >= 12 && SensitiveTextDetector.looksRandom(text)
                }
                return words[1].last == "=" || SensitiveTextDetector.looksRandom(text[words[1].startIndex...])
            case .phrase where words.count > 5:
                // No button and no other setting has that many words.
                return words.count <= 24 && (certainty == .certain || isLowercase) && text.last != "."
            default: break
            }
            guard !PlainSecret.isNoValue(text) else { return false }
            if certainty == .certain, matches(Self.quoted) { return true }
            guard !PlainSecret.isState(text), certainty == .certain || !PlainSecret.isNeighbor(text), !isLabel(text, certainty),
                  !matches(Self.otherSetting), !matches(Self.prompt) else { return false }
            switch (content, words.count) {
            case (.key, 1):
                return certainty == .certain ? text.count >= 4 : text.count >= 8 && SensitiveTextDetector.looksRandom(text)
            case (.key, _):
                // Vision can see spaces in it.
                let random = words.filter { $0.count >= 8 && SensitiveTextDetector.looksRandom($0) }
                return random.reduce(0) { $0 + $1.count } * 2 > text.count
            case (_, 1) where certainty == .certain || PlainSecret.looksChosen(text) || matches(Self.wordsWithDashes):
                return true
            case (.phrase, _):
                return isLowercase || certainty == .certain && text.last != "."
            case (_, 1):
                return isLowercase && isWritten || certainty > .possible && (isLowercase || isWritten)
            default:
                return words.count <= 4 && !matches(Self.note, .caseInsensitive)
                    && (isLowercase && certainty > .alone
                        || words.contains { certainty == .certain ? PlainSecret.hasDigitOrSign($0) : PlainSecret.looksChosen($0) })
            }
        }

        /// Another name. A lowercase one after a colon can be a password: `mypassword`.
        private func isLabel(_ text: Substring, _ certainty: Certainty) -> Bool {
            guard let label = Label(text) else { return false }
            return certainty < .certain || label.isOpen || label.isWritten || text.contains(where: \.isWhitespace)
        }

        private static let schemes: Set<String> = ["basic", "bearer", "token", "apikey", "digest", "negotiate", "ntlm", "aws4-hmac-sha256"]
        private static let quoted = #"^["'“‘`][^"'“”‘’`]+["'”’`],?$"#
        private static let wordsWithDashes = #"^[a-z]+(?:[\-_.][a-z]+){2,}$"#
        /// `name: value`, a name alone, an address, a path, an element.
        private static let otherSetting = #"^["']?[A-Za-z_][\w .\-/]{0,40}["']?\s*(?:[:：](?:\s|$)|=\s*[^\s=])|^[a-z]+://|^(?:~/|/[\w.\-]+/)"#
            + #"|^</?\w+/?>$|[⌘⌥⇧⌃]"#
        /// `$ ls`, `bash-5.2$ ls`, `jane@mac ~ % ls`: what comes after `Password:` in a terminal.
        private static let prompt = #"^[\w.\-@:~/]*[$%#>❯➜](?:\s|$)|^\[?[\w.\-]+@[\w.\-]+\s\S+\s?[$%#>❯➜](?:\s|$)"#
        /// "Changed 3 days ago", "At least 12 characters", "22 December 2026", "(2 rows)"
        private static let note = #"\b(?:ago|days?|weeks?|months?|years?|hours?|minutes?|char(?:acter)?s?|digits?|letters?|times|rows?"#
            + #"|attempts?|am|pm|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|sec|records?|results?|entries|\d+ of \d+"#
            + #"|\d{1,4}[/.\-]\d{1,2}[/.\-]\d{1,4})\b"#
    }
}
