import AppKit
import CoreMedia

/// Markers: named moments on the ruler, to come back to, to zoom to and to
/// make chapters of.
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

    func addMarkerMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {
        add(L("Zoom Here"), "plus.magnifyingglass") { [weak self] in self?.zoomAtMarker(id) }
        if editorDocument.project.markers.count > 1, !editorDocument.markersWithoutZoom.isEmpty {
            add(L("Add Zooms at Markers"), nil) { [weak self] in self?.addZoomsAtMarkers() }
        }
    }

    func goToMarker(_ id: UUID) {
        guard let marker = editorDocument.project.markers.first(where: { $0.id == id }) else { return }
        editorDocument.select(.marker(id))
        seekAndReveal(marker.time)
    }

    func moveMarker(_ id: UUID, to time: Double) {
        let time = min(max(0, time), editorDocument.duration)
        editorDocument.edit([.segments]) { p in
            guard let i = p.markers.firstIndex(where: { $0.id == id }) else { return }
            p.markers[i].time = time
            p.markers.sort { $0.time < $1.time }
        }
        seekAndReveal(time)
    }

    // MARK: Zooms

    /// The zoom that shows a marker: a new one, unless there is one.
    func zoomAtMarker(_ id: UUID) {
        guard let marker = editorDocument.project.markers.first(where: { $0.id == id }) else { return }
        guard let zoom = editorDocument.zoom(at: marker.time)?.id ?? editorDocument.addZooms(at: [marker.time]).first else {
            return showStatus(L("Not enough room here"), isError: true)
        }
        editorDocument.select(.zoom(zoom))
        seekAndReveal(marker.time)
    }

    @objc func addZoomsAtMarkers() {
        let added = editorDocument.addZooms(at: editorDocument.project.markers.map(\.time)).count
        switch added {
        case 0 where editorDocument.markersWithoutZoom.isEmpty: showStatus(L("Every marker has a zoom"))
        case 0: showStatus(L("Not enough room here"), isError: true)
        case 1: showStatus(L("Added a zoom"))
        default: showStatus(String(format: L("Added %d zooms"), added))
        }
    }

    // MARK: Chapters

    func copyChapters() {
        let chapters = editorDocument.chapters(in: playback.finishedPieces)
        guard !chapters.chapters.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chapters.text, forType: .string)
        showStatus(L("Chapters copied"))
    }
}
