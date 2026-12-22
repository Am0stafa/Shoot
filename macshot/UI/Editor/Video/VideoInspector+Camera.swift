import AppKit

/// The webcam's look: its bubble, what is seen in it, and the room behind
/// the person.
extension VideoInspectorView {

    /// Opens the Camera panel for a click on the bubble. Leaves it alone when
    /// it is open, so it keeps its place.
    func showCamera() {
        if section != .camera || document.selection != nil { show(section: .camera) }
    }

    func buildCameraPanel() {
        guard document.cameraURL != nil else {
            add(note(L("Turn on the camera before recording. macshot records it separately so you can move, resize, restyle or hide it here, and shrink it during zooms.")))
            return
        }
        add(toggle(L("Show camera"), get: { [unowned self] in self.look.camera.show }) { p, on in p.look.camera.show = on })
        let onlyInLayouts = note(L("The camera still appears in its layouts on the timeline."))
        add(onlyInLayouts)

        let shapes = VideoCameraStyle.Shape.allCases
        let shape = segments(L("Shape"), [L("Circle"), L("Square"), L("Wide"), L("Tall")],
                             get: { [unowned self] in shapes.firstIndex(of: self.look.camera.shape) ?? 0 }) { p, i in
            p.look.camera.shape = shapes[i]
        }
        let borderColor = colorRow(L("Border color"), get: { [unowned self] in self.look.camera.borderColor }) { p, color in
            p.look.camera.borderColor = color
        }
        let border = slider(L("Border"), VideoCameraStyle.borderRange, get: { [unowned self] in self.look.camera.borderWidth },
                            format: { $0 < 0.5 ? L("Off") : "\(Int($0.rounded())) px" }) { p, v in
            // Half a pixel would only make the light rim disappear.
            p.look.camera.borderWidth = v < 0.5 ? 0 : v
        }
        add(shape, InspectorCard([
            // Picking a size or position switches from the recorded placement to a fixed one.
            slider(L("Size"), VideoCameraStyle.sizeRange, get: { [unowned self] in self.look.camera.size },
                   format: { "\(Int(($0 * 100).rounded()))%" }) { p, v in
                p.look.camera.size = v
                p.look.camera.followsRecording = false },
            toggle(L("Mirror"), get: { [unowned self] in self.look.camera.mirror }) { p, on in p.look.camera.mirror = on },
            toggle(L("Shrink during zooms"), get: { [unowned self] in self.look.camera.shrinkOnZoom }) { p, on in
                p.look.camera.shrinkOnZoom = on },
            toggle(L("Shadow"), get: { [unowned self] in self.look.camera.shadow }) { p, on in p.look.camera.shadow = on },
            border, borderColor,
        ]))

        add(InspectorSectionHeader(L("Position")))
        let hasRecordedMoves = document.cameraPlacement != nil
        if hasRecordedMoves {
            // "Original": where the bubble was, including moves made while recording.
            add(toggle(L("Original"), get: { [unowned self] in self.look.camera.followsRecording }) {
                p, on in p.look.camera.followsRecording = on })
        }
        add(positionGrid(get: { [unowned self] in
            let camera = self.look.camera
            return camera.spot != nil || (hasRecordedMoves && camera.followsRecording) ? nil : camera.position
        }) { p, pos in
            p.look.camera.position = pos
            p.look.camera.spot = nil
            p.look.camera.followsRecording = false })
        // Which one wins.
        let replays = note(L("The camera replays its moves from the recording. Drag it in the preview, or pick a position or size, to place it yourself."))
        let placed = note(hasRecordedMoves
            ? L("Your placement replaces the moves made while recording. Turn on Original to replay them.")
            : L("Drag the camera in the preview to place it anywhere, or its corners to resize it. Double-click it to start over."))
        add(replays, placed)

        add(InspectorSectionHeader(L("Framing")))
        func offset(_ v: Double) -> String { "\(Int(((v - 0.5) * 200).rounded()))%" }
        add(InspectorCard([
            slider(L("Zoom"), VideoCameraStyle.zoomRange, get: { [unowned self] in self.look.camera.zoom },
                   format: { String(format: "%.1f×", $0) }) { p, v in p.look.camera.zoom = v },
            slider(L("Horizontal"), 0...1, get: { [unowned self] in self.look.camera.focus.x }, format: offset) { p, v in
                p.look.camera.focus.x = v },
            slider(L("Vertical"), 0...1, get: { [unowned self] in self.look.camera.focus.y }, format: offset) { p, v in
                p.look.camera.focus.y = v },
        ]))
        add(note(L("Hold Option and drag the camera in the preview to move the picture inside it.")))

        let backgrounds = VideoCameraStyle.Background.allCases
        add(segments(L("Background"), [L("Original"), L("Blur"), L("Remove")],
                     get: { [unowned self] in backgrounds.firstIndex(of: self.look.camera.background) ?? 0 }) { p, i in
            p.look.camera.background = backgrounds[i]
        })
        let blur = InspectorCard([
            slider(L("Blur"), 0...1, get: { [unowned self] in self.look.camera.blur },
                   format: { "\(Int(($0 * 100).rounded()))%" }) { p, v in p.look.camera.blur = v },
        ])
        let onThisMac = note(L("The person is found on this Mac. Nothing is uploaded."), symbol: "lock.shield")
        add(blur, onThisMac)

        // Rows that would change nothing fold away; the panel keeps its place.
        let showRows = { [weak self, weak onlyInLayouts, weak shape, weak border, weak borderColor, weak replays, weak placed,
                          weak blur, weak onThisMac] in
            guard let self else { return }
            let camera = self.look.camera
            let isCutOut = camera.background == .remove, follows = hasRecordedMoves && camera.followsRecording
            onlyInLayouts?.isHidden = camera.show || self.document.project.cameraLayouts.isEmpty
            shape?.isHidden = isCutOut
            border?.isHidden = isCutOut
            borderColor?.isHidden = isCutOut || camera.borderWidth == 0
            replays?.isHidden = !follows
            placed?.isHidden = follows
            blur?.isHidden = camera.background != .blur
            onThisMac?.isHidden = camera.background == .original
        }
        showRows()
        refreshers.append(showRows)
    }
}
