import AppKit
import AVFoundation

/// Recording a voice-over in the editor's window.
extension VideoEditorWindowController {

    @objc func recordVoiceoverAction() {
        guard voiceover == nil, canImportMedia() else { return }
        askForMicrophone { [weak self] in
            let device = MicrophoneDeviceSelection.captureDevice(savedID: UserDefaults.standard.string(forKey: "selectedMicDeviceUID"))
            self?.startVoiceover(with: VoiceoverSession.selectedMicrophone(), named: device?.localizedName ?? L("Microphone"))
        }
    }

    private func askForMicrophone(then start: @escaping () -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: start()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { if granted { start() } }
            }
        default:
            let alert = NSAlert()
            alert.messageText = L("Microphone Access Required")
            alert.informativeText = L("macshot needs microphone permission to record voice audio. Open System Settings to grant access.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: L("Open Settings"))
            alert.addButton(withTitle: L("Cancel"))
            guard let window else { return }
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn,
                      let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Records from the playhead, or from the start when the playhead is at
    /// the end.
    func startVoiceover(with microphone: @escaping VoiceoverSession.Microphone, named microphoneName: String) {
        guard voiceover == nil, let root = window?.contentView,
              let url = editorDocument.mediaImportDestination(prefix: "voiceover", extension: "caf", fallback: "caf") else { return }
        stage.overlay.endTextEditing(commit: true)
        if stage.isCropping { toggleCrop() }
        let project = editorDocument.project, clock = editorDocument.sounds.clock, playhead = playback.soundStartTime
        guard let place = clock.place(from: clock.secondsLeft(from: playhead) < 0.5 ? project.trimStart : playhead) else { return }
        let count = project.audioClips.filter { $0.kind == .voiceover }.count
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let session = try VoiceoverSession(playback: playback, place: place, url: url,
                                               name: String(format: L("Voiceover %d"), count + 1), microphone: microphone)
            let overlay = VoiceoverOverlayView(session: session, microphoneName: microphoneName, stage: stage, transport: transport, titleBar: topBar)
            overlay.onStop = { [weak session] in session?.stop(at: NSApp.currentEvent?.timestamp) }
            overlay.onDiscard = { [weak session] in session?.discard() }
            session.onChange = { [weak overlay] in overlay?.update() }
            session.onEnd = { [weak self] ending, clip in self?.voiceoverEnded(ending, clip) }
            voiceover = (session, overlay)
            overlay.attach(to: root)
            window?.makeFirstResponder(overlay)
            timeline.followPlayhead(time: place.source)
            session.start()
        } catch {
            showStatus(L("The voiceover couldn't be saved to the project's folder."), isError: true)
        }
    }

    private func voiceoverEnded(_ ending: VoiceoverSession.Ending, _ clip: VideoAudioClip?) {
        guard let (session, overlay) = voiceover else { return }
        voiceover = nil
        overlay.removeFromSuperview()
        window?.makeFirstResponder(timeline)
        if let clip {
            editorDocument.edit([.segments, .render, .timing]) { $0.audioClips.append(clip) }
            editorDocument.select(.audio(clip.id))
            // Only then does the project hold it, whatever happens next.
            session.handedOver(isSaved: editorDocument.saveNow(synchronously: true))
        }
        let message = Self.message(for: ending, isKept: clip != nil)
        switch ending {
        case .finished, .discarded: showStatus(message)
        default: VideoExportReporter(owner: self).failed(message)
        }
    }

    static func message(for ending: VoiceoverSession.Ending, isKept: Bool) -> String {
        switch ending {
        case .finished: return isKept ? L("Voiceover added") : L("The voiceover was too short to keep.")
        case .discarded: return L("Voiceover discarded")
        case .noMicrophone: return L("The microphone couldn't be started. Check that it is connected, or choose another one when you set up a recording.")
        case .silent: return L("The microphone sent only silence. Check that it isn't muted, then try again.")
        case .microphoneLost:
            return isKept ? L("The microphone stopped working. What you said until then was kept.") : L("The microphone stopped working before anything was recorded.")
        case .cannotWrite:
            return isKept ? L("The disk is full. What you said until then was kept.") : L("The voiceover couldn't be saved to the project's folder.")
        case .previewStopped:
            return isKept ? L("The video stopped playing. What you said until then was kept.") : L("The video couldn't be played, so nothing was recorded.")
        }
    }

    /// Brings back voice-overs that a crash, or quitting, cut off.
    func restoreVoiceovers() {
        guard let directory = editorDocument.projectDirectory else { return }
        let cutOff = VoiceoverNote.unfinished(in: directory, known: Set(editorDocument.project.audioClips.map(\.fileName)))
        guard !cutOff.isEmpty else { return }
        editorDocument.edit([.segments, .render, .timing]) { $0.audioClips += cutOff.map(\.clip) }
        // Unless that worked, they are found again the next time.
        if editorDocument.saveNow(synchronously: true) { cutOff.forEach { $0.forget() } }
        showStatus(L("A voiceover that was cut off has been restored"))
    }

    // MARK: Keys

    /// While a voice-over is recorded, Space and Return stop it and Escape
    /// throws it away; no other key does anything. Nil when none is recorded.
    func handleVoiceoverKey(_ event: NSEvent) -> Bool? {
        guard let session = voiceover?.session else { return nil }
        switch event.keyCode {
        case 53: session.discard()
        case 49, 36, 76: if !event.isARepeat { session.stop(at: event.timestamp) }
        default: break
        }
        return true
    }

    /// Undo, Save and the like would change the edit under the recording. The
    /// window's and the app's own shortcuts still work.
    func handleVoiceoverKeyEquivalent(_ event: NSEvent) -> Bool? {
        guard voiceover != nil, event.modifierFlags.contains(.command) else { return nil }
        return !["w", "q", "m", "h", "`", ","].contains { KeyboardShortcutMatcher.matches(event, character: $0, modifiers: [.command]) }
    }
}

#if VIDEO_EDITOR_PROBE
// MARK: - UI probe hooks

extension VideoEditorWindowController {
    /// `voiceover start [silent]`, then `state`, `stop`, `discard` or `hear`.
    /// Its microphone is made of numbers: a probe never opens a real one.
    func probeVoiceover(_ args: [String]) -> String {
        switch args.first {
        case "start": startVoiceover(with: SyntheticMicrophone.make(isSilent: args.last == "silent"), named: "Synthetic Microphone")
        case "stop": voiceover?.session.stop()
        case "discard": voiceover?.session.discard()
        case "hear": voiceover?.session.hearsVideo.toggle()
        default: break
        }
        guard let session = voiceover?.session else { return "voiceover none, \(editorDocument.project.audioClips.count) sounds" }
        return "voiceover \(session.state) level=\(session.level) at \(session.elapsed) of \(session.longest)"
    }
}

nonisolated private enum SyntheticMicrophone {
    /// Hums in syllables, or sends zeros.
    static func make(isSilent: Bool) -> VoiceoverSession.Microphone {
        { queue, onSample, _ in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            guard let format = AudioMixdown.format(channels: 1) else { throw MicrophoneCapture.CaptureError.unavailable }
            var reached = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler {
                let count = Int((CMClockGetTime(CMClockGetHostTimeClock()).seconds - reached) * 48_000)
                guard count > 0 else { return }
                let samples = (0..<count).map { index -> Float in
                    let time = reached + Double(index) / 48_000
                    let syllable = max(0, sin(2 * .pi * 2.3 * time)) * (time.truncatingRemainder(dividingBy: 3) < 2.2 ? 0.3 : 0.004)
                    return isSilent ? 0 : Float(syllable * (sin(2 * .pi * 170 * time) + 0.4 * sin(2 * .pi * 510 * time)))
                }
                let time = CMTime(seconds: reached, preferredTimescale: 1_000_000_000)
                if let buffer = AudioMixdown.buffer(of: samples, channels: 1, format: format, at: time) { onSample(buffer) }
                reached += Double(count) / 48_000
            }
            timer.resume()
            return { timer.cancel() }
        }
    }
}
#endif
