import AVFoundation
import Speech

/// `SpeechAnalyzer`, the recognizers macOS 26 brought. They run on this Mac only
/// and ask for no permission; what they need is a model per language, which macOS
/// downloads and shares between apps.
@available(macOS 26.0, *)
nonisolated enum AnalyzerSpeech {
    typealias Transcript = VideoCaptionTranscriber.Transcript

    // MARK: Models

    static func languages() async -> (transcriber: SpeechSupport.Languages, dictation: SpeechSupport.Languages) {
        var transcriber = SpeechSupport.Languages()
        if SpeechTranscriber.isAvailable {
            transcriber = .init(known: await SpeechTranscriber.supportedLocales, installed: await SpeechTranscriber.installedLocales)
        }
        return (transcriber, .init(known: await DictationTranscriber.supportedLocales, installed: await DictationTranscriber.installedLocales))
    }

    static func install(_ engine: SpeechEngine, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await reserve(engine.locale)
        let module: any SpeechModule = engine.kind == .dictation ? dictation(engine.locale) : transcriber(engine.locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
        let download = Download(progress: request.progress)
        let watch = request.progress.observe(\.fractionCompleted) { shown, _ in progress(shown.fractionCompleted) }
        defer { watch.invalidate() }
        try await withTaskCancellationHandler {
            try await request.downloadAndInstall()
        } onCancel: {
            download.progress.cancel()
        }
    }

    private struct Download: @unchecked Sendable { let progress: Progress }

    /// macOS keeps a model as long as some app has its language reserved. An app
    /// may reserve a few; the first one makes room.
    private static func reserve(_ locale: Locale) async throws {
        let reserved = await AssetInventory.reservedLocales
        guard !reserved.contains(where: { SpeechSupport.isSame($0, locale) }) else { return }
        if reserved.count >= AssetInventory.maximumReservedLocales, let first = reserved.first {
            await AssetInventory.release(reservedLocale: first)
        }
        try await AssetInventory.reserve(locale: locale)
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
    }

    private static func dictation(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
                             attributeOptions: [.audioTimeRange])
    }

    // MARK: Listening

    static func transcribe(_ sound: SpeechSound, with engine: SpeechEngine,
                           heard: @escaping @Sendable ([CaptionTimeline.Word], Double) -> Void) async throws -> Transcript {
        try await reserve(engine.locale)
        let words: [CaptionTimeline.Word]
        if engine.kind == .dictation {
            let module = dictation(engine.locale)
            words = try await listen(to: sound, with: module, module.results, as: .dictation, heard: heard) {
                Phrase(text: $0.text, range: $0.range, isFinal: $0.isFinal)
            }
        } else {
            let module = transcriber(engine.locale)
            words = try await listen(to: sound, with: module, module.results, as: .transcriber, heard: heard) {
                Phrase(text: $0.text, range: $0.range, isFinal: $0.isFinal)
            }
        }
        return Transcript(words: words, language: engine.locale.identifier)
    }

    private struct Phrase { let text: AttributedString, range: CMTimeRange, isFinal: Bool }

    private static func listen<Results: AsyncSequence & Sendable>(
        to sound: SpeechSound, with module: any SpeechModule, _ results: Results, as hearing: SpeechAligner.Hearing,
        heard: @escaping @Sendable ([CaptionTimeline.Word], Double) -> Void, phrase: @escaping @Sendable (Results.Element) -> Phrase
    ) async throws -> [CaptionTimeline.Word] {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw VideoCaptionTranscriber.TranscriptionError.unavailable
        }
        let progress = Listening(from: sound.range?.lowerBound ?? 0, heard: heard)
        let input = try Input(SpeechSoundReader(sound, sampleRate: Int(format.sampleRate)), format: format, progress: progress)
        let analyzer = SpeechAnalyzer(modules: [module])
        return try await withTaskCancellationHandler {
            async let phrases: Void = {
                for try await result in results { progress.add(phrase(result)) }
            }()
            do {
                if let end = try await analyzer.analyzeSequence(input) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
            try await phrases
            try Task.checkCancellation()
            if let error = input.source.error { throw error }
            let voice = SpeechAligner.voiced(input.source.reader.levels)
            return progress.placed(SpeechAligner.align(progress.words, to: voice, hearing: hearing))
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    // MARK: The sound going in

    /// The sound, handed over as the recognizer asks for it.
    private struct Input: AsyncSequence, Sendable {
        typealias Element = AnalyzerInput

        final class Source: @unchecked Sendable {
            let reader: SpeechSoundReader
            let progress: Listening
            private let own: AVAudioFormat
            /// Nil when the recognizer takes the samples as they are.
            private let converter: AVAudioConverter?
            private(set) var error: Error?

            init(_ reader: SpeechSoundReader, format: AVAudioFormat, progress: Listening) throws {
                guard let own = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false) else {
                    throw SpeechSoundError.unreadable
                }
                self.reader = reader
                self.progress = progress
                self.own = own
                converter = own == format ? nil : AVAudioConverter(from: own, to: format)
                if own != format, converter == nil { throw SpeechSoundError.unreadable }
            }

            func next() -> AnalyzerInput? {
                do {
                    let start = CMTime(value: CMTimeValue(reader.position), timescale: CMTimeScale(reader.sampleRate))
                    guard let samples = try reader.next() else { return nil }
                    progress.reached(reader.duration > 0 ? Double(reader.position) / Double(reader.sampleRate) / reader.duration : 1)
                    return AnalyzerInput(buffer: try buffer(of: samples), bufferStartTime: start)
                } catch {
                    self.error = error
                    return nil
                }
            }

            private func buffer(of samples: [Float]) throws -> AVAudioPCMBuffer {
                let count = AVAudioFrameCount(samples.count)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: own, frameCapacity: count), let target = buffer.floatChannelData?[0] else {
                    throw SpeechSoundError.unreadable
                }
                samples.withUnsafeBufferPointer { target.update(from: $0.baseAddress!, count: samples.count) }
                buffer.frameLength = count
                guard let converter else { return buffer }
                guard let converted = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: count) else {
                    throw SpeechSoundError.unreadable
                }
                try converter.convert(to: converted, from: buffer)
                return converted
            }
        }

        struct Iterator: AsyncIteratorProtocol {
            let source: Source
            mutating func next() async -> AnalyzerInput? { source.next() }
        }

        let source: Source

        init(_ reader: SpeechSoundReader, format: AVAudioFormat, progress: Listening) throws {
            source = try Source(reader, format: format, progress: progress)
        }

        func makeAsyncIterator() -> Iterator { Iterator(source: source) }
    }

    // MARK: The words coming out

    /// Keeps what was heard and reports it a few times a second: the sound is
    /// read on one thread, and the words come in on another.
    private final class Listening: @unchecked Sendable {
        private let start: Double
        private let heard: @Sendable ([CaptionTimeline.Word], Double) -> Void
        private let lock = NSLock()
        /// Held while `heard` runs, so that news come one at a time and in order.
        private let reporting = NSLock()
        private var hearing = SpeechHearing()
        private var share = 0.0
        private var lastReport = -Double.infinity

        /// - Parameter start: Where in its file the sound begins.
        init(from start: Double, heard: @escaping @Sendable ([CaptionTimeline.Word], Double) -> Void) {
            self.start = start
            self.heard = heard
        }

        var words: [CaptionTimeline.Word] { lock.withLock { hearing.words } }

        func placed(_ words: [CaptionTimeline.Word]) -> [CaptionTimeline.Word] {
            words.map { .init(text: $0.text, start: $0.start + start, end: $0.end + start) }
        }

        func add(_ phrase: Phrase) {
            let runs = phrase.text.runs.map { run in
                SpeechHearing.Run(text: String(phrase.text[run.range].characters), time: run.audioTimeRange.flatMap(Self.seconds))
            }
            guard let range = Self.seconds(phrase.range) else { return }
            report { $0.hearing.add(runs, over: range, isFinal: phrase.isFinal) }
        }

        func reached(_ share: Double) { report { $0.share = min(1, share) } }

        private func report(_ change: (Listening) -> Void) {
            lock.withLock { change(self) }
            // Whoever is at it already says it all, or the next one will.
            guard reporting.try() else { return }
            defer { reporting.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            let news: ([CaptionTimeline.Word], Double)? = lock.withLock {
                guard now - lastReport > 0.2 else { return nil }
                lastReport = now
                return (hearing.words, share)
            }
            if let news { heard(placed(news.0), news.1) }
        }

        private static func seconds(_ range: CMTimeRange) -> ClosedRange<Double>? {
            guard range.isValid, range.start.isNumeric, range.end.isNumeric, range.end >= range.start else { return nil }
            return range.start.seconds...range.end.seconds
        }
    }
}
