import AppKit

/// Files dropped on the preview: a movie or picture lies over the recording
/// where it was dropped, a sound starts at the playhead.
extension VideoStageView {

    private var editor: VideoEditorWindowController? { window?.windowController as? VideoEditorWindowController }

    func acceptDroppedFiles() {
        registerForDraggedTypes([.fileURL])
        dropFrame.borderColor = VideoEditorStyle.overlay.cgColor
        dropFrame.backgroundColor = VideoEditorStyle.overlay.withAlphaComponent(0.12).cgColor
        dropFrame.borderWidth = 3
        dropFrame.cornerRadius = 5
        dropFrame.zPosition = 20
        dropFrame.isHidden = true
        layer?.addSublayer(dropFrame)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Cropping shows the recording alone, without anything on it.
        guard !isCropping, !VideoDroppedFiles(sender.draggingPasteboard).isEmpty else { return [] }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropFrame.frame = convert(canvasRectInOverlay, from: overlay).insetBy(dx: -3, dy: -3)
        dropFrame.isHidden = false
        CATransaction.commit()
        return .copy
    }

    /// What `draggingEntered` found stays true for the whole drag.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropFrame.isHidden ? [] : .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropFrame.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropFrame.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropFrame.isHidden = true
        let files = VideoDroppedFiles(sender.draggingPasteboard), canvas = canvasRectInOverlay
        guard let editor, !files.isEmpty, canvas.width > 0, canvas.height > 0 else { return false }
        // The overlay's top is y = 0, as on the canvas.
        let p = overlay.convert(sender.draggingLocation, from: nil)
        editor.dropOnPreview(files, at: CGPoint(x: (p.x - canvas.minX) / canvas.width, y: (p.y - canvas.minY) / canvas.height))
        return true
    }
}
