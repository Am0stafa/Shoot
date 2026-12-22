import AppKit
import CoreMedia

/// What the window remembers between two presses of its keys.
final class VideoEditingKeys {
    var shuttle = VideoShuttle()
    /// The item a run of nudges moves, and what ends the run's undo step.
    var nudge: (selection: VideoSelection, end: DispatchWorkItem)?
}

/// Playing with J, K and L, looping, and the keys for all of quick editing.
extension VideoEditorWindowController {

    /// False leaves the key to everything else that wants it.
    func handleQuickEditingKey(_ event: NSEvent, _ mods: NSEvent.ModifierFlags) -> Bool {
        if [123, 124].contains(event.keyCode), mods.contains(.option), editorDocument.selection != nil {
            // With nothing selected they step through the video, as they did.
            nudgeSelection(frames: (event.keyCode == 123 ? -1 : 1) * (mods.contains(.shift) ? 10 : 1))
            return true
        }
        endNudging()
        switch event.keyCode {
        case 125 where mods.isEmpty: nextEditAction(); return true
        case 126 where mods.isEmpty: previousEditAction(); return true
        case 53 where timeline.cutStart != nil: cancelCut(); return true
        default: break
        }
        guard mods.isEmpty else { return false }
        let characters = KeyboardShortcutMatcher.toolCharacters(for: event)
        if characters.contains("k") { shuttle(.stop, event); return true }
        if characters.contains("l") { shuttle(.forward, event); return true }
        if characters.contains("j") { shuttle(.back, event); return true }
        // Holding one of these is not asking for more of them.
        if characters.contains("m") { if !event.isARepeat { addMarkerAction() }; return true }
        if characters.contains("x") { if !event.isARepeat { cutToPlayheadAction() }; return true }
        return false
    }

    func handleQuickEditingKeyEquivalent(_ event: NSEvent) -> Bool {
        if KeyboardShortcutMatcher.matches(event, character: "d", modifiers: [.command]) { duplicateSelection(); return true }
        if KeyboardShortcutMatcher.matches(event, character: "l", modifiers: [.command]) { toggleLoopAction(); return true }
        return false
    }

    private func shuttle(_ key: VideoShuttle.Key, _ event: NSEvent) {
        let action = keys.shuttle.press(key, at: event.timestamp, isRepeat: event.isARepeat, rate: playback.isPlaying ? playback.rate : 0,
                                        normalRate: playback.previewRate, abilities: playback.shuttleAbilities)
        switch action {
        case .play(let rate)?:
            playback.shuttle(at: rate)
            timeline.followPlayhead(time: playback.currentSourceTime)
        case .stop?: playback.pause()
        case .stopAndGoBackOneSecond?: step(frames: -Int(max(1, 1 / editorDocument.frameDuration.seconds)))
        case nil: break
        }
        transport.setPreviewRate(playback.rate)
    }

    @objc func toggleLoopAction() {
        playback.loops.toggle()
        transport.loopButton.isActive = playback.loops
        transport.loopButton.setAccessibilitySelected(playback.loops)
    }

    /// A loop went back to where it starts. Someone who scrolled away to look
    /// at something else stays there.
    func loopWentRound() {
        if timeline.followsPlayhead { timeline.followPlayhead(time: playback.currentSourceTime) }
    }

    @objc func showShortcutsAction(_ sender: NSView) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        let view = VideoShortcutsView()
        PopoverHelper.show(view, size: view.frame.size, relativeTo: sender.bounds, of: sender, preferredEdge: .maxY,
                           appearance: NSAppearance(named: .darkAqua))
    }
}
