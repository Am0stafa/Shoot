import Foundation
import SystemConfiguration

/// Takes everything out of a text that could name the user, a file, an
/// account or a device. It is for text macshot didn't write itself, such as
/// what a system error or a server says, in whatever language.
///
/// It goes by shape and rather removes too much than too little:
/// - whatever stands in quotation marks: macOS quotes the names of files,
///   folders, disks and servers;
/// - links, e-mail and network addresses, paths and file names;
/// - long runs of letters and digits: keys, tokens, identifiers;
/// - the exact `names` it was given, such as the account's and the Mac's.
nonisolated struct PrivateTextScrubber: Sendable {
    var names: [String] = []

    func scrub(_ text: String) -> String {
        Self.shortened(text).components(separatedBy: .newlines)
            .map { removingNames(from: Self.removingShapes(from: Self.removingQuotations(from: $0))) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// A server can answer with any amount of text, and the patterns below take very long for one
    /// without spaces. What is cut off in the middle may have been a name that nothing tells any
    /// more, so its beginning goes too, back to the last pause, as for a file name.
    static func shortened(_ text: String) -> String {
        guard let end = text.index(text.startIndex, offsetBy: longest, limitedBy: text.endIndex), end < text.endIndex else { return text }
        let pause = text[..<end].lastIndex { ":;,<>".contains($0) || $0.isNewline }
        return (pause.map { text[...$0] } ?? "") + " …"
    }
    private static let longest = 1_000

    // MARK: - Quotations

    /// The marks that can end a quotation, by the mark that began it.
    private static let enders: [Character: Set<Character>] = [
        "“": ["”"], "„": ["“", "”"], "”": ["”"], "\"": ["\""],
        "‘": ["’"], "‚": ["‘", "’"], "’": ["’"], "'": ["'"], "`": ["`"],
        "«": ["»"], "»": ["«", "»"], "‹": ["›"], "›": ["‹", "›"],
        "「": ["」"], "『": ["』"], "《": ["》"], "〈": ["〉"],
        "\u{5F4}": ["\u{5F4}", "”"], "\u{5F3}": ["\u{5F3}"],  // the double and the single one of Hebrew
    ]
    private static let marks = Set(enders.keys).union(enders.values.flatMap { $0 })
    /// These are mostly something else, such as an apostrophe: they begin a
    /// quotation only after a space or a sign, and when something ends it.
    private static let rarelyQuotes: Set<Character> = ["'", "’", "`", "\u{5F3}"]
    private static let hebrewMarks: Set<Character> = ["\u{5F4}", "\u{5F3}"]
    /// Words of one letter that are written together with the next one: in, the, and, as, to, from, that.
    private static let hebrewPrefixes: Set<Character> = ["ב", "ה", "ו", "כ", "ל", "מ", "ש"]

    private enum Role { case begins, ends, stray, either }

    /// What stands in quotation marks becomes "…". A quotation that never
    /// ends takes the rest of the text with it.
    static func removingQuotations(from text: String) -> String {
        let characters = Array(text)
        /// Where each mark stands last. Looked up instead of searched for: a server's text can be long.
        var lastPlaces: [Character: Int] = [:]
        for (index, character) in characters.enumerated() where marks.contains(character) { lastPlaces[character] = index }
        guard !lastPlaces.isEmpty else { return text }
        var kept: [Character] = []
        /// The marks that wait for their ends: names hold quotations too.
        var open: [Character] = []
        /// What began the last quotation, and where its "…" ends in `kept`.
        var last: (mark: Character, end: Int)?
        for (index, character) in characters.enumerated() {
            switch role(at: index, in: characters, open: open.last, last: last?.mark, lastPlaces: lastPlaces) {
            case nil:
                if open.isEmpty { kept.append(character) }
            case .begins:
                if open.isEmpty {
                    kept += [character, "…"]
                    last = (character, kept.count)
                }
                open.append(character)
            case .ends:
                open.removeLast()
                if open.isEmpty { kept.append(character) }
            case .stray:
                guard open.isEmpty else { continue }
                // Nothing began it: the name went on after the mark that
                // seemed to end it, as in "5"-screen.png".
                if let last { kept.removeSubrange(last.end...) }
                kept.append(character)
            case .either:
                // The last name went on, or another one begins.
                if let last { kept.removeSubrange(last.end...) }
                open.append(character)
            }
        }
        return String(kept)
    }

    /// The same mark begins a quotation in one language and ends it in
    /// another, so its place decides first: at the start of a word it begins,
    /// at the end of one it ends.
    private static func role(at index: Int, in text: [Character], open: Character?, last: Character?,
                             lastPlaces: [Character: Int]) -> Role? {
        let mark = text[index]
        guard marks.contains(mark) else { return nil }
        let before = text[..<index].last { !isInvisible($0) }
        let after = text[(index + 1)...].first { !isInvisible($0) }
        let startsWord = isEdge(before) && !isEdge(after)
        let endsWord = !isEdge(before) && isEdge(after)
        // Before the apostrophes: behind a Hebrew letter ׳ also quotes Latin names.
        if hebrewMarks.contains(mark), isHebrew(before), isHebrew(after) || rarelyQuotes.contains(mark) && !isEdge(after) {
            return startsHebrewQuotation(at: index, in: text) ? .begins : nil
        }
        // An apostrophe, as in couldn’t. Other scripts put an ending right
        // after a quotation, so only Latin letters count.
        if rarelyQuotes.contains(mark), !isEdge(before), let after, after.isLetter,
           let scalar = after.unicodeScalars.first, scalar.value < 0x250 { return nil }

        let ends = enders[mark] ?? [], canBegin = !ends.isEmpty
        if let open, enders[open]?.contains(mark) == true, !(startsWord && canBegin) { return .ends }

        let isBeforeSpace = after?.isWhitespace ?? true
        let isEnded = !isBeforeSpace && ends.contains { lastPlaces[$0, default: index] > index }
        let canEndLast = open == nil && last.flatMap { enders[$0] }?.contains(mark) == true
        if rarelyQuotes.contains(mark) {
            if isEdge(before), isEnded { return .begins }
            return !isEdge(before) && canEndLast ? .stray : nil
        }
        guard canBegin else { return .stray }
        guard endsWord else { return .begins }
        // It still begins a name with a bracket or a symbol in front, where
        // no space stands before a quotation: 文件“（甲）乙”. But not in 27", 5K.
        guard open == nil, !isBeforeSpace else { return .stray }
        if canEndLast { return isEnded ? .either : .stray }
        return isEnded || !ends.contains(mark) ? .begins : .stray
    }

    private static func isEdge(_ character: Character?) -> Bool {
        guard let character else { return true }
        return character.isWhitespace || character.isPunctuation || character.isSymbol
    }

    /// A sign for the writing direction.
    private static func isInvisible(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .format
    }

    /// Hebrew has these marks inside of words too: דו״ח, צ׳אט. But it also writes short words
    /// together with a quotation: ב״…״. So a mark between two letters begins one only after such
    /// short words, and not before a single letter, as in 15 מ״מ, unless a mark follows that one.
    private static func startsHebrewQuotation(at index: Int, in text: [Character]) -> Bool {
        guard let ends = enders[text[index]],
              text[..<index].reversed().prefix(while: \.isLetter).allSatisfy(hebrewPrefixes.contains) else { return false }
        let rest = text[(index + 1)...], isLongWord = rest.prefix(while: \.isLetter).count > 1
        guard let end = rest.firstIndex(where: ends.contains) else {
            return isLongWord && !rarelyQuotes.contains(text[index])
        }
        return isLongWord || end + 1 == text.count || isEdge(text[end + 1])
    }

    private static func isHebrew(_ character: Character?) -> Bool {
        guard let scalar = character?.unicodeScalars.first else { return false }
        return (0x5D0...0x5EA).contains(scalar.value)
    }

    // MARK: - Shapes

    private static let fileExtensions = [
        "png", "apng", "jpe?g", "heic", "heif", "webp", "avif", "gif", "tiff?", "bmp", "ico", "icns", "svg", "pdf",
        "psd", "ai", "eps", "sketch", "fig", "mp4", "mov", "m4v", "webm", "mkv", "avi", "mpe?g", "m4a", "mp3", "wav",
        "aiff?", "aac", "caf", "flac", "ogg", "srt", "vtt", "txt", "md", "rtfd?", "docx?", "xlsx?", "pptx?", "csv",
        "key", "pages", "numbers", "json", "xml", "html?", "plist", "log", "macshot", "mstl", "zip", "dmg", "pkg", "app",
        "webloc", "eml", "ics", "vcf", "raw", "dng", "indd", "epub", "7z", "rar", "bak", "tmp",
    ].joined(separator: "|")

    private static let shapes: [(pattern: NSRegularExpression, replacement: String)] = [
        // https://…, file:///…, s3://…
        (#"\b[a-z][a-z0-9+.-]*:/{1,3}[^\s/]\S*"#, "<link>"),
        (#"\bwww\.\S+"#, "<link>"),
        // Amazon's name for an account, a user or a bucket.
        (#"\barn:\S+"#, "<id>"),
        (#"[^\s@<>(),;:]+@[^\s@<>(),;:]+\.[^\s@<>(),;:]+"#, "<e-mail>"),
        // A path can hold spaces, so nothing says where it ends but the
        // extension of a file. Without one, the rest of the line goes too.
        (#"(?:^|(?<=[\s(\[{<=:,;]))~?/[^\s/](?:.*\.(?:\#(fileExtensions))\b|.*)"#, "<path>"),
        // A file name on its own. It may have begun any number of words
        // earlier, so what stands before it since the last pause goes too.
        (#"[^\s:;,<>]\#(#"[^:;,<>]*"#)\.(?:\#(fileExtensions))\b"#, "<file>"),
        (#"\b\d{1,3}(?:\.\d{1,3}){3}\b"#, "<address>"),
        (#"\b(?:AKIA|ASIA)[A-Z0-9]{8,}\b"#, "<id>"),
        // 20 or more letters and digits with at least one of each, or 40 of
        // either: no word or type name looks like that.
        (#"(?<![\w+=-])(?=[\w+=-]*\d)(?=[\w+=-]*[a-z])[\w+=-]{20,}"#, "<id>"),
        (#"[\w+=-]{40,}"#, "<id>"),
        // Tokens come in pieces: "ya29.a0AfH6…", "header.claims.signature".
        (#"(?:[\w+=-]+\.)*<id>(?:\.(?:<id>|[\w+=-]+))*"#, "<id>"),
    ].map { (try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]), $1) }

    /// "I/O", "N/A" and "MP4/GIF" are words. A longer run with a slash is a
    /// part of a path or a key.
    private static let slashed = try! NSRegularExpression(pattern: #"[^\s<>,;:()]+/[^\s<>,;:()]+"#)

    static func removingShapes(from text: String) -> String {
        var text = text
        for (pattern, replacement) in shapes {
            text = pattern.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        for match in slashed.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text),
                  text[range].split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.count > 3 })
            else { continue }
            text.replaceSubrange(range, with: "<path>")
        }
        return text
    }

    // MARK: - Names

    /// A long name goes wherever it stands, also as part of another word: a
    /// Mac is called "annas-macbook". A short one only as a word of its own,
    /// or "Max" would take a piece out of "maximum".
    private func removingNames(from text: String) -> String {
        var text = text
        for name in Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter({ $0.count > 1 }).sorted(by: { ($0.count, $0) > ($1.count, $1) }) {
            let literal = NSRegularExpression.escapedPattern(for: name)
            let pattern = name.count > 4 ? literal : #"(?<![\p{L}\p{N}])\#(literal)(?![\p{L}\p{N}])"#
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            text = expression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<name>")
        }
        return text
    }

    /// The names of the account and of this Mac, which often is its owner's.
    static let ownNames: [String] = {
        let fullName = NSFullUserName()
        var names = [NSUserName(), fullName] + fullName.split(separator: " ").map(String.init)
        if let computer = SCDynamicStoreCopyComputerName(nil, nil) as String? { names.append(computer) }
        // The name on the network, "annas-macbook.local". Asking Foundation
        // for it can wait for a name server.
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count - 1) == 0 {
            let host = String(cString: buffer)
            names += [host, String(host.prefix { $0 != "." })]
        }
        return names
    }()
}
