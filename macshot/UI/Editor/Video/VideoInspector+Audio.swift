import AppKit

/// Audio: the recording's own sound, and sounds added on the timeline.
extension VideoInspectorView {

    func buildAudioPanel() {
        buildRecordingSoundRows()
        buildCleanupRow()
        buildAddedSoundRows()
        buildEffectRows()
        add(InspectorSectionHeader(L("Fades")))
        add(InspectorCard([
            slider(L("Fade in"), 0...VideoProject.maxFade, get: { [unowned self] in document.project.fadeIn },
                   format: Self.fadeLabel) { p, v in p.fadeIn = Self.fade(v) },
            slider(L("Fade out"), 0...VideoProject.maxFade, get: { [unowned self] in document.project.fadeOut },
                   format: Self.fadeLabel) { p, v in p.fadeOut = Self.fade(v) },
        ]))
    }

    private func buildRecordingSoundRows() {
        guard document.audioTrackCount > 0 else {
            add(note(L("This recording has no sound."), symbol: "speaker.slash"))
            return
        }
        // A take keeps what was spoken and what the Mac played apart.
        let hasBoth = document.audioTrackCount > 1
        var volumes = [volumeRow(hasBoth ? L("Microphone") : L("Recording"), get: { $0.audio.microphoneVolume }) { $0.audio.microphoneVolume = $1 }]
        if hasBoth { volumes.append(volumeRow(L("System audio"), get: { $0.audio.systemVolume }) { $0.audio.systemVolume = $1 }) }
        let mute = toggle(L("Mute the recording"), get: { [unowned self] in document.project.muted }) { p, on in p.muted = on }
        add(InspectorCard(volumes + [mute]))
        dim(volumes, while: \.muted)
    }

    /// Rows that have no effect while something else is off.
    private func dim(_ rows: [InspectorSliderRow], while isIdle: @escaping (VideoProject) -> Bool) {
        let show = { [weak self] in
            guard let self else { return }
            let idle = isIdle(document.project)
            for row in rows {
                row.slider.isEnabled = !idle
                row.alphaValue = idle ? 0.4 : 1
            }
        }
        show()
        refreshers.append(show)
    }

    private func buildCleanupRow() {
        guard document.audioTrackCount > 0 else { return }
        add(InspectorCard([
            toggle(L("Clean up audio"), subtitle: L("Takes out the noise behind a voice and evens out how loud it is"),
                   get: { [unowned self] in document.project.audio.cleansMicrophone }) { p, on in p.audio.cleansMicrophone = on },
        ]))
        let progress = note(" ", symbol: "wand.and.stars")
        let label = progress.subviews.compactMap { $0 as? NSTextField }.first
        add(progress)
        let show = { [weak self, weak progress, weak label] in
            guard let self else { return }
            let text = Self.cleanupText(document.sounds.cleaner.state)
            progress?.isHidden = text == nil
            if let text, label?.stringValue != text { label?.stringValue = text }
        }
        show()
        refreshers.append(show)
    }

    /// What there is to say about the clean-up; nil when it is done or off.
    static func cleanupText(_ state: VideoMicrophoneCleaner.State) -> String? {
        switch state {
        case .running(let fraction): return fraction.map { String(format: L("Cleaning up audio... %d%%"), Int($0 * 100)) }
        case .failed: return VideoMicrophoneCleaner.failureMessage
        case .idle, .ready: return nil
        }
    }

    private func buildAddedSoundRows() {
        add(InspectorSectionHeader(L("Music and voiceover")))
        add(actionButton(L("Add sound…"), symbol: "music.note") { [weak self] in self?.controller?.addSoundAction() })
        add(actionButton(L("Record voiceover"), symbol: "mic") { [weak self] in self?.controller?.recordVoiceoverAction() })
        guard document.project.audioClips.contains(where: { $0.kind == .music }) else { return }
        add(InspectorCard([
            slider(L("Lower music while speaking"), 0...1, get: { [unowned self] in document.project.audio.duckAmount },
                   format: Self.percent) { p, v in p.audio.duckAmount = v },
        ]))
    }

    /// Sounds for what was clicked and typed, when the take knows of it.
    private func buildEffectRows() {
        let sounds = document.sounds
        guard sounds.hasClicks || sounds.hasKeys else { return }
        add(InspectorSectionHeader(L("Click and key sounds")))
        let clicks = toggle(L("Clicks"), get: { [unowned self] in document.project.look.soundEffects.clicks }) { p, on in
            p.look.soundEffects.clicks = on
        }
        clicks.toggle.isEnabled = sounds.hasClicks
        let keys = toggle(L("Key presses"), subtitle: sounds.hasKeys ? nil : L("Not recorded. Turn on Show Keystrokes before you record."),
                          get: { [unowned self] in document.project.look.soundEffects.keys }) { p, on in p.look.soundEffects.keys = on }
        keys.toggle.isEnabled = sounds.hasKeys
        let volume = volumeRow(L("Volume"), get: { $0.look.soundEffects.volume }) { $0.look.soundEffects.volume = $1 }
        add(InspectorCard([clicks, keys, volume]))
        dim([volume]) { [weak sounds] in sounds?.playsEffects($0) != true }
    }

    // MARK: One added sound

    func buildAudioClipPanel(id: UUID) {
        func clip(_ p: VideoProject) -> VideoAudioClip? { p.audioClips.first { $0.id == id } }
        guard let shown = clip(document.project) else { return }
        let isMissing = document.sounds.media(named: shown.fileName) == nil
        add(fileRow(symbol: shown.kind == .voiceover ? "mic" : "music.note", name: shown.displayName, missing: isMissing))
        if isMissing {
            add(note(L("The sound file is missing or can't be read. Replace it to bring the sound back."), symbol: "exclamationmark.triangle"))
        }
        add(actionButton(L("Replace Sound…"), symbol: "arrow.triangle.2.circlepath") { [weak self] in self?.controller?.replaceSound(id: id) })

        // A fade can't be longer than what it fades.
        let longestFade = shown.loops ? VideoAudioClip.maxFade : min(VideoAudioClip.maxFade, max(1, shown.mediaDuration))
        var rows: [NSView] = [
            volumeRow(L("Volume"), get: { clip($0)?.volume ?? 1 }) { clip($0)?.volume = $1 },
            slider(L("Fade in"), 0...longestFade, get: { [unowned self] in clip(document.project)?.fadeIn ?? 0 },
                   format: Self.fadeLabel) { p, v in clip(p)?.fadeIn = Self.fade(v) },
            slider(L("Fade out"), 0...longestFade, get: { [unowned self] in clip(document.project)?.fadeOut ?? 0 },
                   format: Self.fadeLabel) { p, v in clip(p)?.fadeOut = Self.fade(v) },
        ]
        if shown.mediaDuration >= 1 { rows.append(skipRow(id: id, clip: shown)) }
        add(InspectorCard(rows))

        var switches = [toggle(L("Loop"), subtitle: L("Starts over when the file ends"),
                               get: { [unowned self] in clip(document.project)?.loops == true },
                               change: [.segments, .render]) { [unowned self] p, on in
            guard let clip = clip(p) else { return }
            clip.setLoops(on, remaining: document.sounds.clock.secondsLeft(from: clip.startTime))
        }]
        if shown.kind == .music {
            switches.append(toggle(L("Lower while speaking"), subtitle: L("Plays quieter while someone speaks in the video"),
                                   get: { [unowned self] in clip(document.project)?.ducks == true }) { p, on in clip(p)?.ducks = on })
        }
        add(InspectorCard(switches))
    }

    /// Where in the file the sound starts. Skipping so much that the rest is
    /// too short shortens the sound; going back in the same drag gives it its
    /// length back.
    private func skipRow(id: UUID, clip shown: VideoAudioClip) -> InspectorSliderRow {
        func clip(_ p: VideoProject) -> VideoAudioClip? { p.audioClips.first { $0.id == id } }
        var length = shown.duration
        let row = InspectorSliderRow(
            title: L("Skip at the start"), min: 0, max: max(0.1, shown.mediaDuration - VideoAudioClip.minDuration), value: shown.mediaStart,
            format: { $0 < 60 ? String(format: "%.1fs", $0) : VideoTimelineView.formatRuler($0, step: 1) },
            onBegin: { [weak self] in
                guard let self else { return }
                document.beginGesture()
                length = clip(document.project)?.duration ?? length
            },
            onChange: { [weak self] v in
                self?.document.edit([.segments, .render]) { clip($0)?.setMediaStart((v * 10).rounded() / 10, keeping: length) }
            },
            onEnd: { [weak self] in self?.document.endGesture() })
        refreshers.append { [weak self, weak row] in
            guard let self, let clip = clip(document.project) else { return }
            row?.setValue(clip.mediaStart)
        }
        return row
    }

    // MARK: Rows

    /// A volume from 0 to 200 %. It catches at 100 %, the sound as it is.
    private func volumeRow(_ title: String, get: @escaping (VideoProject) -> Double,
                           set: @escaping (VideoProject, Double) -> Void) -> InspectorSliderRow {
        slider(title, VideoAudioClip.volumeRange, get: { [unowned self] in get(document.project) }, format: Self.percent) { p, v in
            set(p, abs(v - 1) < 0.04 ? 1 : (v * 100).rounded() / 100)
        }
    }

    private static let percent: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
    /// Fades move in tenths of a second.
    private static func fade(_ value: Double) -> Double { (value * 10).rounded() / 10 }
    private static let fadeLabel: (Double) -> String = { fade($0) == 0 ? L("Off") : String(format: "%.1fs", $0) }
}
