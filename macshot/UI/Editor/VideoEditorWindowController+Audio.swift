import AppKit
import AVFoundation

/// Sounds added to the edit: music and effects from files, and voice-overs.
extension VideoEditorWindowController {

    /// Adds a sound at the playhead, or at the start when the playhead is at
    /// the end, where nothing would be heard of it.
    @objc func addSoundAction() {
        let time = playback.soundStartTime
        addSound(at: editorDocument.sounds.clock.secondsLeft(from: time) < 0.5 ? editorDocument.project.trimStart : time)
    }

    func addSound(at time: Double) {
        pickMedia(Self.soundContentTypes + Self.movieContentTypes) { [weak self] url in
            self?.importSound(from: url, at: time, replacing: nil)
        }
    }

    func replaceSound(id: UUID) {
        guard let clip = editorDocument.project.audioClips.first(where: { $0.id == id }) else { return }
        let time = clip.startTime
        pickMedia(Self.soundContentTypes + Self.movieContentTypes) { [weak self] url in
            self?.importSound(from: url, at: time, replacing: id)
        }
    }

    /// - Parameter existingID: The sound whose file it replaces. A new one is
    ///   placed at `time` when there is none.
    func importSound(from url: URL, at time: Double, replacing existingID: UUID?) {
        importMedia(from: url, prefix: "sound", fallbackExtension: "m4a", status: L("Importing sound..."),
                    refusal: { $0.hasAudio ? nil : L("That file has no sound.") }) { [weak self] media in
            guard let self else { return }
            guard let existingID else { return self.placeSound(media, at: time) }
            self.editorDocument.edit([.segments, .render, .timing]) { project in
                project.audioClips.first { $0.id == existingID }?
                    .replaceFile(media.fileName, displayName: media.displayName, mediaDuration: media.info.duration)
            }
            // The panel says something else about a file that was missing.
            self.inspector.rebuildWhenFree()
        }
    }

    private func placeSound(_ media: ImportedMedia, at time: Double) {
        let project = editorDocument.project
        let speaks = editorDocument.audioTrackCount > 0 || project.audioClips.contains { $0.kind == .voiceover } || project.inserts.contains(where: \.hasAudio)
        let clip = VideoAudioClip(kind: .music, fileName: media.fileName, displayName: media.displayName,
                                  startTime: min(max(0, time), max(0, editorDocument.duration - VideoAudioClip.minDuration)),
                                  duration: media.info.duration, mediaDuration: media.info.duration,
                                  // Music makes way for a voice; a jingle or a
                                  // chime is meant to be heard.
                                  ducks: speaks && media.info.duration >= 10)
        editorDocument.edit([.segments, .render, .timing]) { $0.audioClips.append(clip) }
        selectImported(.audio(clip.id))
    }

    func addSoundMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {
        guard let clip = editorDocument.project.audioClips.first(where: { $0.id == id }) else { return }
        func change(_ body: @escaping (VideoAudioClip, VideoSoundClock) -> Void) -> () -> Void {
            { [weak self] in
                guard let document = self?.editorDocument else { return }
                let clock = document.sounds.clock
                document.edit([.segments, .render]) { project in
                    project.audioClips.first { $0.id == id }.map { body($0, clock) }
                }
            }
        }
        add(clip.loops ? L("Play Once") : L("Loop"), "repeat", change { clip, clock in
            clip.setLoops(!clip.loops, remaining: clock.secondsLeft(from: clip.startTime))
        })
        if clip.kind == .music {
            add(clip.ducks ? L("Keep Volume While Speaking") : L("Lower While Speaking"), "person.wave.2", change { clip, _ in clip.ducks.toggle() })
        }
        add(L("Replace Sound…"), "arrow.triangle.2.circlepath") { [weak self] in self?.replaceSound(id: id) }
    }
}

// MARK: Clean-up

extension VideoEditorWindowController {
    /// Follows the clean-up in the status line.
    func observeCleanup() {
        editorDocument.sounds.cleaner.onChange = { [weak self] in self?.cleanupChanged() }
    }

    private func cleanupChanged() {
        let state = editorDocument.sounds.cleaner.state
        inspector.refreshLiveValues()
        // Whatever else reports there, such as an export, goes first.
        let isFree = topBar.statusLabel.stringValue.isEmpty || topBar.statusLabel.stringValue == cleanupStatus
        switch state {
        case .running:
            guard isFree, let text = VideoInspectorView.cleanupText(state) else { return }
            cleanupStatus = text
            showStatus(text, persist: true)
        case .failed:
            let message = VideoMicrophoneCleaner.failureMessage
            if isFree { showStatus(message, isError: true) } else { (NSApp.delegate as? AppDelegate)?.showFailureToast(message) }
            cleanupStatus = ""
        case .ready, .idle:
            if isFree, !cleanupStatus.isEmpty { showStatus(state == .ready ? L("Audio cleaned up") : "") }
            cleanupStatus = ""
        }
    }
}

#if VIDEO_EDITOR_PROBE
extension VideoEditorWindowController {
    /// audio volume|system|duck|fadein|fadeout <value> · audio mute on|off ·
    /// audio clip <index> volume|fadein|fadeout|start|loop|ducks <value> ·
    /// audio silent (nothing is played aloud) · audio menu <index> · audio state
    func probeAudio(_ args: [String]) -> String {
        let document = editorDocument!
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        let isOn = args.last == "on"
        switch args.first {
        case "silent": playback.player.volume = 0
        case "volume": document.edit([.render]) { $0.audio.microphoneVolume = number(1) }
        case "system": document.edit([.render]) { $0.audio.systemVolume = number(1) }
        case "duck": document.edit([.render]) { $0.audio.duckAmount = number(1) }
        case "fadein": document.edit([.render]) { $0.fadeIn = number(1) }
        case "fadeout": document.edit([.render]) { $0.fadeOut = number(1) }
        case "mute": document.edit([.render]) { $0.muted = isOn }
        case "clip":
            let index = Int(number(1))
            guard args.count > 3, document.project.audioClips.indices.contains(index) else { return "no such sound" }
            let clock = document.sounds.clock
            document.edit([.segments, .render]) { project in
                let clip = project.audioClips[index]
                switch args[2] {
                case "volume": clip.volume = number(3)
                case "fadein": clip.fadeIn = number(3)
                case "fadeout": clip.fadeOut = number(3)
                case "start": clip.setMediaStart(number(3), keeping: clip.duration)
                case "loop": clip.setLoops(isOn, remaining: clock.secondsLeft(from: clip.startTime))
                case "ducks": clip.ducks = isOn
                default: break
                }
            }
        case "menu":
            let index = Int(number(1))
            guard document.project.audioClips.indices.contains(index) else { return "no such sound" }
            return menu(for: .audio(document.project.audioClips[index].id)).items.map(\.title).joined(separator: " | ")
        case "clicks": document.edit([.render]) { $0.look.soundEffects.clicks = isOn }
        case "keys": document.edit([.render]) { $0.look.soundEffects.keys = isOn }
        case "effects": document.edit([.render]) { $0.look.soundEffects.volume = number(1) }
        case "clean": document.edit([.render]) { $0.audio.cleansMicrophone = isOn }
        case "clean-state": return "cleanup \(document.sounds.cleaner.state) \(document.sounds.cleaner.media?.asset.url.lastPathComponent ?? "none")"
        case "panel":
            // audio panel <points>: scrolls the inspector down.
            guard let clip = inspector.subviews.lazy.compactMap({ $0 as? NSScrollView }).first?.contentView else { return "no panel" }
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + number(1)))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            return "panel at \(clip.bounds.minY) of \(clip.documentRect.height)"
        case "state":
            let clock = document.sounds.clock
            return "edit=\(clock.edit) ready=\(document.sounds.isReady(for: document.project)) sounds="
                + document.project.audioClips.map { clip in
                    "\(clip.displayName) \(clip.kind) at \(clip.startTime) for \(clip.duration) of \(clip.mediaDuration) from \(clip.mediaStart) "
                        + "loops=\(clip.loops) ducks=\(clip.ducks) volume=\(clip.volume) plays=\(String(describing: clock.plays(clip))) ends=\(clock.end(of: clip))"
                }.joined(separator: " ; ")
        default: return "unknown"
        }
        return "ok audio \(args.joined(separator: " "))"
    }
}
#endif
