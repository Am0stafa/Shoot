import Foundation

/// The pattern and planner tests name kinds by their stored names, and pass nil
/// for the kinds that are on by default.
extension SensitiveTextDetector {
    init(types: [String]?) {
        self.init(kinds: types.map { Set($0.compactMap(Kind.init(rawValue:))) } ?? Self.defaultKinds)
    }
}

extension SensitiveTextDetector.Match {
    var type: String { kind.rawValue }
}

extension AutoRedactor {
    static func sensitiveMatches(
        in text: String, enabledTypes: [String]?
    ) -> [(name: String, range: Range<String.Index>)] {
        SensitiveTextDetector(types: enabledTypes).matches(in: text).map { ($0.type, $0.range) }
    }

    static func containsSensitiveText(_ text: String) -> Bool {
        !sensitiveMatches(in: text, enabledTypes: nil).isEmpty
    }
}

extension PIIRedactionPlanner {
    static func matches(in lines: [Line], enabledTypes: [String]?) -> [Match] {
        SensitiveTextDetector(types: enabledTypes).matches(in: lines)
    }
}
