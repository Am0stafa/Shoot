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

    // MARK: What is going on

    struct Progress {
        enum Stage { case downloading, listening }
        var stage: Stage
        /// 0 to 1.
        var share = 0.0
        /// What was heard so far.
        var captions: [VideoCaptionSegment] = []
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
        var heard = try await transcripts(of: sources, for: run)
        // Nobody spoke into the microphone: a talk or a call that was only listened
        // to is in the Mac's own sound.
        if let recording = sources.firstIndex(where: { $0.clip == nil }), document.project.audio.systemVolume > 0 {
            var track = 1
            while heard[recording].words.isEmpty, track < document.audioTrackCount {
                if let other = try await transcript(ofTrack: track, for: run) { heard[recording] = other }
                track += 1
            }
        }
        try Task.checkCancellation()
        // The edit can have changed meanwhile.
        let captions = Self.captions(from: zip(sources, heard).map { ($0.clip, $1.words) }, in: document.project)
        guard !captions.isEmpty else { return 0 }
        document.edit([.render, .segments]) { $0.captions = captions; $0.look.captions.show = true }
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

    /// The recording's microphone, or its only sound, and every voice-over. A
    /// recording that was silenced for a voice-over has nothing to say.
    func sources(in project: VideoProject) -> [Source] {
        let clock = VideoSoundClock(project: project)
        let voiceovers = project.audioClips.filter { $0.kind == .voiceover && $0.volume > 0 && clock.plays($0) != nil }
            .sorted { $0.startTime < $1.startTime }
            .compactMap { clip -> Source? in
                guard let url = document.projectMediaURL(clip.fileName), FileManager.default.fileExists(atPath: url.path) else { return nil }
                return Source(sound: SpeechSound(url: url, range: clip.mediaStart...clip.mediaStart + clip.duration), clip: clip, length: clip.duration)
            }
        let isHeard = !project.muted && project.audio.microphoneVolume > 0
        guard document.audioTrackCount > 0, isHeard || voiceovers.isEmpty else { return voiceovers }
        return [Source(sound: SpeechSound(url: document.source.mediaURL), length: document.duration)] + voiceovers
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
            // It plays in real time, whatever happens to the recording under it.
            let start = plays.lowerBound - clock.edit.lowerBound - current.mediaStart, end = plays.upperBound - clock.edit.lowerBound
            let timed = words.map { Word(text: $0.text, start: $0.start + start, end: min($0.end + start, end)) }.filter { $0.start < end }
            spokenOver += VideoOutputClock.recorded(CaptionSegmenter.captions(from: timed, end: end), in: pieces).captions
        }
        spokenOver.sort { $0.start < $1.start }
        for index in spokenOver.indices.dropLast() where spokenOver[index + 1].start < spokenOver[index].end {
            spokenOver[index].end = spokenOver[index + 1].start
        }
        let recorded = heard.filter { $0.clip == nil }.flatMap(\.words).sorted { $0.start < $1.start }
        return captions(around: spokenOver.filter { $0.start < $0.end }, of: recorded, end: project.sourceDuration)
    }

    /// Fills the gaps between captions with captions of `words`.
    private static func captions(around others: [VideoCaptionSegment], of words: [Word], end: Double) -> [VideoCaptionSegment] {
        var result: [VideoCaptionSegment] = []
        var word = 0, reached = CaptionMoment(source: 0)
        for next in others.map(Optional.some) + [nil] {
            let limit = next?.start ?? CaptionMoment(source: .infinity)
            while word < words.count, CaptionMoment(source: words[word].start) < reached { word += 1 }
            let first = word
            while word < words.count, CaptionMoment(source: words[word].end) <= limit { word += 1 }
            result += CaptionSegmenter.captions(from: Array(words[first..<word]), end: min(limit.source, end))
            guard let next else { break }
            result.append(next)
            reached = next.end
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
        for track in 0..<document.audioTrackCount {
            guard let part = try await transcript(ofTrack: track, for: nil) else { continue }
            whole.words += part.words
            whole.unrecognized += part.unrecognized
            whole.language = whole.language ?? part.language
        }
        return whole
    }

    /// What is said in one of the recording's tracks; nil when there is nothing
    /// to hear in it: most of the time a Mac makes no sound of its own.
    private func transcript(ofTrack track: Int, for run: UUID?) async throws -> Transcript? {
        let sound = SpeechSound(url: document.source.mediaURL, track: track)
        if track > 0 {
            if run != nil { progress = Progress(stage: .listening) }
            if try await speech.isSilent(sound) { return nil }
        }
        return try await transcripts(of: [Source(sound: sound, length: document.duration)], for: run)[0]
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
            try await speech.install(engine) { [weak self] share in self?.report(run) { $0.share = share } }
        } catch {
            try Task.checkCancellation()
            throw CaptionTranscriptionError.download(error.localizedDescription)
        }
        try Task.checkCancellation()
        await findSupport()
    }

    private func listen(to sources: [Source], with engine: SpeechEngine, for run: UUID?) async throws -> [Transcript] {
        var engine = engine
        engine.needsModel = false
        if run != nil { progress = Progress(stage: .listening) }
        let total = max(0.001, sources.reduce(0) { $0 + $1.length })
        var done = 0.0
        var earlier: [VideoCaptionSegment] = []
        var results: [Transcript] = []
        for source in sources {
            let key = Heard(sound: source.sound, engine: engine)
            var transcript = known[key]
            // A part that wasn't recognized may be the next time.
            if run != nil, transcript?.unrecognized.isEmpty == false { transcript = nil }
            if transcript == nil {
                let from = done / total, share = source.length / total, shown = earlier, draft = CaptionDraft()
                transcript = try await speech.transcribe(source.sound, with: engine) { [weak self] words, reached in
                    guard let self, let run else { return }
                    let captions = shown + draft.captions(of: words)
                    self.report(run) { $0.share = from + share * reached; $0.captions = captions }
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
