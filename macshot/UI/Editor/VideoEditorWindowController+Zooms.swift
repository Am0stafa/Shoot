import AppKit
import CoreMedia

/// Working on many zooms: from one to the next, and all at once.
extension VideoEditorWindowController {

    func goToZoom(forward: Bool) {
        guard let zoom = editorDocument.neighboringZoom(forward: forward, from: playback.currentSourceTime) else { return }
        editorDocument.select(.zoom(zoom.id))
        // Where the camera has arrived.
        seekAndReveal(min(zoom.startTime + zoom.fadeIn, (zoom.startTime + zoom.endTime) / 2))
    }

    func addZoomMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {
        guard editorDocument.project.zooms.count > 1 else { return }
        add(L("Use This Level for All Zooms"), "square.stack.3d.up") { [weak self] in self?.editorDocument.giveAllZooms(.level, of: id) }
        add(L("Use This Speed for All Zooms"), nil) { [weak self] in self?.editorDocument.giveAllZooms(.speed, of: id) }
    }
}
