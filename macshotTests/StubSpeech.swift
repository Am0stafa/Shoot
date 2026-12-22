import Foundation

/// Stands in for the recognizers of macOS, which need models and permissions.
/// It says what a test tells it to.
final class StubSpeech: SpeechServices, @unchecked Sendable {
    private let lock = NSLock()
    private var state = State()

    private struct State {
        var support: SpeechSupport
        var words: [String: [Word]] = [:]
        var unrecognized: [String: [(Double, Double)]] = [:]
        var failures: [SpeechEngine.Kind: Error] = [:]
        var downloadFailure: Error?
        var isHeld = false
        var asked: [String] = []

        init() {
            let english = [Locale(identifier: "en_US")]
            support = SpeechSupport(transcriber: .init(known: english, installed: english), dictation: .init(known: english, installed: english))
        }
    }

    /// The languages it knows; English, unless a test says otherwise.
    var languages: SpeechSupport {
        get { lock.withLock { state.support } }
        set { lock.withLock { state.support = newValue } }
    }

    /// Everything it was asked to do, in order.
    var asked: [String] { lock.withLock { state.asked } }

    /// While true, whatever it does goes on until it is cancelled.
    var isHeld: Bool {
        get { lock.withLock { state.isHeld } }
        set { lock.withLock { state.isHeld = newValue } }
    }

    /// What is said in a file, or in one of its tracks ("Recording.mp4#1").
    func say(_ words: [Word], in file: String, unrecognized: [(Double, Double)] = []) {
        lock.withLock { state.words[file] = words; state.unrecognized[file] = unrecognized }
    }

    func fail(_ kind: SpeechEngine.Kind, with error: Error?) { lock.withLock { state.failures[kind] = error } }
    func failDownloads(with error: Error?) { lock.withLock { state.downloadFailure = error } }

    static func name(_ sound: SpeechSound) -> String { sound.url.lastPathComponent + (sound.track == 0 ? "" : "#\(sound.track)") }

    // MARK: SpeechServices

    func support() async -> SpeechSupport { languages }

    func isSilent(_ sound: SpeechSound) async throws -> Bool { lock.withLock { state.words[Self.name(sound)] ?? [] }.isEmpty }

    func install(_ engine: SpeechEngine, progress: @escaping @Sendable (Double) -> Void) async throws {
        lock.withLock { state.asked.append("install \(engine.kind) \(engine.locale.identifier)") }
        progress(0.25)
        try await hold()
        if let error = lock.withLock({ state.downloadFailure }) { throw error }
        progress(1)
        lock.withLock {
            if engine.kind == .transcriber { state.support.transcriber.installed.append(engine.locale) } else { state.support.dictation.installed.append(engine.locale) }
        }
    }

    func transcribe(_ sound: SpeechSound, with engine: SpeechEngine, heard: @escaping @Sendable ([Word], Double) -> Void) async throws -> Transcript {
        let name = Self.name(sound)
        let (words, unrecognized, failure) = lock.withLock { () -> ([Word], [(Double, Double)], Error?) in
            state.asked.append("\(engine.kind) \(engine.locale.identifier) \(name)" + (sound.range.map { " \($0.lowerBound)-\($0.upperBound)" } ?? ""))
            return (state.words[name] ?? [], state.unrecognized[name] ?? [], state.failures[engine.kind])
        }
        if let failure { throw failure }
        for count in 1...max(1, words.count) {
            heard(Array(words.prefix(count)), Double(count) / Double(max(1, words.count)))
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try await hold()
        return Transcript(words: words, language: engine.locale.identifier, unrecognized: unrecognized)
    }

    private func hold() async throws {
        while isHeld { try await Task.sleep(nanoseconds: 2_000_000) }
    }
}

extension CaptionTimeline.Word {
    /// Words that follow each other, each as long.
    static func spoken(_ text: String, from start: Double, each length: Double = 0.4) -> [CaptionTimeline.Word] {
        text.split(separator: " ").enumerated().map { .init(text: String($1), start: start + Double($0) * length, end: start + Double($0 + 1) * length) }
    }
}
