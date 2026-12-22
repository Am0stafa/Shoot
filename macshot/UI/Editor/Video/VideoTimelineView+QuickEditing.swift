import AppKit
import CoreMedia

/// The cut that waits for its other end: X was pressed once, and what a second
/// press would remove is drawn from there to the playhead.
final class VideoTimelineCutting {
    /// Where X was pressed first, on the recording's clock.
    var start: Double?
    let range = CALayer(), edge = CALayer()

    init() {
        range.backgroundColor = VideoEditorStyle.cut.withAlphaComponent(0.38).cgColor
        range.borderColor = VideoEditorStyle.cut.cgColor
        range.borderWidth = 1
        range.zPosition = 7
        edge.backgroundColor = VideoEditorStyle.cut.cgColor
        edge.cornerRadius = 1.5
        edge.zPosition = 9
        for layer in [range, edge] { layer.isHidden = true }
    }
}

extension VideoTimelineView {
    /// Where the pending cut begins; nil while there is none.
    var cutStart: Double? {
        get { cutting.start }
        set {
            cutting.start = newValue
            updatePendingCut(to: delegate?.timelineCurrentTime(self) ?? 0)
        }
    }

    /// Follows the playhead, 60 times a second while it plays.
    func updatePendingCut(to time: Double) {
        guard let start = cutting.start else {
            if !cutting.edge.isHidden { cutting.edge.isHidden = true; cutting.range.isHidden = true }
            return
        }
        let clip = laneRect(.clip), from = x(for: min(start, time)), to = x(for: max(start, time)), mark = x(for: start)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cutting.range.frame = CGRect(x: from, y: clip.minY, width: to - from, height: clip.height)
        cutting.edge.frame = CGRect(x: mark - 1.5, y: clip.minY - 3, width: 3, height: clip.height + 6)
        cutting.range.isHidden = to - from < 1
        cutting.edge.isHidden = false
        CATransaction.commit()
    }

    /// Moves the selected item by frames. Presses in a row are one undo step.
    func nudgeSelection(frames: Int) {
        guard let selection = document.selection else { return }
        document.extendRun(of: selection) { nudge(selection, by: Double(frames) * document.frameDuration.seconds) }
    }

    /// Moves an item in time without changing its length, as far as its
    /// neighbours and the ends of the recording let it.
    func nudge(_ selection: VideoSelection, by seconds: Double) {
        guard let item = items.first(where: { $0.selection == selection }) else { return }
        let project = document.project
        if case .insert(let id) = selection {
            // Outside the trim it wouldn't play.
            let time = min(max(project.trimStart, item.start + seconds), project.trimEnd)
            return document.edit(Self.dragChange(for: selection)) { $0.inserts.first { $0.id == id }?.atTime = time }
        }
        var end = item.end
        var others: [(Double, Double)] = []
        switch selection {
        case .zoom(let id): others = project.zooms.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
        case .speed(let id): others = project.speeds.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
        case .cameraLayout(let id): others = project.cameraLayouts.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
        case .caption(let id): others = project.captions.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
        // Their ends aren't on the recording's clock.
        case .freeze, .marker, .overlay, .audio: end = item.start
        case .cut, .text, .censor, .annotation, .insert: break
        }
        let delta = VideoItemPlacement.room(for: seconds, from: (item.start, end), others: others, in: 0...document.duration)
        guard delta != 0 else { return }
        apply(selection: selection, start: item.start + delta, end: item.end + delta, edge: .body)
    }
}
