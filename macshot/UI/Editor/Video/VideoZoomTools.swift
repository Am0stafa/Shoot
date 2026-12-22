import Foundation

/// Going through an edit's zooms, and giving all of them what one has.
extension VideoEditorDocument {
    enum ZoomTrait { case level, speed }

    /// The zoom before or after the selected one. Without a selected zoom, the
    /// nearest that starts before or after `time`.
    func neighboringZoom(forward: Bool, from time: Double) -> VideoZoomSegment? {
        let zooms = project.zooms.sorted { $0.startTime < $1.startTime }
        guard case .zoom(let id) = selection, let index = zooms.firstIndex(where: { $0.id == id }) else {
            return forward ? zooms.first { $0.startTime > time } : zooms.last { $0.startTime < time }
        }
        let next = index + (forward ? 1 : -1)
        return zooms.indices.contains(next) ? zooms[next] : nil
    }

    /// Which zoom of the video it is, from 1.
    func number(ofZoom id: UUID) -> Int? {
        guard let zoom = project.zooms.first(where: { $0.id == id }) else { return nil }
        return project.zooms.filter { $0.startTime < zoom.startTime }.count + 1
    }

    /// One undo step. Automatic zooms stay automatic: Auto Zoom may still
    /// replace them.
    func giveAllZooms(_ trait: ZoomTrait, of id: UUID) {
        guard let model = project.zooms.first(where: { $0.id == id }) else { return }
        let window = fillWindow
        let (level, fadeIn, fadeOut) = (model.shownLevel(in: window), model.fadeIn, model.fadeOut)
        edit([.render, .segments]) { project in
            for zoom in project.zooms {
                switch trait {
                case .level: zoom.show(level: level, in: window)
                case .speed: (zoom.fadeIn, zoom.fadeOut) = (fadeIn, fadeOut)
                }
            }
        }
    }

    func removeAllZooms() {
        edit([.render, .segments]) { $0.zooms.removeAll() }
        // The one that was selected is gone.
        select(selection)
    }
}
