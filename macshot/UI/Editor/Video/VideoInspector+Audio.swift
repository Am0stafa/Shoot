import AppKit

/// Audio: the recording's own sound, and sounds added on the timeline.
extension VideoInspectorView {

    func buildAudioPanel() {
        add(toggle(L("Mute the recording"), get: { [unowned self] in document.project.muted }) { p, on in p.muted = on })
    }

    func buildAudioClipPanel(id: UUID) {
        func clip(_ p: VideoProject) -> VideoAudioClip? { p.audioClips.first { $0.id == id } }
        guard let shown = clip(document.project) else { return }
        add(note(shown.displayName, symbol: shown.kind == .voiceover ? "mic" : "music.note"))
        add(InspectorCard([
            slider(L("Volume"), VideoAudioClip.volumeRange, get: { [unowned self] in clip(document.project)?.volume ?? 1 },
                   format: { "\(Int(($0 * 100).rounded()))%" }) { p, v in clip(p)?.volume = v },
        ]))
    }
}
