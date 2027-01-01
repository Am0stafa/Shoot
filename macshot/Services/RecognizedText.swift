import AppKit
import NaturalLanguage

/// The text and QR codes found in a picture.
struct OCRScanResult: Sendable {
    let lines: [OCRTextLine]
    let qrCodes: [QRCodePayload]

    /// Whether recognized text is shown and copied with the lines of each
    /// paragraph on one line. The text recognition window and Settings share
    /// this choice.
    static var joinsLines: Bool {
        get { UserDefaults.standard.bool(forKey: "ocrJoinLines") }
        set { UserDefaults.standard.set(newValue, forKey: "ocrJoinLines") }
    }

    /// The text as the text recognition window shows it, else the QR codes.
    var copyText: String {
        let text = RecognizedText(lines: lines, joinsLines: Self.joinsLines).text
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        return qrCodes.map(\.value).joined(separator: "\n")
    }
}

/// Recognized text the user can edit, on the lines of the picture or with the
/// lines of each paragraph joined.
struct RecognizedText: Equatable {
    var text: String
    /// The lines of the picture.
    private var lines: [OCRTextLine]
    /// What the lines were joined to; nil while the text is on its own lines.
    private var paragraphs: [OCRLineJoiner.Paragraph]?

    init(lines: [OCRTextLine], joinsLines: Bool) {
        self.lines = lines
        text = lines.map(\.text).joined(separator: "\n")
        self.joinsLines = joinsLines
    }

    /// Switching keeps what the user changed in the text.
    var joinsLines: Bool {
        get { paragraphs != nil }
        set {
            guard newValue != joinsLines else { return }
            if let paragraphs {
                text = Self.split(text, joinedFrom: lines, as: paragraphs)
                self.paragraphs = nil
            } else {
                lines = Self.lines(of: text, editedFrom: lines)
                let joined = OCRLineJoiner.paragraphs(lines, isWord: Self.dictionary(for: text))
                text = joined.map(\.text).joined(separator: "\n")
                paragraphs = joined
            }
        }
    }

    /// Whether the Mac's dictionary of the text's language has a word.
    private static func dictionary(for text: String) -> (String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let language = recognizer.dominantLanguage?.rawValue
        return { word in
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                                inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    // MARK: - What the user changed

    /// The lines as the user left them. A changed line keeps its place in the
    /// picture; one that was added has none, so its breaks stay.
    private static func lines(of text: String, editedFrom lines: [OCRTextLine]) -> [OCRTextLine] {
        let new = text.components(separatedBy: "\n")
        return zip(new, origins(of: new, in: lines.map(\.text))).map { text, origin in
            OCRTextLine(text: text, frame: origin.flatMap { lines[$0].frame })
        }
    }

    /// The joined text with its breaks back in. A paragraph the user changed
    /// stays on one line.
    private static func split(_ text: String, joinedFrom lines: [OCRTextLine], as paragraphs: [OCRLineJoiner.Paragraph]) -> String {
        let new = text.components(separatedBy: "\n")
        return zip(new, origins(of: new, in: paragraphs.map(\.text))).map { text, origin in
            guard let origin, paragraphs[origin].text == text else { return text }
            return lines[paragraphs[origin].lines].map(\.text).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// Which of the old lines each new line was. Between two that stayed the
    /// same, as many new lines as old ones are the same lines, changed.
    private static func origins(of new: [String], in old: [String]) -> [Int?] {
        var removed = Set<Int>(), added = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var result = [Int?](repeating: nil, count: new.count)
        var from = 0, to = 0
        while from < old.count || to < new.count {
            let gone = (from..<old.count).prefix { removed.contains($0) }
            let come = (to..<new.count).prefix { added.contains($0) }
            if gone.count == come.count {
                for (old, new) in zip(gone, come) { result[new] = old }
            }
            (from, to) = (gone.endIndex, come.endIndex)
            if from < old.count, to < new.count { result[to] = from }
            (from, to) = (from + 1, to + 1)
        }
        return result
    }
}
