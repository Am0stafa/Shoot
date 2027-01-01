import AppKit

/// Stretches where the webcam takes another layout than its bubble.
extension VideoEditorWindowController {

    func addCameraLayout(at time: Double) {
        let project = editorDocument.project
        let taken = project.cameraLayouts.map { ($0.startTime, $0.endTime) }
        guard let gap = gap(around: time, in: taken) else {
            if let hit = project.cameraLayouts.first(where: { $0.startTime <= time && time < $0.endTime }) {
                editorDocument.select(.cameraLayout(hit.id))
            }
            return
        }
        guard let (start, end) = place(length: VideoCameraLayoutSegment.defaultDuration, around: time, in: gap) else {
            showStatus(L("Not enough room here"), isError: true)
            return
        }
        let segment = VideoCameraLayoutSegment(startTime: start, endTime: end)
        editorDocument.edit([.segments, .render]) { $0.cameraLayouts.append(segment) }
        editorDocument.select(.cameraLayout(segment.id))
    }

    func addCameraLayoutMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {
        for layout in VideoCameraLayoutSegment.Layout.allCases {
            add(VideoTimelineView.title(of: layout), VideoTimelineView.symbol(of: layout)) { [weak self] in
                self?.editorDocument.edit([.render, .segments]) { project in
                    project.cameraLayouts.first { $0.id == id }?.layout = layout
                }
            }
        }
    }
}
