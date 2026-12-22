import AppKit

/// Settings of a marker, a named moment on the ruler, and the list of all:
/// zooms and chapters are made from them in one go.
extension VideoInspectorView {

    func buildMarkerPanel(id: UUID) {
        func index(_ p: VideoProject) -> Int? { p.markers.firstIndex { $0.id == id } }
        guard index(document.project) != nil else { return }
        add(textField(L("Name"), get: { [unowned self] in
            index(document.project).map { document.project.markers[$0].title } ?? ""
        }, change: [.segments]) { p, title in
            guard let i = index(p) else { return }
            p.markers[i].title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(VideoMarker.maxTitleLength))
        })
        add(InspectorCard([valueRow(L("Time"), markerTimeField(id: id)), valueRow(L("In the finished video"), finishedTimeLabel(id: id))]))
        add(actionButton(L("Zoom Here"), symbol: "plus.magnifyingglass", primary: true) { [weak self] in self?.controller?.zoomAtMarker(id) })
    }

    private func valueRow(_ title: String, _ value: NSView) -> NSView {
        let row = NSStackView(views: [VideoEditorStyle.label(title, size: 12), NSView(), value])
        row.orientation = .horizontal
        return row
    }

    /// Where it is on the ruler, to be typed over.
    private func markerTimeField(id: UUID) -> NSTextField {
        let shown = { [weak self] () -> String in
            VideoTransportBar.format(self?.document.project.markers.first { $0.id == id }?.time ?? 0)
        }
        let field = NSTextField(string: shown())
        field.translatesAutoresizingMaskIntoConstraints = false
        field.font = VideoEditorStyle.mono(12)
        field.alignment = .right
        field.setAccessibilityLabel(L("Time"))
        field.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let handler = ClosureTarget { [weak self, weak field] in
            guard let self, let field, field.stringValue != shown() else { return }
            if let time = VideoTimecode.seconds(from: field.stringValue) {
                self.controller?.moveMarker(id, to: time)
            } else {
                NSSound.beep()
            }
            field.stringValue = shown()
        }
        field.target = handler
        field.action = #selector(ClosureTarget.run(_:))
        field.cell?.sendsActionOnEndEditing = true
        objc_setAssociatedObject(field, &ClosureTarget.key, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        refreshers.append { [weak field] in
            guard let field, field.currentEditor() == nil else { return }
            field.stringValue = shown()
        }
        return field
    }

    private func finishedTimeLabel(id: UUID) -> NSTextField {
        let label = VideoEditorStyle.label("", size: 12, color: VideoEditorStyle.textSecondary)
        label.font = VideoEditorStyle.mono(12)
        whenProjectChanges { [weak self, weak label] in
            guard let self, let marker = self.document.project.markers.first(where: { $0.id == id }) else { return }
            label?.stringValue = self.controller?.playback.finishedTime(ofMoment: marker.time).map(VideoTransportBar.format)
                ?? L("Not shown")
        }
        return label
    }

    // MARK: All markers

    /// Below the selected one's settings too, so that one can go through them.
    func buildMarkerList() {
        let markers = document.project.markers.sorted { $0.time < $1.time }
        add(InspectorSectionHeader(L("All Markers")))
        guard !markers.isEmpty else {
            add(note(L("Press M where a moment matters, or use Mark Moment while you record. Each marker can become a zoom or a chapter."),
                     symbol: "flag"))
            return
        }
        let rows = markers.map { marker in VideoMarkerRow { [weak self] in self?.controller?.goToMarker(marker.id) } }
        let list = NSStackView(views: rows)
        list.orientation = .vertical
        list.spacing = 1
        list.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        list.wantsLayer = true
        list.layer?.backgroundColor = NSColor(white: 1, alpha: 0.045).cgColor
        list.layer?.cornerRadius = 10
        for row in rows { row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -8).isActive = true }
        add(list)

        let zooms = actionButton(L("Add Zooms at Markers"), symbol: "plus.magnifyingglass") { [weak self] in self?.controller?.addZoomsAtMarkers() }
        let copy = actionButton(L("Copy Chapters"), symbol: "list.bullet") { [weak self] in self?.controller?.copyChapters() }
        copy.toolTip = L("One line for each marker, for the description of a YouTube video")
        let rule = note("")
        let ruleText = rule.subviews.lazy.compactMap { $0 as? NSTextField }.first
        add(zooms, copy, rule)

        whenProjectChanges { [weak self, weak zooms, weak copy, weak rule] in
            guard let self, let playback = self.controller?.playback else { return }
            let now = self.document.project.markers.sorted { $0.time < $1.time }
            // One was added or removed without the selection changing.
            guard now.map(\.id) == markers.map(\.id) else { return self.rebuildSoon() }
            for (number, (row, marker)) in zip(rows, now).enumerated() {
                row.isActive = self.document.selection == .marker(marker.id)
                row.show(name: marker.title.isEmpty ? String(format: L("Marker %d"), number + 1) : marker.title, isNamed: !marker.title.isEmpty,
                         at: playback.finishedTime(ofMoment: marker.time))
            }
            zooms?.isEnabled = !self.document.markersWithoutZoom.isEmpty
            let chapters = self.document.chapters(in: playback.finishedPieces)
            copy?.isEnabled = !chapters.chapters.isEmpty
            ruleText?.stringValue = chapters.hint ?? ""
            rule?.isHidden = chapters.hint == nil
        }
    }

    /// Whether the panel stays where it is scrolled to when the selection
    /// changes. From marker to marker the click was in the list both show.
    func staysInPlace(from old: VideoSelection?, to new: VideoSelection?) -> Bool {
        if case .marker = old, case .marker = new { return true }
        return old == new
    }

    /// Runs `update` now and whenever the project has changed. The refreshers
    /// alone also run for every frame that plays.
    func whenProjectChanges(_ update: @escaping () -> Void) {
        var seen: UInt64?
        let refresh = { [weak self] in
            guard let self, self.document.revision != seen else { return }
            seen = self.document.revision
            update()
        }
        refreshers.append(refresh)
        refresh()
    }
}

extension VideoChapters {
    /// Why YouTube would not show them; nil when it does, or without any.
    var hint: String? {
        guard isTooFew || !tooShort.isEmpty else { return nil }
        let rule = String(format: L("YouTube shows chapters when there are at least %1$d and each lasts %2$d seconds or longer."), Self.fewest, Self.shortest)
        return tooShort.isEmpty ? rule : rule + "\n" + String(format: L("Too short: %@"), tooShort.map(\.title).joined(separator: ", "))
    }
}
