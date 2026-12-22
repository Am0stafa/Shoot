import AVFoundation

/// How loud each sound of an edit plays. Preview and exports use the same
/// mix, so what is heard is what is saved.
enum VideoAudioMix {

    /// Linear gain of one sound.
    static func volume(of source: VideoCompositionBuilder.SoundTrack.Source, in project: VideoProject) -> Double {
        switch source {
        case .recording(let index, _): return index == 0 ? project.audio.microphoneVolume : project.audio.systemVolume
        case .clip(let id): return project.audioClips.first { $0.id == id }?.volume ?? 1
        case .insert(let id): return project.inserts.first { $0.id == id }?.volume ?? 1
        case .effects: return 1
        }
    }

    /// Nil when everything plays as it is, so untouched recordings keep
    /// their simple audio path.
    static func make(for sounds: [VideoCompositionBuilder.SoundTrack], project: VideoProject) -> AVAudioMix? {
        let volumes = sounds.map { volume(of: $0.source, in: project) }
        guard volumes.contains(where: { $0 != 1 }) else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = zip(sounds, volumes).map { sound, volume in
            let parameters = AVMutableAudioMixInputParameters(track: sound.track)
            parameters.setVolume(Float(volume), at: .zero)
            return parameters
        }
        return mix
    }
}
