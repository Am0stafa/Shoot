import Foundation
import os

/// Makes captions of what is said in an edit: in the recording, and in the
/// voice-overs added to it. What the recording says also tells Remove Pauses
/// where nobody speaks.
@MainActor
final class CaptionTranscription {
    typealias Word = CaptionTimeline.Word
    typealias Transcript = VideoCaptionTranscriber.Transcript

    private unowned let document: VideoEditorDocument
    private let speech: SpeechServices

    init(document: VideoEditorDocument, speech: SpeechServices = SystemSpeech()) {
        self.document = document
        self.speech = speech
    }

    /// Called when anything the panel shows changes.
    var onChange: (() -> Void)?

    // MARK: The language

    static let languageKey = "captionLanguage"

    /// The language captions are made in; nil stands for the one this Mac is set
    /// to. It stays for the next recording.
    var language: Locale? {
        get { UserDefaults.standard.string(forKey: Self.languageKey).flatMap { $0.isEmpty ? nil : Locale(identifier: $0) } }
        set {
            UserDefaults.standard.set(newValue?.identifier, forKey: Self.languageKey)
            onChange?()
        }
    }

    /// What this Mac can do; nil until that is known.
    private(set) var support: SpeechSupport?

    /// Finds out what this Mac can do. Models come and go while the app runs.
    @discardableResult
    func findSupport() async -> SpeechSupport {
        let found = await speech.support()
        support = found
        onChange?()
        return found
    }

    /// The recognizer that would be used, once that is known.
    var engine: SpeechEngine? { support?.engines(for: language ?? SpeechSupport.systemLanguage).first }

    /// What a language is called in the app's own.
    static func name(of language: Locale) -> String {
        Locale(identifier: LanguageManager.shared.resolvedLanguage).localizedString(forIdentifier: language.identifier) ?? language.identifier
    }

    // MARK: Whose words

    /// Which sounds of a recording get captions, where it keeps the microphone
    /// and what the Mac played apart.
    enum Audio: String { case all, microphone, system }

    static let audioKey = "captionAudio"

    /// It stays for the next recording, like the language.
    var audio: Audio {
        get { UserDefaults.standard.string(forKey: Self.audioKey).flatMap(Audio.init) ?? .all }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.audioKey)
            onChange?()
        }
    }

    // MARK: What is going on

    struct Progress {
        enum Stage { case downloading, listening }
        var stage: Stage
        /// How much is done, and of how much.
        var done = 0.0, total = 1.0
        /// What was heard so far.
        var captions: [VideoCaptionSegment] = []

        /// 0 to 1.
        var share: Double { done < total ? done / total : 1 }
    }

    /// While captions are being made.
    private(set) var progress: Progress? { didSet { onChange?() } }

    /// News of an earlier run come too late.
    private var run = UUID()

    /// Called from anywhere.
    nonisolated private func report(_ run: UUID, _ change: @escaping @Sendable (inout Progress) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.run == run, var progress = self.progress else { return }
                change(&progress)
                self.progress = progress
            }
        }
    }

    // MARK: Captions

    /// Listens to what is said in the edit and puts captions of it in place of the
    /// ones there are, as one step to undo.
    /// - Returns: How many there are. When nobody speaks nothing changes.
    func generate() async throws -> Int {
        let run = UUID()
        self.run = run
        progress = Progress(stage: .listening)
        defer { if self.run == run { progress = nil } }
        // Keeps a temporary working copy of the video while it is read.
        let document = document, lease = document.source.lease
        defer { withExtendedLifetime(lease) {} }

        let sources = sources(in: document.project)
        let heard = try await transcripts(of: sources, for: run)
        try Task.checkCancellation()
        // The edit can have changed meanwhile.
        let captions = Self.captions(from: zip(sources, heard).map { ($0.clip, $1.words) }, in: document.project)
        guard !captions.isEmpty else { return 0 }
        document.meanwhile {
            document.edit([.render, .segments]) { $0.captions = captions; $0.look.captions.show = true }
        }
        return captions.count
    }

    /// Something to listen to.
    struct Source {
        let sound: SpeechSound
        /// The voice-over; nil for the recording.
        var clip: VideoAudioClip?
        /// Seconds of it.
        let length: Double
    }

    /// The recording's sounds, or the one that was picked, and every voice-over.
    /// One whose volume is down isn't listened to, and neither is a recording that
    /// was silenced for a voice-over. A video that is all silent still gets captions.
    func sources(in project: VideoProject) -> [Source] {
        let clock = VideoSoundClock(project: project)
        let voiceovers = project.audioClips.filter { $0.kind == .voiceover && $0.volume > 0 && clock.plays($0) != nil }
            .sorted { $0.startTime < $1.startTime }
            .compactMap { clip -> Source? in
                guard let url = document.projectMediaURL(clip.fileName), FileManager.default.fileExists(atPath: url.path) else { return nil }
                return Source(sound: SpeechSound(url: url, range: clip.mediaStart...clip.mediaStart + clip.duration), clip: clip, length: clip.duration)
            }
        var tracks = Array(0..<document.audioTrackCount)
        if tracks.count > 1, audio != .all { tracks = audio == .microphone ? [0] : Array(tracks[1...]) }
        let audible = tracks.filter { ($0 == 0 ? project.audio.microphoneVolume : project.audio.systemVolume) > 0 }
        guard voiceovers.isEmpty || !project.muted && !audible.isEmpty else { return voiceovers }
        return recorded(audible.isEmpty ? tracks : audible) + voiceovers
    }

    private func recorded(_ tracks: [Int]) -> [Source] {
        tracks.map { Source(sound: SpeechSound(url: document.source.mediaURL, track: $0), length: document.duration) }
    }

    /// What was heard, as captions of the recording. Where a voice-over speaks,
    /// its words count and not those under it.
    static func captions(from heard: [(clip: VideoAudioClip?, words: [Word])], in project: VideoProject) -> [VideoCaptionSegment] {
        let clock = VideoSoundClock(project: project)
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        var spokenOver: [VideoCaptionSegment] = []
        for (clip, words) in heard {
            // It can have been removed meanwhile, or moved out of the video.
            guard let clip, let current = project.audioClips.first(where: { $0.id == clip.id }), let plays = clock.plays(current) else { continue }
            // It plays in real time, whatever happens to the recording under it. Its
            // beginning or end can have been trimmed away meanwhile.
            let begin = plays.lowerBound - clock.edit.lowerBound, end = plays.upperBound - clock.edit.lowerBound, shift = begin - current.mediaStart
            let timed = words.filter { $0.end + shift > begin && $0.start + shift < end }
                .map { Word(text: $0.text, start: max($0.start + shift, begin), end: min($0.end + shift, end)) }
            spokenOver += VideoOutputClock.recorded(CaptionSegmenter.captions(from: timed, end: end), in: pieces).captions
        }
        spokenOver.sort { $0.start < $1.start }
        for index in spokenOver.indices.dropLast() where spokenOver[index + 1].start < spokenOver[index].end {
            spokenOver[index].end = spokenOver[index + 1].start
        }
        let turns = SpeechTurns.turns(of: heard.filter { $0.clip == nil }.map(\.words))
        return captions(around: spokenOver.filter { $0.start < $0.end }, of: turns, end: project.sourceDuration)
    }

    /// Fills the gaps between captions with captions of what is said there, each of
    /// a single turn.
    private static func captions(around others: [VideoCaptionSegment], of turns: [[Word]], end: Double) -> [VideoCaptionSegment] {
        let words = turns.enumerated().flatMap { turn, words in words.map { (turn: turn, word: $0) } }
        var result: [VideoCaptionSegment] = []
        var next = 0, reached = CaptionMoment(source: 0)
        for other in others.map(Optional.some) + [nil] {
            let limit = other?.start ?? CaptionMoment(source: .infinity)
            while next < words.count, CaptionMoment(source: words[next].word.start) < reached { next += 1 }
            let first = next
            while next < words.count, CaptionMoment(source: words[next].word.end) <= limit { next += 1 }
            var rest = words[first..<next]
            while let turn = rest.first?.turn {
                let said = rest.prefix { $0.turn == turn }
                rest = rest.dropFirst(said.count)
                result += CaptionSegmenter.captions(from: said.map(\.word), end: min(rest.first?.word.start ?? limit.source, limit.source, end))
            }
            guard let other else { break }
            result.append(other)
            reached = other.end
        }
        return result
    }

    // MARK: Pauses

    /// Everything that is said in the recording, for Remove Pauses: also by
    /// others, as in a recorded call, since a moment in which they speak is no
    /// pause. It uses what is on this Mac: nobody asked for a download.
    func recording() async throws -> Transcript {
        let document = document, lease = document.source.lease
        defer { withExtendedLifetime(lease) {} }
        guard document.audioTrackCount > 0 else { throw SpeechSoundError.noSound }
        var whole = Transcript(words: [])
        for part in try await transcripts(of: recorded(Array(0..<document.audioTrackCount)), for: nil) {
            whole.words += part.words
            whole.unrecognized += part.unrecognized
            whole.language = whole.language ?? part.language
        }
        return whole
    }

    // MARK: Listening

    /// What was heard before in this window. The files never change.
    private struct Heard: Hashable { let sound: SpeechSound, engine: SpeechEngine }
    private var known: [Heard: Transcript] = [:]

    /// - Parameter run: The run that makes captions, which may download a model;
    ///   nil for anything else.
    private func transcripts(of sources: [Source], for run: UUID?) async throws -> [Transcript] {
        guard !sources.isEmpty else { throw SpeechSoundError.noSound }
        let engines = await findSupport().engines(for: language ?? SpeechSupport.systemLanguage)
        // Another run may have taken over meanwhile.
        try Task.checkCancellation()
        var failure: Error?
        for engine in engines {
            do {
                if engine.needsModel {
                    // Where one download fails, the next one won't do better.
                    guard let run, failure == nil else { continue }
                    try await install(engine, for: run)
                }
                return try await listen(to: sources, with: engine, for: run)
            } catch {
                // Speech has errors of its own for being cancelled.
                try Task.checkCancellation()
                // A sound that can't be read, no other recognizer hears either.
                if error is CancellationError || error is SpeechSoundError { throw error }
                Log.recording.error("A speech recognizer failed, kind=\(String(describing: engine.kind), privacy: .public): \(Log.describe(error), privacy: .public)")
                failure = failure ?? error
            }
        }
        if run == nil, let engine = engines.first, engine.needsModel { throw CaptionTranscriptionError.needsModel(Self.name(of: engine.locale)) }
        throw failure ?? VideoCaptionTranscriber.TranscriptionError.unavailable
    }

    private func install(_ engine: SpeechEngine, for run: UUID) async throws {
        progress = Progress(stage: .downloading)
        do {
            try await speech.install(engine) { [weak self] share in self?.report(run) { $0.done = share } }
        } catch {
            try Task.checkCancellation()
            throw CaptionTranscriptionError.download(error.localizedDescription)
        }
        try Task.checkCancellation()
        await findSupport()
    }

    /// The ones with nothing to hear in them: most of the time a Mac makes no sound
    /// of its own. Not the microphone, which can be very quiet.
    private func silent(among sources: [Source], with engine: SpeechEngine, for run: UUID?) async throws -> Set<SpeechSound> {
        var silent: Set<SpeechSound> = []
        for source in sources where source.sound.track > 0 && known[Heard(sound: source.sound, engine: engine)] == nil {
            guard try await speech.isSilent(source.sound) else { continue }
            silent.insert(source.sound)
            if run == self.run { progress?.total -= source.length }
        }
        return silent
    }

    private func listen(to sources: [Source], with engine: SpeechEngine, for run: UUID?) async throws -> [Transcript] {
        let engine = SpeechEngine(kind: engine.kind, locale: engine.locale)
        if run != nil { progress = Progress(stage: .listening, total: sources.reduce(0) { $0 + $1.length }) }
        // It takes a while to find out about a long one. Meanwhile the first is heard.
        async let silent = silent(among: sources, with: engine, for: run)
        var done = 0.0
        var earlier: [VideoCaptionSegment] = []
        var results: [Transcript] = []
        for source in sources {
            let key = Heard(sound: source.sound, engine: engine)
            var transcript = known[key]
            // A part that wasn't recognized may be the next time.
            if run != nil, transcript?.unrecognized.isEmpty == false { transcript = nil }
            if transcript == nil, source.sound.track > 0, try await silent.contains(source.sound) {
                known[key] = Transcript(words: [])
                results.append(Transcript(words: []))
                continue
            }
            if transcript == nil {
                let from = done, length = source.length, shown = earlier, draft = CaptionDraft()
                transcript = try await speech.transcribe(source.sound, with: engine) { [weak self] words, reached in
                    guard let self, let run else { return }
                    let captions = shown + draft.captions(of: words)
                    self.report(run) { $0.done = from + length * reached; $0.captions = captions }
                }
                try Task.checkCancellation()
                known[key] = transcript
            }
            guard let transcript else { continue }
            results.append(transcript)
            if run != nil, results.count < sources.count { earlier += CaptionSegmenter.captions(from: transcript.words) }
            done += source.length
        }
        return results
    }
}

/// Why a language could not be used.
enum CaptionTranscriptionError: LocalizedError {
    /// Its model is not on this Mac, and nobody asked for captions yet.
    case needsModel(String)
    case download(String)

    var errorDescription: String? {
        switch self {
        case .needsModel(let language):
            return String(format: L("Generate captions first. macOS then downloads the speech model for %@."), language)
        case .download(let reason): return L("The speech model could not be downloaded.") + " " + reason
        }
    }
}
