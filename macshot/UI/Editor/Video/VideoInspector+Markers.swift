import AppKit

/// Settings of a marker: a named moment on the ruler.
extension VideoInspectorView {

    func buildMarkerPanel(id: UUID) {
        func index(_ p: VideoProject) -> Int? { p.markers.firstIndex { $0.id == id } }
        guard index(document.project) != nil else { return }
        add(liveTextField(L("Name"), get: { [unowned self] in
            index(document.project).map { document.project.markers[$0].title } ?? ""
        }, change: [.segments]) { p, title in
            guard let i = index(p) else { return }
            p.markers[i].title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(VideoMarker.maxTitleLength))
        })
    }
}
