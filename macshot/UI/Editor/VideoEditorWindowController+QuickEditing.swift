import AppKit
import CoreMedia

/// Duplicating the selected item, moving it frame by frame, and cutting
/// between two moments.
extension VideoEditorWindowController {

    @objc func duplicateSelection() {
        guard let selection = editorDocument.selection else { return }
        endNudging()
        guard let copy = VideoItemCopies(document: editorDocument).duplicate(selection) else {
            return showStatus(L("Not enough room here"), isError: true)
        }
        editorDocument.select(copy)
    }

    // MARK: Moving frame by frame

    /// Presses in a row are one undo step.
    func nudgeSelection(frames: Int) {
        guard let selection = editorDocument.selection else { return }
        if keys.nudge?.selection != selection { endNudging() }
        if keys.nudge == nil { editorDocument.beginGesture() }
        keys.nudge?.end.cancel()
        timeline.nudge(selection, by: Double(frames) * editorDocument.frameDuration.seconds)
        let end = DispatchWorkItem { [weak self] in self?.endNudging() }
        keys.nudge = (selection, end)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: end)
    }

    /// Before anything else happens to the project, which would become part
    /// of the same undo step.
    func endNudging() {
        guard let nudge = keys.nudge else { return }
        nudge.end.cancel()
        keys.nudge = nil
        editorDocument.endGesture()
    }

    // MARK: Cutting between two moments

    @objc func cutToPlayheadAction() { cut(at: playback.currentSourceTime) }

    /// The first call marks one end, the second cuts from there to `time`,
    /// whichever way that is.
    func cut(at time: Double) {
        guard let start = timeline.cutStart else {
            timeline.cutStart = time
            return showStatus(Self.cutHint, persist: true)
        }
        cancelCut()
        let p = editorDocument.project
        guard let cut = VideoItemPlacement.cut(from: start, to: time, over: p.cuts.map { ($0.startTime, $0.endTime) },
                                               in: p.trimStart...max(p.trimStart, p.trimEnd), shortest: VideoCutSegment.minDuration) else {
            return showStatus(L("There is nothing to cut between these two points"), isError: true)
        }
        let segment = VideoCutSegment(startTime: cut.0, endTime: cut.1)
        editorDocument.edit([.segments, .render, .timing]) { project in
            project.cuts.removeAll { $0.startTime >= cut.0 && $0.endTime <= cut.1 }
            project.cuts.append(segment)
        }
        editorDocument.select(.cut(segment.id))
    }

    func cancelCut() {
        timeline.cutStart = nil
        // Something else may have been said since.
        if topBar.statusLabel.stringValue == Self.cutHint { showStatus("") }
    }

    private static var cutHint: String { L("The cut starts here. Press X again where it ends, or Esc to cancel.") }

    // MARK: Menus

    /// What the Add menu and the timeline's own offer for the next X.
    var cutMenuTitle: String { timeline.cutStart == nil ? L("Start a Cut Here") : L("Cut to Here") }

    /// More to do at a place on the timeline that holds nothing.
    func addQuickMenuItems(to menu: NSMenu, at time: Double) {
        for (title, symbol, action) in [(cutMenuTitle, "scissors", #selector(cutFromMenu(_:))),
                                        (L("Add Marker Here"), "flag", #selector(addMarkerFromMenu(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = VideoEditorStyle.symbol(symbol, size: 12)
            item.representedObject = time
            menu.addItem(item)
        }
    }

    @objc private func cutFromMenu(_ sender: NSMenuItem) { (sender.representedObject as? Double).map(cut(at:)) }
    @objc private func addMarkerFromMenu(_ sender: NSMenuItem) { (sender.representedObject as? Double).map(addMarker(at:)) }
}
