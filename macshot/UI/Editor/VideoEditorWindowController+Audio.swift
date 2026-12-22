import AppKit

/// Sounds added to the edit: music and effects from files, and voice-overs.
extension VideoEditorWindowController {

    @objc func addSoundAction() { addSound(at: playback.currentSourceTime) }

    @objc func recordVoiceoverAction() {}

    func addSound(at time: Double) {
        pickMedia(Self.soundContentTypes + Self.movieContentTypes) { [weak self] url in
            self?.importSound(from: url, at: time, replacing: nil)
        }
    }

    func importSound(from url: URL, at time: Double, replacing existingID: UUID?) {
        importMedia(from: url, prefix: "sound", fallbackExtension: "m4a", status: L("Importing sound..."),
                    refusal: { $0.hasAudio ? nil : L("That file has no sound.") }) { [weak self] media in
            guard let self else { return }
            let clip = VideoAudioClip(kind: .music, fileName: media.fileName, displayName: media.displayName,
                                      startTime: min(max(0, time), max(0, self.editorDocument.duration - VideoAudioClip.minDuration)),
                                      duration: media.info.duration, mediaDuration: media.info.duration)
            self.editorDocument.edit([.segments, .render, .timing]) { $0.audioClips.append(clip) }
            self.editorDocument.select(.audio(clip.id))
        }
    }

    func addSoundMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {}
}
