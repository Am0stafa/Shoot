import Foundation

/// The user's choices for automatic redaction.
enum RedactionPreferences {
    typealias Kind = SensitiveTextDetector.Kind

    // MARK: - What to look for

    static let typesKey = "redactTypeChoices"

    static var enabledKinds: Set<Kind> { Set(Kind.allCases.filter { isEnabled($0) }) }

    static func isEnabled(_ kind: Kind) -> Bool {
        if let choice = choices[kind.rawValue] { return choice }
        return olderChoice(for: kind) ?? kind.isOnByDefault
    }

    static func setEnabled(_ enabled: Bool, for kind: Kind) {
        var choices = self.choices
        choices[kind.rawValue] = enabled
        UserDefaults.standard.set(choices, forKey: typesKey)
    }

    /// Only the kinds the user has changed, so that later changes to the
    /// defaults still reach everyone else.
    private static var choices: [String: Bool] {
        let stored = UserDefaults.standard.dictionary(forKey: typesKey) ?? [:]
        return stored.compactMapValues { $0 as? Bool }
    }

    /// The first eleven kinds have had two other homes: a list of those that
    /// were on, and later a key for each. The menu wrote to the keys while
    /// redaction kept reading the list, so unchecking a type did nothing.
    private static func olderChoice(for kind: Kind) -> Bool? {
        guard ["email", "phone", "ssn", "credit_card", "cvv", "expiry", "ipv4", "aws_key", "secret_assignment",
               "hex_key", "bearer"].contains(kind.rawValue) else { return nil }
        if let choice = UserDefaults.standard.object(forKey: kind.rawValue) as? Bool { return choice }
        let list = UserDefaults.standard.array(forKey: "enabledRedactTypes") as? [String]
        return list.map { $0.contains(kind.rawValue) }
    }

    // MARK: - How to cover it

    static let coverKey = "autoRedactCensorMode"

    /// Apart from the censor tool's own mode: someone who pixelates by hand for
    /// the look of it must not get pixelated passwords.
    static var cover: CensorMode {
        get { (UserDefaults.standard.object(forKey: coverKey) as? Int).flatMap(CensorMode.init(rawValue:)) ?? .solid }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: coverKey) }
    }
}
