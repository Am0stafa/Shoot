import AppKit

/// Added sounds on the timeline, drawn the way they are heard.
extension VideoTimelineView {

    /// A sound's length isn't recorded time: only its start is a place on the
    /// recording.
    static func isSound(_ selection: VideoSelection) -> Bool {
        if case .audio = selection { return true }
        return false
    }

    func symbol(of clip: VideoAudioClip) -> String {
        guard document.sounds.media(named: clip.fileName) != nil else { return "exclamationmark.triangle" }
        return clip.kind == .voiceover ? "mic" : "music.note"
    }

    /// Waveforms are drawn once their file has been read.
    func observeSounds() {
        NotificationCenter.default.addObserver(self, selector: #selector(soundsChanged), name: VideoSoundLibrary.didChange,
                                               object: document.sounds)
    }

    @objc private func soundsChanged() { needsDisplay = true }

    /// The waveform of a sound at the volume it plays with, fades and making
    /// way for speech included. Only what is on screen is drawn.
    func drawSound(_ id: UUID, in rect: NSRect, selected: Bool) {
        let sounds = document.sounds, clock = sounds.clock
        guard let clip = document.project.audioClips.first(where: { $0.id == id }),
              let media = sounds.media(named: clip.fileName), let levels = sounds.levels(of: clip.fileName),
              let start = clock.plays(clip)?.lowerBound, let volume = sounds.volume(of: clip) else { return }
        let step: CGFloat = 3
        let seconds = Double(step / effectivePointsPerSecond)
        let head = media.sounds.lowerBound + clip.mediaStart, round = media.sounds.upperBound - head
        let bars = NSBezierPath(), behindLabel = NSBezierPath()
        // The name stays readable: the waveform is faint behind it.
        let nameStart = max(rect.minX, min(visibleRect.minX, rect.maxX - 60))
        let name = nameStart...nameStart + 32 + (clip.displayName as NSString).size(withAttributes: [.font: VideoEditorStyle.font(11, .semibold)]).width
        for stretch in clock.stretches(of: clip) {
            let from = max(rect.minX + 1, visibleRect.minX, x(for: stretch.source.lowerBound))
            let to = min(rect.maxX - 1, visibleRect.maxX, x(for: stretch.source.upperBound))
            // On a fixed grid, so that bars don't flicker while scrolling.
            var x = (from / step).rounded(.up) * step
            while x < to {
                let offset = stretch.offset + (time(for: x) - stretch.source.lowerBound) * stretch.pace
                let second = head + (clip.loops && round > 0 ? offset.truncatingRemainder(dividingBy: round) : offset)
                let loudness = Double(levels.peak(from: second, to: second + seconds * stretch.pace)) * volume.value(after: start + offset)
                // The square root keeps quiet passages visible.
                let height = max(1, (rect.height - 6) * CGFloat(min(1, loudness).squareRoot()))
                (name.contains(x) ? behindLabel : bars).appendRect(NSRect(x: x, y: rect.midY - height / 2, width: step - 1, height: height))
                x += step
            }
        }
        NSColor(white: 1, alpha: selected ? 0.4 : 0.3).setFill()
        bars.fill()
        NSColor(white: 1, alpha: selected ? 0.16 : 0.1).setFill()
        behindLabel.fill()
    }
}
