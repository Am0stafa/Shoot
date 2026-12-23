import AVFoundation
import Speech

/// Transcribes a recording's audio on this Mac with Apple's speech
/// recognizer. Audio never leaves the device: recognition is refused when
/// on-device support is unavailable for the current language.
///
/// This is `SFSpeechRecognizer`, for systems before macOS 26 and languages the
/// recognizers there don't know (`SpeechSupport`).
enum VideoCaptionTranscriber {
    /// The rest is a UUID. `ScratchDirectoryCleaner` looks for what a crash left.
    nonisolated static let folderPrefix = "macshot-captions-"

    enum TranscriptionError: LocalizedError {
        case notAuthorized, unavailable
        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return L("Speech recognition is turned off for macshot in System Settings › Privacy & Security.")
            case .unavailable:
                return L("On-device speech recognition isn't available for your language on this Mac.")
            }
        }
    }

    /// Recognition runs on chunks: long requests are less reliable and a
    /// chunk boundary only risks splitting one word.
    nonisolated static let chunkDuration: Double = 50

    /// What the recognizer heard.
    nonisolated struct Transcript: Sendable {
        /// Words with source-asset times.
        var words: [CaptionTimeline.Word]
        /// Locale identifier ("en-US") of the language the words are in.
        var language: String?
        /// Source ranges of chunks the recognizer gave up on: they hold no
        /// words even if someone spoke, so they are not silence.
        var unrecognized: [(Double, Double)] = []
    }

    /// How a chunk ended without a final result.
    nonisolated enum ChunkFailure: Equatable {
        /// Confirmed silence: an empty chunk.
        case noSpeech
        /// Neither words nor confirmed silence.
        case unrecognized
    }

    /// 1110 is "no speech detected". 203 ("Retry") comes back for silence too,
    /// but just as well for audio the recognizer failed on, so a chunk that
    /// ends with it is not known to be silent. Anything else is an error.
    nonisolated static func chunkFailure(forErrorCode code: Int) -> ChunkFailure? {
        switch code {
        case 1110: return .noSpeech
        case 203: return .unrecognized
        default: return nil
        }
    }

    /// The language asked for. The recognizer finds the closest variant itself,
    /// and for the user's own language also another one they use.
    private static func makeRecognizer(for language: Locale) -> SFSpeechRecognizer? {
        SFSpeechRecognizer(locale: language) ?? (SpeechSupport.isSame(language, SpeechSupport.systemLanguage) ? SFSpeechRecognizer() : nil)
    }

    /// - Parameter heard: Everything heard so far, and how far it got, 0 to 1.
    static func transcribe(_ sound: SpeechSound, in language: Locale,
                           heard: @escaping @Sendable ([CaptionTimeline.Word], Double) -> Void) async throws -> Transcript {
        let recognizer = makeRecognizer(for: language)
        // Asking for a permission that would be of no use helps nobody.
        guard let recognizer, recognizer.supportsOnDeviceRecognition else { throw TranscriptionError.unavailable }
        guard try await authorize() else { throw TranscriptionError.notAuthorized }
        guard recognizer.isAvailable else { throw TranscriptionError.unavailable }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString,
                                                                                   isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hold = ScratchHold(folder: folder)
        defer { withExtendedLifetime(hold) {} }
        var transcript = Transcript(words: [], language: recognizer.locale.identifier)
        let begin = sound.range?.lowerBound ?? 0
        let chunks = try await SystemSpeech.leaving { try SpeechChunks(sound, length: chunkDuration, folder: folder) }
        while let chunk = try await SystemSpeech.leaving({ try chunks.next() }) {
            try Task.checkCancellation()
            let start = begin + chunk.start
            if let words = try await recognize(url: chunk.url, recognizer: recognizer) {
                transcript.words += words.map {
                    CaptionTimeline.Word(text: $0.text, start: $0.start + start, end: $0.end + start)
                }
            } else {
                transcript.unrecognized.append((start, start + chunk.length))
            }
            try? FileManager.default.removeItem(at: chunk.url)
            heard(transcript.words, chunks.duration > 0 ? min(1, (chunk.start + chunk.length) / chunks.duration) : 1)
        }
        return transcript
    }

    private static func authorize() async throws -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
            }
        @unknown default: return false
        }
    }

    /// The chunk's words, or nil when the recognizer gave up on it.
    private static func recognize(url: URL, recognizer: SFSpeechRecognizer) async throws -> [CaptionTimeline.Word]? {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if #available(macOS 13.0, *) { request.addsPunctuation = true }
        let holder = RecognitionTaskHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[CaptionTimeline.Word]?, Error>) in
                var finished = false
                holder.task = recognizer.recognitionTask(with: request) { result, error in
                    guard !finished else { return }
                    if let result, result.isFinal {
                        finished = true
                        let words = result.bestTranscription.segments.map {
                            CaptionTimeline.Word(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
                        }
                        continuation.resume(returning: words)
                    } else if let error {
                        finished = true
                        switch chunkFailure(forErrorCode: (error as NSError).code) {
                        case .noSpeech: continuation.resume(returning: [])
                        case .unrecognized: continuation.resume(returning: nil)
                        case nil: continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            holder.task?.cancel()
        }
    }

    nonisolated private final class RecognitionTaskHolder: @unchecked Sendable {
        var task: SFSpeechRecognitionTask?
    }
}
