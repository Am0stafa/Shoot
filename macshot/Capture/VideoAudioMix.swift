import AVFoundation

/// How loud each sound of an edit plays, and when. Preview and exports use
/// the same mix, so what is heard is what is saved.
enum VideoAudioMix {
    typealias SoundTrack = VideoCompositionBuilder.SoundTrack

    /// Where things are on the clock of the composition a mix is for.
    nonisolated struct Timeline: Equatable, Sendable {
        /// The part of the composition that is the edit. An export is nothing
        /// else; the preview's composition holds the whole recording.
        var edit: ClosedRange<Double>
        /// Where each added sound plays.
        var clips: [UUID: ClosedRange<Double>] = [:]
        /// How much ducking sounds make way for someone speaking: 0 not at
        /// all, 1 as far as the edit's setting goes.
        var speech: VolumeCurve?
    }

    /// Linear gain of one sound. Muting silences the recording only; added
    /// sounds keep playing.
    static func volume(of source: SoundTrack.Source, in project: VideoProject) -> Double {
        switch source {
        case .recording(let index, _):
            guard !project.muted else { return 0 }
            return index == 0 ? project.audio.microphoneVolume : project.audio.systemVolume
        case .clip(let id): return project.audioClips.first { $0.id == id }?.volume ?? 1
        case .insert(let id): return project.inserts.first { $0.id == id }?.volume ?? 1
        case .effects: return project.look.soundEffects.volume
        }
    }

    /// One sound's volume over the composition, as straight stretches that
    /// follow each other: its own volume and fades, ducking, and the fades of
    /// the whole edit.
    static func ramps(for source: SoundTrack.Source, in project: VideoProject, timeline: Timeline) -> [VolumeCurve.Ramp] {
        var curves = [VolumeCurve.constant(volume(of: source, in: project))]
        var span = timeline.edit
        if case .clip(let id) = source, let clip = project.audioClips.first(where: { $0.id == id }),
           let plays = timeline.clips[id] {
            span = plays
            curves += VolumeCurve.fades(in: clip.fadeIn, out: clip.fadeOut, over: plays)
            if clip.makesWay, let speech = timeline.speech {
                let depth = project.audio.duckAmount
                curves.append(VolumeCurve(speech.points.map { ($0.time, 1 - $0.value * depth) }))
            }
        }
        curves += VolumeCurve.fades(in: project.fadeIn, out: project.fadeOut, over: timeline.edit)
        return VolumeCurve.product(of: curves, over: span)
    }

    /// Nil when everything plays as it is, so untouched recordings keep
    /// their simple audio path.
    static func make(for sounds: [SoundTrack], project: VideoProject, timeline: Timeline? = nil) -> AVAudioMix? {
        make(for: sounds.map { ($0.track, $0.source) }, project: project, timeline: timeline)
    }

    /// The same for tracks of any asset, such as an untouched recording.
    static func make(for sounds: [(track: AVAssetTrack, source: SoundTrack.Source)], project: VideoProject,
                     timeline: Timeline? = nil) -> AVAudioMix? {
        // Without a timeline there is nothing to fade: only volumes count.
        let ramps = sounds.map { sound in
            timeline.map { self.ramps(for: sound.source, in: project, timeline: $0) }
                ?? [.init(start: 0, end: 0, from: volume(of: sound.source, in: project), to: volume(of: sound.source, in: project))]
        }
        // Click sounds are always mixed: alone in a file they would lower its
        // sample rate to their own.
        guard ramps.joined().contains(where: { $0.from != 1 || $0.to != 1 }) || sounds.contains(where: { $0.source == .effects }) else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = zip(sounds, ramps).map { parameters(for: $0.track, ramps: $1) }
        return mix
    }

    /// AVFoundation follows these exactly up to a full-scale change in 25 ms
    /// (it slows anything faster down to that, so a jump doesn't click), also
    /// above 1, in players and in readers.
    private static func parameters(for track: AVAssetTrack, ramps: [VolumeCurve.Ramp]) -> AVMutableAudioMixInputParameters {
        let parameters = AVMutableAudioMixInputParameters(track: track)
        func time(_ seconds: Double) -> CMTime {
            CMTime(value: CMTimeValue((seconds * Double(AudioMixdown.sampleRate)).rounded()), timescale: CMTimeScale(AudioMixdown.sampleRate))
        }
        // Collected first and set from the last to the first: AVFoundation looks
        // through all later ones for each, which in a talk with music under it
        // is seconds instead of milliseconds.
        var steps: [() -> Void] = []
        var volume: Double?
        for ramp in ramps {
            let range = CMTimeRange(start: time(ramp.start), end: time(ramp.end))
            if ramp.from != ramp.to, range.duration.value > 0 {
                // The volume before the first one set counts as well.
                if volume == nil, range.start.value > 0 { steps.append { parameters.setVolume(Float(ramp.from), at: .zero) } }
                steps.append {
                    parameters.setVolumeRamp(fromStartVolume: Float(ramp.from), toEndVolume: Float(ramp.to), timeRange: range)
                }
            } else if volume != ramp.to {
                let start = volume == nil ? .zero : range.start
                steps.append { parameters.setVolume(Float(ramp.to), at: start) }
            }
            volume = ramp.to
        }
        for step in steps.reversed() { step() }
        return parameters
    }
}
