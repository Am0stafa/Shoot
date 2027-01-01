import AppKit

/// Settings of a stretch where the webcam isn't its bubble.
extension VideoInspectorView {

    func buildCameraLayoutPanel(id: UUID) {
        func segment(_ p: VideoProject) -> VideoCameraLayoutSegment? { p.cameraLayouts.first { $0.id == id } }
        guard segment(document.project) != nil else { return }
        if document.cameraURL == nil {
            add(note(L("This recording has no separate camera, so camera layouts change nothing."), symbol: "exclamationmark.triangle"))
        }
        let layouts = VideoCameraLayoutSegment.Layout.allCases
        add(segments(L("Layout"), layouts.map { VideoTimelineView.title(of: $0) },
                     get: { [unowned self] in layouts.firstIndex(of: segment(document.project)?.layout ?? .fullScreen) ?? 0 },
                     change: [.render, .segments]) { p, i in segment(p)?.layout = layouts[i] })

        // One choice for every aspect ratio: a tall frame stacks the two.
        let sides = VideoCameraLayoutSegment.Side.allCases
        let side = segments(L("Camera side"), cameraIsStacked ? [L("Top"), L("Bottom")] : [L("Left Side"), L("Right Side")],
                            get: { [unowned self] in sides.firstIndex(of: segment(document.project)?.side ?? .trailing) ?? 1 },
                            change: [.render, .segments]) { p, i in segment(p)?.side = sides[i] }
        let share = InspectorCard([
            slider(L("Camera size"), VideoCameraLayoutSegment.splitRange,
                   get: { [unowned self] in segment(document.project)?.split ?? VideoCameraLayoutSegment.defaultSplit },
                   format: { "\(Int(($0 * 100).rounded()))%" }) { p, v in segment(p)?.split = v },
        ])
        add(side, share)
        let fullScreen = note(L("Zooms pause while the camera fills the frame. Texts, overlays and drawings that start in this stretch lie on the camera."))
        add(fullScreen)
        // Rows of the other layouts fold away; the panel keeps its place.
        let showRows = { [weak self, weak side, weak share, weak fullScreen] in
            guard let self, let layout = segment(document.project)?.layout else { return }
            side?.isHidden = layout != .sideBySide
            share?.isHidden = layout != .sideBySide
            fullScreen?.isHidden = layout != .fullScreen
        }
        showRows()
        refreshers.append(showRows)

        add(slider(L("Transition"), 0...VideoCameraLayoutSegment.maxTransition,
                   get: { [unowned self] in segment(document.project)?.transition ?? VideoCameraLayoutSegment.defaultTransition },
                   format: { String(format: "%.2fs", $0) }) { p, v in segment(p)?.transition = v })
        add(note(L("The camera moves into the layout and out of it. Layouts that touch flow into each other.")))
    }

    /// Side by side stacks recording and camera in a square or tall frame.
    private var cameraIsStacked: Bool {
        guard let size = VideoSceneGeometry.nativeCanvasSize(contentSize: document.contentSize, crop: document.project.crop,
                                                             frame: look.frame) else { return false }
        return size.height >= size.width
    }
}
