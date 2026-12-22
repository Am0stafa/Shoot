import AVFoundation
import Speech

/// Transcribes a recording's audio on this Mac with Apple's speech
/// recognizer. Audio never leaves the device: recognition is refused when
/// on-device support is unavailable for the current language.
enum VideoCaptionTranscriber {
    /// The rest is a UUID. `ScratchDirectoryCleaner` looks for what a crash left.
    nonisolated static let folderPrefix = "macshot-captions-"

    enum TranscriptionError: LocalizedError {
        case notAuthorized, unavailable, noAudio, exportFailed
        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return L("Speech recognition is turned off for macshot in System Settings › Privacy & Security.")
            case .unavailable:
                return L("On-device speech recognition isn't available for your language on this Mac.")
            case .noAudio: return L("This recording has no audio to transcribe.")
            case .exportFailed: return L("The recording's audio could not be read.")
            }
        }
    }

    /// Recognition runs on chunks: long requests are less reliable and a
    /// chunk boundary only risks splitting one word.
    static let chunkDuration: Double = 50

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

    /// The user's language when the recognizer supports it, else the system's.
    private static func makeRecognizer() -> SFSpeechRecognizer? {
        SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()
    }

    static func transcribe(asset: AVAsset, lease: TemporaryMediaLease) async throws -> Transcript {
        defer { withExtendedLifetime(lease) {} }
        guard try await authorize() else { throw TranscriptionError.notAuthorized }
        let recognizer = makeRecognizer()
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }
        guard !(try await asset.load(.tracks)).filter({ $0.mediaType == .audio }).isEmpty else {
            throw TranscriptionError.noAudio
        }
        let duration = try await asset.load(.duration).seconds
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString,
                                                                                   isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hold = ScratchHold(folder: folder)
        defer { withExtendedLifetime(hold) {} }
        var transcript = Transcript(words: [], language: recognizer.locale.identifier)
        var start = 0.0
        var index = 0
        while start < duration - 0.05 {
            try Task.checkCancellation()
            let length = min(chunkDuration, duration - start)
            let url = folder.appendingPathComponent("chunk-\(index).m4a")
            try await exportAudio(asset: asset, range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                                   duration: CMTime(seconds: length, preferredTimescale: 600)),
                                  to: url)
            if let chunk = try await recognize(url: url, recognizer: recognizer) {
                transcript.words += chunk.map {
                    CaptionTimeline.Word(text: $0.text, start: $0.start + start, end: $0.end + start)
                }
            } else {
                transcript.unrecognized.append((start, start + length))
            }
            start += length
            index += 1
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

    private static func exportAudio(asset: AVAsset, range: CMTimeRange, to url: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscriptionError.exportFailed
        }
        session.outputURL = url
        session.outputFileType = .m4a
        session.timeRange = range
        await session.export()
        guard session.status == .completed else { throw session.error ?? TranscriptionError.exportFailed }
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
