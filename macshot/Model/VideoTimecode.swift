import Foundation

/// Times as people type them: "83.5", "1:23.5" or "1:02:03".
nonisolated enum VideoTimecode {
    /// Nil for anything that isn't a time.
    static func seconds(from text: String) -> Double? {
        // Digits of any script, and the decimal comma of half the world.
        let plain = text.trimmingCharacters(in: .whitespaces).map { character -> Character in
            if let digit = character.wholeNumberValue, (0...9).contains(digit) { return Character(String(digit)) }
            return character == "," || character == "٫" ? "." : character
        }
        let parts = String(plain).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            guard part.contains(where: \.isNumber), part.allSatisfy({ $0.isNumber || $0 == "." }), let value = Double(part),
                  // Only what comes last can have a fraction, and 1:75 is no time.
                  index == parts.count - 1 || !part.contains("."), index == 0 || value < 60 else { return nil }
            total = total * 60 + value
        }
        return total.isFinite ? total : nil
    }
}
