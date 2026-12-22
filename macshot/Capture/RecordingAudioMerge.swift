import AVFoundation

/// What becomes of a take that recorded the microphone and system audio, each
/// on a track of its own. Most players, websites and chat apps play only the
/// first track, so a shared take would silently lose its system audio.
nonisolated enum RecordingAudioMergeMode: String, CaseIterable, Sendable {
    case merge, ask, separate

    static let defaultsKey = "recordingAudioMergeMode"

    /// Nothing stored, or a value this version doesn't know, means merge.
    static func stored(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .merge
    }

    enum Step: Equatable, Sendable { case deliver, merge, ask }

    /// What happens between the end of a take and its delivery. A take that
    /// opens in the editor always keeps both tracks: the editor plays them
    /// together, changes each on its own, and exports them as one. One source
    /// has nothing to merge, and a GIF has no sound.
    func step(microphone: Bool, systemAudio: Bool, isGIF: Bool, opensInEditor: Bool) -> Step {
        guard microphone, systemAudio, !isGIF, !opensInEditor else { return .deliver }
        switch self {
        case .merge: return .merge
        case .ask: return .ask
        case .separate: return .deliver
        }
    }
}

/// How loud each source is in the merged track, from 0 to 1. Set in Settings
/// or with the sliders of the Audio Tracks panel; every merge starts from it.
nonisolated struct RecordingAudioVolumes: Equatable, Sendable {
    var microphone = 1.0
    var systemAudio = 1.0

    static let microphoneKey = "recordingAudioMergeMicVolume"
    static let systemAudioKey = "recordingAudioMergeSystemVolume"

    static func stored(in defaults: UserDefaults = .standard) -> Self {
        func volume(_ key: String) -> Double {
            guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return 1 }
            return min(1, max(0, value))
        }
        return Self(microphone: volume(microphoneKey), systemAudio: volume(systemAudioKey))
    }

    func store(in defaults: UserDefaults = .standard) {
        defaults.set(microphone, forKey: Self.microphoneKey)
        defaults.set(systemAudio, forKey: Self.systemAudioKey)
    }

    /// In the order the recorder writes the tracks: the microphone first.
    var byTrack: [Float] { [Float(microphone), Float(systemAudio)] }
}

/// Writes a take's microphone and system audio into one track, as a new file
/// in the take's folder. The original keeps its tracks and is never touched.
enum RecordingAudioMerge {

    /// Merges `source` and hands over the new file, or `source` itself when it
    /// has no second track: a source that delivered nothing leaves none.
    static func start(source: URL, volumes: RecordingAudioVolumes,
                      completion: @escaping (Result<URL, Error>) -> Void) -> MediaExportCoordinator.Job {
        let merged = destination(for: source)
        var result = source
        return MediaExportCoordinator.shared.start(title: source.lastPathComponent, status: L("Merging audio…"),
            operation: { cancellation, progress in
                guard await hasSeparateTracks(source) else { return }
                try await AudioTrackMixer.export(source: source, destination: merged, volumes: volumes.byTrack,
                                                 cancellation: cancellation, progress: progress)
                result = merged
            }, completion: { completion($0.map { result }) })
    }

    static func hasSeparateTracks(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        return (tracks?.count ?? 0) >= 2
    }

    /// "<take> (mixed).mp4" beside the original, or the next free name.
    nonisolated static func destination(for source: URL) -> URL {
        let folder = source.deletingLastPathComponent()
        let name = source.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent("\(name) (mixed).mp4")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(name) (mixed \(number)).mp4")
            number += 1
        }
        return candidate
    }
}
