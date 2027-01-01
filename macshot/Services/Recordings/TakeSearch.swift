import Foundation

/// Finds takes by name or by date, however the date is written: "demo",
/// "22 december", "tuesday", "2026-12-22", "yesterday".
nonisolated struct TakeSearch: Sendable {
    private let words: [String]
    private let dateFormats: [DateFormatter]
    private let locale: Locale

    init(_ query: String, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
        self.locale = locale
        words = Self.plain(query, locale).split(whereSeparator: \.isWhitespace).map(String.init)
        func formatter(_ change: (DateFormatter) -> Void) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            change(formatter)
            return formatter
        }
        dateFormats = [
            formatter { $0.dateStyle = .full; $0.timeStyle = .short },
            formatter { $0.dateStyle = .medium; $0.timeStyle = .none },
            formatter { $0.dateStyle = .short; $0.timeStyle = .none },
            // Today and yesterday, by name.
            formatter { $0.dateStyle = .medium; $0.timeStyle = .none; $0.doesRelativeDateFormatting = true },
            // The way dates are written in file names.
            formatter { $0.locale = Locale(identifier: "en_US_POSIX"); $0.dateFormat = "yyyy-MM-dd" },
        ]
    }

    var isEmpty: Bool { words.isEmpty }

    /// Whether every word is in the take's name or its date. A name can hold
    /// it anywhere; in a date it has to begin something, or "2" would find
    /// every take of the year.
    func matches(name: String, date: Date?) -> Bool {
        guard !words.isEmpty else { return true }
        let name = Self.plain(name, locale)
        let dates = date.map { date in dateFormats.map { Self.plain($0.string(from: date), locale) } } ?? []
        return words.allSatisfy { word in name.contains(word) || dates.contains { Self.begins(word, in: $0) } }
    }

    private static func plain(_ text: String, _ locale: Locale) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }

    private static func begins(_ word: String, in text: String) -> Bool {
        var rest = text.startIndex..<text.endIndex
        while let found = text.range(of: word, range: rest) {
            if found.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: found.lowerBound)]
            // Chinese and Japanese write no spaces between the parts of a date.
            if !before.isLetter && !before.isNumber || before.isLetter != (word.first?.isLetter ?? false) { return true }
            rest = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }
}
