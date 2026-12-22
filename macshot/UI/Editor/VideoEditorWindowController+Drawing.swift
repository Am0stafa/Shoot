import AppKit

/// The Annotate window belongs to the editor it was opened from: a drawing can
/// only go into that one's project.
extension VideoEditorWindowController {
    /// Closing the editor used to leave that window open, and its Done then did
    /// nothing at all.
    @objc func windowShouldClose(_ sender: NSWindow) -> Bool {
        annotator?.editorMayClose { [weak self] in self?.window?.close() } ?? true
    }

    /// Shows a drawing that just came from its window.
    func showFinished(_ drawing: VideoAnnotationSegment) {
        // Quit hands one over as well, maybe after the last save.
        editorDocument.saveNow(synchronously: true)
        if editorDocument.selection == nil { editorDocument.select(.annotation(drawing.id)) }
        // It starts with nothing on the screen, or with the beginning of a line.
        if !drawing.isWhole(at: playback.currentSourceTime) { seekAndReveal(drawing.holdTime) }
    }
}

extension VideoProject {
    /// `drawing` as it is in the project now. One that was deleted, or undone,
    /// while it was open in its window comes back: Done says that it is wanted.
    func drawing(_ drawing: VideoAnnotationSegment) -> VideoAnnotationSegment {
        if let current = annotations.first(where: { $0.id == drawing.id }) { return current }
        annotations.append(drawing)
        return drawing
    }
}
