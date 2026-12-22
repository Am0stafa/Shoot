import AppKit

/// The rows of the zoom panels that are about more than one zoom.
extension VideoInspectorView {

    /// "‹ Zoom 3 of 12 ›" on top of a zoom's settings. In the panel for all of
    /// them the arrows start from the playhead.
    func addZoomNavigator(selected id: UUID? = nil) {
        let count = document.project.zooms.count
        guard count > (id == nil ? 0 : 1) else { return }
        let number = id.flatMap(document.number(ofZoom:))
        let back = navigationButton("chevron.left", L("Previous zoom")) { [weak self] in self?.controller?.goToZoom(forward: false) }
        let forth = navigationButton("chevron.right", L("Next zoom")) { [weak self] in self?.controller?.goToZoom(forward: true) }
        back.isEnabled = number != 1
        forth.isEnabled = number != count
        let label = VideoEditorStyle.label(number.map { String(format: L("Zoom %1$d of %2$d"), $0, count) } ?? String(format: L("Zooms: %d"), count),
                                           size: 12, color: VideoEditorStyle.textSecondary)
        label.alignment = .center
        label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let row = NSStackView(views: [back, label, forth])
        row.orientation = .horizontal
        row.spacing = 8
        add(row)
    }

    private func navigationButton(_ symbol: String, _ title: String, run: @escaping () -> Void) -> VideoIconButton {
        let handler = ClosureTarget(run)
        let button = VideoIconButton(symbol: symbol, size: 12, tooltip: title, target: handler, action: #selector(ClosureTarget.run(_:)))
        objc_setAssociatedObject(button, &ClosureTarget.key, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        button.widthAnchor.constraint(equalToConstant: 30).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    /// For a zoom that is as all of them should be.
    func addZoomForAllButtons(id: UUID) {
        guard document.project.zooms.count > 1 else { return }
        add(actionButton(L("Use This Level for All Zooms"), symbol: "square.stack.3d.up") { [weak self] in self?.document.giveAllZooms(.level, of: id) },
            actionButton(L("Use This Speed for All Zooms"), symbol: "timer") { [weak self] in self?.document.giveAllZooms(.speed, of: id) })
    }

    func addRemoveAllZoomsButton() {
        guard !document.project.zooms.isEmpty else { return }
        add(actionButton(L("Remove All Zooms"), symbol: "trash") { [weak self] in
            self?.document.removeAllZooms()
            self?.rebuildSoon()
        })
    }
}
