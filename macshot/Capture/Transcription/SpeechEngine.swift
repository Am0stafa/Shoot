import Foundation

/// One of the recognizers on this Mac, set to a language. The shape of the
/// choice between them follows dixmcmillan/macshot 16a1a16f.
nonisolated struct SpeechEngine: Sendable, Hashable {
    enum Kind: Sendable {
        /// `SpeechTranscriber` (macOS 26): made for long recordings, and writes
        /// hesitations down, which Remove Pauses looks for.
        case transcriber
        /// `DictationTranscriber` (macOS 26): knows more languages, among them
        /// Arabic.
        case dictation
        /// `SFSpeechRecognizer`, the only one before macOS 26. It needs the
        /// user's permission and tells only when it is asked whether it can work
        /// without a network.
        case classic
    }

    var kind: Kind
    var locale: Locale
    /// macOS has to download the model for this language first.
    var needsModel = false
}

/// The languages the recognizers of this Mac know.
nonisolated struct SpeechSupport: Sendable {
    struct Languages: Sendable {
        var known: [Locale] = []
        /// Those whose model is on this Mac.
        var installed: [Locale] = []
    }

    var transcriber = Languages()
    var dictation = Languages()
    /// Those that work without a network.
    var classic: [Locale] = []

    /// The language this Mac is set to.
    static var systemLanguage: Locale { Locale.preferredLanguages.first.map(Locale.init(identifier:)) ?? .current }

    // MARK: Choosing one

    /// The recognizers to try for a language, the best one first. The last one
    /// needs no download, but may turn out not to know the language.
    func engines(for wanted: Locale) -> [SpeechEngine] {
        var engines: [SpeechEngine] = []
        if #available(macOS 13.0, *) {
            for (kind, languages) in [(SpeechEngine.Kind.transcriber, transcriber), (.dictation, dictation)] {
                guard let locale = Self.closest(to: wanted, in: languages) else { continue }
                engines.append(SpeechEngine(kind: kind, locale: locale, needsModel: !languages.installed.contains { Self.isSame($0, locale) }))
            }
        }
        return engines + [SpeechEngine(kind: .classic, locale: wanted)]
    }

    /// The variant of a language that is closest to the one wanted: its own, else
    /// one that is here already, else the one most people speak. macOS's own
    /// matching picks a different one every time (English in Egypt is Australian,
    /// then Canadian).
    @available(macOS 13.0, *)
    private static func closest(to wanted: Locale, in languages: Languages) -> Locale? {
        // The recognizers call Hong Kong's Cantonese "zh_HK".
        let isCantonese = wanted.language.languageCode?.identifier == "yue" && wanted.language.script?.identifier == "Hant"
        let wanted = isCantonese ? Locale(identifier: "zh_HK") : wanted
        let related = languages.known.filter { $0.language.languageCode == wanted.language.languageCode }
        let sameScript = related.filter { $0.language.script == wanted.language.script }
        let candidates = (sameScript.isEmpty ? related : sameScript).sorted { $0.identifier < $1.identifier }
        let home = home(of: wanted)
        func isHome(_ locale: Locale) -> Bool { locale.region?.identifier == home }
        let installed = candidates.filter { candidate in languages.installed.contains { isSame($0, candidate) } }
        return candidates.first { $0.region == wanted.region } ?? installed.first(where: isHome) ?? installed.first
            ?? candidates.first(where: isHome) ?? candidates.first
    }

    /// Where the variant is spoken that people from a region without one of its
    /// own understand best.
    @available(macOS 13.0, *)
    private static func home(of locale: Locale) -> String? {
        let code = locale.language.languageCode?.identifier ?? ""
        if let region = locale.region {
            let isAmerican = region.identifier == "419" || region.continent?.identifier == "019"
            if code == "es", isAmerican { return "MX" }
            if code == "pt", !isAmerican { return "PT" }
        }
        let tags = Locale.Language(identifier: code + (locale.language.script.map { "-" + $0.identifier } ?? "")).maximalIdentifier
        return tags.split(separator: "-").last.map(String.init)
    }

    /// The recognizers write the same language as "en_US" and "en-US".
    static func isSame(_ a: Locale, _ b: Locale) -> Bool { tag(a) == tag(b) }

    static func tag(_ locale: Locale) -> String { locale.identifier.replacingOccurrences(of: "_", with: "-").lowercased() }

    // MARK: The list to pick from

    /// Every language captions can be made in. What the older recognizer alone
    /// knows is in it when the newer ones don't speak that language at all.
    var all: [Locale] {
        var found: [Locale] = []
        for locale in transcriber.known + dictation.known where !found.contains(where: { Self.isSame($0, locale) }) { found.append(locale) }
        let spoken = Set(found.map(Self.language))
        return found + classic.filter { !spoken.contains(Self.language($0)) }
    }

    static func language(_ locale: Locale) -> Substring { tag(locale).prefix { $0 != "-" } }
}
