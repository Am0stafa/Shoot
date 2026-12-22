import AppKit

/// Settings of a clip, picture or title card shown between two moments of
/// the recording.
extension VideoInspectorView {

    func buildInsertPanel(id: UUID) {
        func insert(_ p: VideoProject) -> VideoInsertSegment? { p.inserts.first { $0.id == id } }
        guard let shown = insert(document.project) else { return }
        if shown.kind != .card { add(note(shown.displayName, symbol: VideoTimelineView.symbol(of: shown))) }
        add(slider(L("Duration"), VideoInsertSegment.minDuration...min(VideoInsertSegment.maxStillDuration, shown.maxDuration),
                   get: { [unowned self] in insert(document.project)?.duration ?? VideoInsertSegment.defaultStillDuration },
                   format: { String(format: "%.1fs", $0) }, change: [.render, .segments, .timing]) { p, v in
            insert(p)?.duration = v
        })
    }
}
