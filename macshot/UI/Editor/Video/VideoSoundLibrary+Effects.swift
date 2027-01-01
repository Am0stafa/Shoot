import AVFoundation

/// Click and key sounds.
extension VideoSoundLibrary {

    /// The sounds the preview plays, so that they are made again only when
    /// they move.
    struct Effects {
        let events: [SoundEffectEvent]
        let frames: Int
        let file: SoundEffectsFile
    }

    /// Whether the recording knows of clicks, and of key presses.
    var hasClicks: Bool { !(document.recording?.clicks.isEmpty ?? true) }
    var hasKeys: Bool { document.hasKeystrokes }

    /// Whether the edit wants click or key sounds and the recording has any.
    func playsEffects(_ project: VideoProject) -> Bool {
        let style = project.look.soundEffects
        return style.clicks && hasClicks || style.keys && hasKeys
    }

    func effectEvents(project: VideoProject, timeMap: [EffectsCompositionInstruction.TimeMapEntry]) -> [SoundEffectEvent] {
        guard let recording = document.recording, playsEffects(project) else { return [] }
        let style = project.look.soundEffects
        return SoundEffectEvent.events(clicks: style.clicks ? recording.clicks : [],
                                       keys: style.keys ? recording.keys.map(\.time) : [], through: timeMap)
    }

    /// Adds them to a timeline as one sound. When the file can't be made the
    /// edit plays without; it never fails.
    func addEffects(to result: inout VideoCompositionBuilder.Result, project: VideoProject, isPreview: Bool) {
        let events = effectEvents(project: project, timeMap: result.timeMap)
        let length = CMTimeConvertScale(result.composition.duration, timescale: CMTimeScale(SoundEffect.sampleRate), method: .roundTowardNegativeInfinity)
        guard !events.isEmpty, isPreview || project.look.soundEffects.volume > 0, length.isNumeric, length.value > 0 else { return }
        let frames = Int(length.value)
        let file: SoundEffectsFile
        if isPreview, let effects, effects.events == events, effects.frames == frames {
            file = effects.file
        } else {
            guard let made = try? SoundEffectsFile(events, frames: frames) else { return }
            file = made
            if isPreview { effects = Effects(events: events, frames: frames, file: made) }
        }
        let composition = result.composition
        // Its track lives only as long as the asset does.
        let asset = AVURLAsset(url: file.url)
        guard let source = asset.tracks(withMediaType: .audio).first,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        track.naturalTimeScale = CMTimeScale(SoundEffect.sampleRate)
        do {
            try withExtendedLifetime(asset) {
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
            }
        } catch {
            composition.removeTrack(track)
            return
        }
        // Whoever plays or exports the timeline holds on to it, and so to the
        // file it reads.
        objc_setAssociatedObject(composition, &Self.file, file, .OBJC_ASSOCIATION_RETAIN)
        result.sounds.append(.init(track: track, source: .effects))
    }

    nonisolated(unsafe) private static var file = 0
}
