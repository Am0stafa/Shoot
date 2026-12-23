import Foundation
import Speech

/// What transcribing takes from macOS. Tests put a stand-in here: the real thing
/// needs models and permissions.
nonisolated protocol SpeechServices: Sendable {
    typealias Word = CaptionTimeline.Word
    typealias Transcript = VideoCaptionTranscriber.Transcript

    func support() async -> SpeechSupport

    /// Has macOS download the model an engine needs.
    /// - Parameter progress: How much of it is here, 0 to 1. Called from anywhere.
    func install(_ engine: SpeechEngine, progress: @escaping @Sendable (Double) -> Void) async throws

    /// Listens to a sound from beginning to end.
    /// - Parameter heard: Everything heard so far, with times in the sound's file,
    ///   and how far it got, 0 to 1. Called a few times a second, from anywhere but
    ///   one at a time.
    func transcribe(_ sound: SpeechSound, with engine: SpeechEngine, heard: @escaping @Sendable ([Word], Double) -> Void) async throws -> Transcript

    /// Whether there is anything to hear in a sound.
    func isSilent(_ sound: SpeechSound) async throws -> Bool
}

/// The recognizers macOS brings. All of them work on this Mac: no sound leaves it.
nonisolated struct SystemSpeech: SpeechServices {
    func support() async -> SpeechSupport {
        await Task.detached(priority: .userInitiated) {
            var support = SpeechSupport()
            if #available(macOS 26.0, *) {
                (support.transcriber, support.dictation) = await AnalyzerSpeech.languages()
            }
            let known = Set((support.transcriber.known + support.dictation.known).map(SpeechSupport.language))
            support.classic = SFSpeechRecognizer.supportedLocales().filter {
                !known.contains(SpeechSupport.language($0)) && SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true
            }
            return support
        }.value
    }

    func install(_ engine: SpeechEngine, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26.0, *) else { return }
        try await Self.leaving { try await AnalyzerSpeech.install(engine, progress: progress) }
    }

    func transcribe(_ sound: SpeechSound, with engine: SpeechEngine, heard: @escaping @Sendable ([Word], Double) -> Void) async throws -> Transcript {
        if engine.kind != .classic, #available(macOS 26.0, *) {
            return try await Self.leaving { try await AnalyzerSpeech.transcribe(sound, with: engine, heard: heard) }
        }
        return try await VideoCaptionTranscriber.transcribe(sound, in: engine.locale, heard: heard)
    }

    func isSilent(_ sound: SpeechSound) async throws -> Bool {
        try await Self.leaving {
            let reader = try SpeechSoundReader(sound, sampleRate: 16_000)
            var checked = 0
            while try reader.next() != nil {
                try Task.checkCancellation()
                // Where somebody speaks, the rest needn't be heard: a minute tells, with
                // a few seconds of the one before it.
                guard reader.levels.count - checked >= 6_000 else { continue }
                if !SpeechAligner.voiced(Array(reader.levels[max(0, checked - 500)...])).isEmpty { return false }
                checked = reader.levels.count
            }
            return SpeechAligner.voiced(reader.levels).isEmpty
        }
    }

    /// Does something away from the main thread, and stops waiting for it when it
    /// is cancelled: a download or a model that is just being prepared may not
    /// notice for a long time.
    static func leaving<Result: Sendable>(_ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
        let task = Task.detached(priority: .userInitiated) { try await work() }
        let answer = Answer<Result>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                answer.wait(continuation)
                Task.detached { answer.give(await task.result) }
            }
        } onCancel: {
            task.cancel()
            answer.give(.failure(CancellationError()))
        }
    }

    /// The first answer counts.
    private final class Answer<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Value, Error>?
        private var given: Result<Value, Error>?

        func wait(_ continuation: CheckedContinuation<Value, Error>) {
            let early: Result<Value, Error>? = lock.withLock {
                if given == nil { waiting = continuation }
                return given
            }
            if let early { continuation.resume(with: early) }
        }

        func give(_ result: Result<Value, Error>) {
            let continuation: CheckedContinuation<Value, Error>? = lock.withLock {
                guard given == nil else { return nil }
                given = result
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume(with: result)
        }
    }
}
