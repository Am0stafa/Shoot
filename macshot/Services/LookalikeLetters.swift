import Foundation

/// In a token Vision takes a letter for one of another alphabet that looks the same
/// now and then (`к3y-9f22` with a Cyrillic к), and a zero with a stroke for an `Ø`.
/// The rules know Latin letters and digits only, and would stop right there.
nonisolated enum LookalikeLetters {

    /// The text with the letters that were meant. Every UTF-16 unit keeps its place,
    /// so a range in one text is a range in the other.
    static func latin(_ text: String) -> String {
        guard !text.utf8.allSatisfy({ $0 < 0x80 }) else { return text }
        var units = Array(text.utf16)
        for word in units.indices.split(whereSeparator: { units[$0] <= 0x20 || units[$0] == 0xA0 }) {
            // Words of other languages have none of these, or no digits.
            let hasDigit = word.contains { (0x30...0x39).contains(units[$0]) }
            let hasLatin = hasDigit || word.contains { (0x41...0x5A).contains(units[$0]) || (0x61...0x7A).contains(units[$0]) }
            for index in word {
                if let letter = hasLatin ? letters[units[index]] ?? (hasDigit ? marked[units[index]] : nil) : nil { units[index] = letter }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Cyrillic, then Greek.
    private static let letters = table("АВЕЅІЈКМНОРСТУҮХЬаеѕіјкорсуүхһԁԛԝь" + "ΑΒΕΖΗΙΚΜΝΟΡΤΥΧαικνορυχ",
                                       "ABESIJKMHOPCTYYXbaesijkopcyyxhdqwb" + "ABEZHIKMNOPTYXaikvopux")
    private static let marked = table("ØøΘθЗзбłŁąĄęĘ†", "0000336lLaAeEt")

    private static func table(_ seen: String, _ meant: String) -> [UInt16: UInt16] {
        Dictionary(zip(seen.utf16, meant.utf16), uniquingKeysWith: { first, _ in first })
    }
}
