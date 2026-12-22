import AppKit

/// Markers: named moments on the ruler.
extension VideoEditorWindowController {

    @objc func addMarkerAction() { addMarker(at: playback.currentSourceTime) }

    func addMarker(at time: Double) {
        let time = min(max(0, time), editorDocument.duration)
        if let existing = editorDocument.project.markers.first(where: { abs($0.time - time) < 0.01 }) {
            editorDocument.select(.marker(existing.id))
            return
        }
        let marker = VideoMarker(time: time)
        editorDocument.edit([.segments]) { $0.markers.append(marker) }
        editorDocument.select(.marker(marker.id))
    }

    func addMarkerMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {}
}
