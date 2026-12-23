#if VIDEO_EDITOR_PROBE
import AppKit
import AVFoundation
import CoreMedia

/// Commands of `scripts/probe-video-editor.sh` for quick editing.
extension VideoEditorWindowController {
    /// - Returns: nil for a command that isn't one of these.
    func probeQuickEditing(_ command: String, _ args: [String]) -> String? {
        let doc = editorDocument!
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        switch command {
        case "speed-up":
            // speed-up idle|typing|cancel|off|<factor>
            switch args.first {
            case "idle": speedUp(.idle)
            case "typing": speedUp(.typing)
            case "cancel": cancelSpeedUp()
            case "off": removeSpeedUps()
            default: VideoDullParts(document: doc).choose(factor: number(0))
            }
        case "zooms-at-markers": addZoomsAtMarkers()
        case "chapters":
            let pieces = VideoRenderPlanner.pieces(project: doc.project, from: doc.project.trimStart, to: doc.project.trimEnd)
            let chapters = doc.chapters(in: pieces)
            return "chapters " + chapters.text.replacingOccurrences(of: "\n", with: " | ") + " hint=\(chapters.hint ?? "none")"
        case "loop": toggleLoopAction()
        case "duplicate": duplicateSelection()
        case "window-size": window?.setContentSize(NSSize(width: number(0), height: number(1)))
        case "shortcuts":
            let view = VideoShortcutsView()
            view.appearance = NSAppearance(named: .darkAqua)
            return probePicture(of: view, named: args.first ?? "shortcuts")
        case "quick-state":
            let speeds = doc.project.speeds.map { speed in
                String(format: "%.2f-%.2f×%.4g", speed.startTime, speed.endTime, speed.speedFactor) + (speed.automatic.map { " \($0)" } ?? "")
            }
            let waits = playback.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                ? " waits=\(playback.player.reasonForWaitingToPlay?.rawValue ?? "unknown")" : ""
            return String(format: "at=%.3f source=%.3f rate=%.2g", playback.currentOutputTime, playback.currentSourceTime, playback.rate)
                + " playing=\(playback.isPlaying) loops=\(playback.loops)\(waits) cut=\(timeline.cutStart.map { String(format: "%.2f", $0) } ?? "none") "
                + "undo=\(doc.canUndo) speeds=\(speeds) status=\(topBar.statusLabel.stringValue)"
        case "measure":
            // measure <count>: the average milliseconds of what happens all the time.
            let count = max(1, Int(number(0)))
            func each(_ work: (Int) -> Void) -> String {
                let start = CACurrentMediaTime()
                for index in 0..<count { autoreleasepool { work(index) } }
                return String(format: "%.3f", (CACurrentMediaTime() - start) * 1000 / Double(count))
            }
            let visible = timeline.visibleRect
            guard let picture = timeline.bitmapImageRepForCachingDisplay(in: visible) else { return "nothing visible" }
            let draw = each { _ in timeline.cacheDisplay(in: visible, to: picture) }
            let hover = each { index in
                let place = NSPoint(x: visible.minX + visible.width * CGFloat(index % 101) / 101, y: visible.minY + visible.height * CGFloat(index % 13) / 13)
                NSEvent.mouseEvent(with: .mouseMoved, location: timeline.convert(place, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
                    .map(timeline.mouseMoved)
            }
            let frame = each { index in playback.onTime?(doc.duration * Double(index % 97) / 97) }
            // Back to where it is: a picture taken next must show that.
            playback.onTime?(playback.currentSourceTime)
            var edits = "none"
            if let selection = doc.selection {
                doc.beginGesture()
                edits = each { index in timeline.nudge(selection, by: index % 2 == 0 ? 0.1 : -0.1) }
                doc.endGesture()
            }
            return "measure items=\(timeline.items.count) draw=\(draw) hover=\(hover) playhead=\(frame) nudge=\(edits)"
        default: return nil
        }
        return "ok \(command) \(args.joined(separator: " "))"
    }
}
#endif
