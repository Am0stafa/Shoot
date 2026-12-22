import AVFoundation

/// The sound files of an edit and what is known about them, each loaded once.
/// Preview, exports, inspector and timeline all ask here, so they agree on
/// what sounds.
@MainActor
final class VideoSoundLibrary {
    /// Posted when something that was still being worked out is there: the
    /// preview's mix and the drawings that show it can catch up.
    static let didChange = Notification.Name("VideoSoundLibrary.didChange")

    /// A sound file and the tracks of it a player plays.
    nonisolated struct Media {
        /// Holds on to its tracks.
        let asset: AVURLAsset
        let tracks: [AVAssetTrack]
        /// Where in the file its sound begins and ends.
        let sounds: ClosedRange<Double>

        /// Nil when there is no sound in the file.
        init?(url: URL) {
            // Precise, so that a sound's start and its loops are where they
            // should be in formats without a table of samples, such as MP3.
            asset = AVURLAsset(url: url, options: VideoSoundLibrary.precise)
            tracks = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
            let range = VideoSoundPlacement.soundingRange(of: tracks)
            guard !tracks.isEmpty, range.isValid, range.duration.isNumeric, range.duration.seconds > 0 else { return nil }
            sounds = range.start.seconds...range.end.seconds
        }
    }

    unowned let document: VideoEditorDocument
    /// By file name. Imported files are never rewritten under their name.
    private var media: [String: Media] = [:]
    /// The click and key sounds the preview plays.
    var effects: Effects?

    init(document: VideoEditorDocument) {
        self.document = document
    }

    // MARK: Files

    /// A project's sound file; nil when it is missing or has no sound.
    func media(named fileName: String) -> Media? {
        if let known = media[fileName] { return known }
        guard let url = projectFile(fileName) else { return nil }
        guard let loaded = Media(url: url) else { return nil }
        media[fileName] = loaded
        return loaded
    }

    private func projectFile(_ name: String) -> URL? {
        document.projectMediaURL(name).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    nonisolated private static let precise = [AVURLAssetPreferPreciseDurationAndTimingKey: true]

    // MARK: Levels

    /// What a sound's levels are known by.
    nonisolated private enum Source: Hashable {
        /// The recording's microphone, or its only audio track.
        case microphone
        /// Another track of the recording, by its place among those that play:
        /// the sound the Mac itself made.
        case track(Int)
        /// A clip inserted into the edit, of which someone may speak in the first
        /// audio track: joined takes have their microphone there.
        case clip(String)
        case file(String)
    }

    struct Analysis {
        let levels: SoundLevels
        /// Where someone speaks, in the file's own time. Only looked for in
        /// the microphone and in inserted clips.
        let speech: [ClosedRange<Double>]
        /// Where the Mac's own sound is heard. Only looked for in the recording's
        /// tracks that can hold some.
        let sounding: [ClosedRange<Double>]
    }

    /// Nil: the sound could not be read. An analysis is under a megabyte an
    /// hour; sounds that left the project are dropped (`forgetUnused`).
    private var analyses: [Source: Analysis?] = [:]
    private var running: Set<Source> = []
    /// Exports that wait for one, of an edit the editor may have left behind.
    private var waiting = 0
    /// One at a time: decoding takes a whole core, and the preview wants some.
    nonisolated private static let queue = DispatchQueue(label: "macshot.studio-sound-levels", qos: .userInitiated)

    /// The levels of an added sound, once they are known.
    func levels(of fileName: String) -> SoundLevels? { analysis(of: .file(fileName))?.levels }

    /// The levels of the recording's microphone, once they are known.
    var microphoneLevels: SoundLevels? { analysis(of: .microphone)?.levels }

    /// What is known of a sound; starts finding out when nothing is.
    private func analysis(of source: Source) -> Analysis? {
        if let known = analyses[source] { return known }
        guard !running.contains(source) else { return nil }
        let url: URL?
        switch source {
        case .microphone, .track: url = document.audioTrackCount > 0 ? document.source.mediaURL : nil
        case .clip(let name), .file(let name): url = projectFile(name)
        }
        guard let url else { return nil }
        running.insert(source)
        // Keeps a temporary working copy of the video while it is read.
        let lease = document.source.lease
        Self.queue.async { [weak self] in
            let found = Self.analyze(url, as: source)
            withExtendedLifetime(lease) {}
            DispatchQueue.main.async { self?.finished(source, found) }
        }
        return nil
    }

    private func finished(_ source: Source, _ found: Analysis?) {
        running.remove(source)
        analyses[source] = .some(found)
        shown = nil
        forgetUnused()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Undo brings a sound back within a moment; hundreds of tried and
    /// removed ones are not worth keeping.
    private func forgetUnused() {
        guard analyses.count > 24, waiting == 0 else { return }
        let project = document.project
        let used = Set(project.audioClips.map(\.fileName) + project.inserts.map(\.fileName))
        analyses = analyses.filter { entry in
            switch entry.key {
            case .microphone, .track: return true
            case .clip(let name), .file(let name): return used.contains(name)
            }
        }
        media = media.filter { used.contains($0.key) }
    }

    /// Reads a file of its own opening, so it never shares a track with the
    /// player.
    nonisolated private static func analyze(_ url: URL, as source: Source) -> Analysis? {
        let asset = AVURLAsset(url: url, options: precise)
        let played = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
        let tracks: [AVAssetTrack]
        switch source {
        case .microphone, .clip: tracks = Array(played.prefix(1))
        case .track(let index): tracks = Array(played.dropFirst(index).prefix(1))
        case .file: tracks = played
        }
        guard !tracks.isEmpty, let levels = try? SoundLevels.read(tracks, of: asset) else { return nil }
        var speech: [ClosedRange<Double>] = [], sounding: [ClosedRange<Double>] = []
        switch source {
        case .microphone:
            speech = SpeechDetector.spans(in: levels.voice)
            // macshot records a microphone in mono. A single stereo track is the Mac's
            // sound, or both mixed.
            if played.count == 1, tracks.contains(where: { SoundLevels.channelCount(of: $0) > 1 }) {
                sounding = SpeechDetector.sounding(in: levels.peaks, hasNoise: true)
            }
        case .clip: speech = SpeechDetector.spans(in: levels.voice)
        case .track: sounding = SpeechDetector.sounding(in: levels.peaks, hasNoise: false)
        case .file: break
        }
        return Analysis(levels: levels, speech: speech, sounding: sounding)
    }

    /// The microphone's: nil while it is still being worked out, and inside
    /// that nil when it can't be read.
    var microphoneAnalysis: Analysis?? {
        if let known = analysis(of: .microphone) { return .some(known) }
        return analyses[.microphone] != nil || document.audioTrackCount == 0 ? .some(nil) : nil
    }

    /// Where the recording is heard: someone speaking into the microphone, and
    /// everything the Mac itself played. Waits until that is known; nil when a
    /// track can't be read, which is not the same as silence.
    func heardInRecording() async throws -> [ClosedRange<Double>]? {
        let sources = (0..<document.audioTrackCount).map { $0 == 0 ? Source.microphone : .track($0) }
        while !sources.allSatisfy({ analysis(of: $0) != nil || analyses[$0] != nil }) { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
        let known = sources.compactMap { analysis(of: $0) }
        return known.count == sources.count ? known.flatMap { $0.speech + $0.sounding } : nil
    }

    // MARK: Cleaned-up microphone

    /// Makes the project's cleaned-up microphone.
    private(set) lazy var cleaner = VideoMicrophoneCleaner(document: document, library: self)

    /// What plays in place of the recorded microphone, when the project wants
    /// that and it is ready.
    func cleanedMicrophone(for project: VideoProject) -> Media? {
        project.audio.cleansMicrophone && document.audioTrackCount > 0 ? cleaner.media : nil
    }

    // MARK: Waiting

    /// Whether everything an edit's sound depends on is known.
    func isReady(for project: VideoProject) -> Bool {
        (!waitsForCleanMicrophone(project) || cleaner.isSettled) && knowsSpeech(in: project)
    }

    private func knowsSpeech(in project: VideoProject) -> Bool {
        placesOfSpeech(in: project).allSatisfy { analysis(of: $0) != nil || analyses[$0] != nil }
    }

    /// Waits until it is, reporting how far along it is (0 to 1). The preview
    /// starts without; a file can't.
    func waitUntilReady(for project: VideoProject, progress: @escaping @MainActor (Double) -> Void = { _ in }) async throws {
        waiting += 1
        defer { waiting -= 1 }
        // Not `isReady`: what this made stays, but once nobody waits for it the
        // cleaner goes by the editor's project, which may not want it any more.
        if waitsForCleanMicrophone(project) { try await cleaner.wait(progress: progress) }
        while !knowsSpeech(in: project) { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
    }

    private func waitsForCleanMicrophone(_ project: VideoProject) -> Bool {
        project.audio.cleansMicrophone && document.audioTrackCount > 0 && !project.muted && project.audio.microphoneVolume > 0
    }

    /// Where an edit whose sounds make way for speech may have some: in the
    /// recording, and in the clips joined to it. Empty when nothing makes way.
    private func placesOfSpeech(in project: VideoProject) -> [Source] {
        guard project.audio.duckAmount > 0, project.audioClips.contains(where: \.makesWay) else { return [] }
        let hearsRecording = document.audioTrackCount > 0 && !project.muted && project.audio.microphoneVolume > 0
        return (hearsRecording ? [.microphone] : []) + speakingClips(in: project).map { .clip($0.fileName) }
    }

    /// Inserted clips that are heard. One whose file is missing stays silent.
    private func speakingClips(in project: VideoProject) -> [VideoInsertSegment] {
        project.inserts.filter { $0.kind == .clip && $0.hasAudio && $0.volume > 0 && projectFile($0.fileName) != nil }
    }

    // MARK: The mix

    /// Adds the edit's own sounds to its timeline and sets how loud
    /// everything plays.
    /// - Parameter isPreview: The preview's composition holds the whole
    ///   recording, not only what lies between the trim handles.
    func addSounds(to result: inout VideoCompositionBuilder.Result, project: VideoProject, isPreview: Bool) {
        let trim = project.trimStart...max(project.trimStart, project.trimEnd)
        let edit = isPreview ? VideoTimelineMapping(entries: result.timeMap).editRange(trimStart: trim.lowerBound, trimEnd: trim.upperBound)
            : 0...max(0, result.duration)
        let sounds = project.audioClips.compactMap { clip in
            media(named: clip.fileName).map { VideoSoundPlacement.Sound(clip: clip, tracks: $0.tracks) }
        }
        let placed = VideoSoundPlacement.add(sounds, to: &result, trimStart: trim.lowerBound, edit: edit)
        addEffects(to: &result, project: project, isPreview: isPreview)
        let speech = speech(in: project, timeMap: result.timeMap, placed: placed)
        result.audioMix = VideoAudioMix.make(for: result.sounds, project: project,
                                             timeline: .init(edit: edit, clips: placed, speech: SpeechDetector.duckCurve(for: speech)))
    }

    /// Where someone is heard speaking in the edit: in the recording, in a clip
    /// joined to it, or in a voice-over.
    private func speech(in project: VideoProject, timeMap: [EffectsCompositionInstruction.TimeMapEntry],
                        placed: [UUID: ClosedRange<Double>]) -> [ClosedRange<Double>] {
        guard project.audioClips.contains(where: { $0.makesWay && placed[$0.id] != nil }) else { return [] }
        let places = placesOfSpeech(in: project)
        let recorded = places.contains(.microphone) ? analysis(of: .microphone)?.speech ?? [] : []
        let joined: [ClosedRange<Double>] = places.isEmpty ? [] : speakingClips(in: project).flatMap { clip in
            SpeechDetector.spans(analysis(of: .clip(clip.fileName))?.speech ?? [], in: clip, through: timeMap)
        }
        return SpeechDetector.spans(recorded, through: timeMap) + joined
            + project.audioClips.filter { $0.kind == .voiceover && $0.volume > 0 }.compactMap { placed[$0.id] }
    }

    /// How loud the recording plays when the preview shows the file itself,
    /// without a composition.
    func recordingMix(project: VideoProject) -> AVAudioMix? {
        let tracks = PreparedVideoSource.playedAudioTracks(document.asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
        let sounds = tracks.enumerated().map { index, track in
            (track: track, source: VideoCompositionBuilder.SoundTrack.Source.recording(index: index, count: tracks.count))
        }
        return VideoAudioMix.make(for: sounds, project: project,
                                  timeline: .init(edit: project.trimStart...max(project.trimStart, project.trimEnd)))
    }

    // MARK: On the timeline

    /// What the timeline shows of the added sounds, for one revision of the
    /// project.
    private struct Shown {
        let revision: UInt64
        let clock: VideoSoundClock
        var volumes: [UUID: VolumeCurve]?
    }
    private var shown: Shown?

    /// Where the project's added sounds are heard.
    var clock: VideoSoundClock {
        if let shown, shown.revision == document.revision { return shown.clock }
        let clock = VideoSoundClock(project: document.project)
        shown = Shown(revision: document.revision, clock: clock)
        return clock
    }

    /// How loud an added sound plays, on `clock`; nil when it isn't heard.
    func volume(of clip: VideoAudioClip) -> VolumeCurve? {
        let clock = clock, project = document.project
        if shown?.volumes == nil {
            let placed = Dictionary(project.audioClips.compactMap { clip in clock.plays(clip).map { (clip.id, $0) } },
                                    uniquingKeysWith: { first, _ in first })
            let speech = speech(in: project, timeMap: clock.timeMap, placed: placed)
            let timeline = VideoAudioMix.Timeline(edit: clock.edit, clips: placed, speech: SpeechDetector.duckCurve(for: speech))
            shown?.volumes = placed.keys.reduce(into: [:]) { volumes, id in
                volumes[id] = VolumeCurve(VideoAudioMix.ramps(for: .clip(id), in: project, timeline: timeline))
            }
        }
        return shown?.volumes?[clip.id]
    }

    /// How many added sounds an edit made of these pieces lets one hear, its
    /// click and key sounds included.
    func addedSoundCount(project: VideoProject, pieces: [VideoSpeeds.Piece]) -> Int {
        let timeMap = VideoSoundPlacement.timeMap(of: pieces)
        let effects = project.look.soundEffects.volume > 0 && !effectEvents(project: project, timeMap: timeMap).isEmpty ? 1 : 0
        return project.audioClips.filter { clip in
            VideoSoundPlacement.start(ofSoundAt: clip.startTime, lasting: clip.duration, trimStart: project.trimStart, timeMap: timeMap) != nil
        }.reduce(effects) { $0 + (media(named: $1.fileName)?.tracks.count ?? 0) }
    }
}
