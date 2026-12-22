import AppKit

/// Settings of a stretch where the webcam isn't its bubble.
extension VideoInspectorView {

    func buildCameraLayoutPanel(id: UUID) {
        func segment(_ p: VideoProject) -> VideoCameraLayoutSegment? { p.cameraLayouts.first { $0.id == id } }
        guard segment(document.project) != nil else { return }
        let layouts = VideoCameraLayoutSegment.Layout.allCases
        add(segments(L("Layout"), layouts.map(VideoTimelineView.title(of:)),
                     get: { [unowned self] in layouts.firstIndex(of: segment(document.project)?.layout ?? .fullScreen) ?? 0 },
                     change: [.render, .segments]) { p, i in segment(p)?.layout = layouts[i] })
        add(slider(L("Transition"), 0...VideoCameraLayoutSegment.maxTransition,
                   get: { [unowned self] in segment(document.project)?.transition ?? VideoCameraLayoutSegment.defaultTransition },
                   format: { String(format: "%.2fs", $0) }) { p, v in segment(p)?.transition = v })
    }
}
