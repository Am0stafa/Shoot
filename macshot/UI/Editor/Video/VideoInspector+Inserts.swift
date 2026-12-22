import AppKit

/// Settings of a clip, picture or title card shown between two moments of
/// the recording.
extension VideoInspectorView {

    func buildInsertPanel(id: UUID) {
        guard let shown = document.project.inserts.first(where: { $0.id == id }) else { return }
        func value<T>(_ fallback: T, _ get: @escaping (VideoInsertSegment) -> T) -> () -> T {
            { [unowned self] in document.project.inserts.first { $0.id == id }.map(get) ?? fallback }
        }
        func set<T>(_ write: @escaping (VideoInsertSegment, T) -> Void) -> (VideoProject, T) -> Void {
            { project, value in project.inserts.first { $0.id == id }.map { write($0, value) } }
        }
        switch shown.kind {
        case .clip: titleLabel.stringValue = L("Clip")
        case .picture: titleLabel.stringValue = L("Picture")
        case .card: titleLabel.stringValue = L("Title Card")
        }

        if shown.kind == .card {
            let title = liveTextField(L("Title"), get: value("") { $0.card.title }, set: set { $0.card.title = $1 })
            title.identifier = Self.cardTitle
            add(InspectorCard([
                title,
                liveTextField(L("Subtitle"), height: 54, get: value("") { $0.card.subtitle }, set: set { $0.card.subtitle = $1 }),
                colorRow(L("Text"), get: value(.white) { $0.card.textColor }, set: set { $0.card.textColor = $1 }),
            ]))
            let color = colorRow(L("Background color"), get: value(.white) { $0.card.background }, set: set { $0.card.background = $1 })
            color.isHidden = shown.card.usesProjectBackground
            refreshers.append { [weak color] in color?.isHidden = value(true) { $0.card.usesProjectBackground }() }
            add(InspectorCard([
                toggle(L("Use the video's background"), get: value(true) { $0.card.usesProjectBackground },
                       set: set { $0.card.usesProjectBackground = $1 }),
                color,
            ]))
        } else {
            let isMissing = controller?.playback.planner.inserts.isReadable(shown) == false
            var detail = "\(Int(shown.mediaSize.width.rounded()))×\(Int(shown.mediaSize.height.rounded()))"
            if shown.kind == .clip { detail += " · " + VideoTimelineView.lengthLabel(shown.mediaDuration) }
            add(fileRow(symbol: VideoTimelineView.symbol(of: shown), name: shown.displayName, missing: isMissing, detail: detail),
                actionButton(L("Replace…"), symbol: "arrow.triangle.2.circlepath", primary: isMissing) { [weak self] in
                    self?.controller?.replaceInsertMedia(id: id)
                })
        }

        add(InspectorSectionHeader(L("Timing")))
        var timing: [NSView] = []
        if shown.kind == .clip {
            let length = max(VideoInsertSegment.minDuration * 2, shown.mediaDuration)
            timing = [
                insertSlider(L("Clip start"), 0...(length - VideoInsertSegment.minDuration), id: id, showsEnd: false,
                             get: value(0) { $0.mediaStart }) { $0.trimHead(to: $1) },
                insertSlider(L("Clip end"), VideoInsertSegment.minDuration...length, id: id, showsEnd: true,
                             get: value(0) { $0.mediaStart + $0.duration }) { $0.trimTail(to: $1) },
            ]
        } else {
            timing = [insertSlider(L("Duration"), 0.5...20, id: id, showsEnd: true, get: value(0) { $0.duration }) { $0.setLength($1) }]
        }
        timing.append(slider(L("Transition"), 0...VideoInsertSegment.maxTransition, get: value(0) { $0.transition },
                             format: { $0 < 0.05 ? L("Off") : String(format: "%.1fs", $0) },
                             set: set { $0.transition = ($1 * 20).rounded() / 20 }))
        add(InspectorCard(timing))

        guard shown.kind != .card else { return }
        add(segments(L("Size"), [L("Fit"), L("Fill the Frame")], get: value(0) { $0.fit == .fill ? 1 : 0 }, set: set { $0.fit = $1 == 1 ? .fill : .fit }))
        if shown.kind == .clip, shown.hasAudio {
            add(InspectorCard([slider(L("Volume"), VideoAudioClip.volumeRange, get: value(1) { $0.volume },
                                      format: { "\(Int(($0 * 100).rounded()))%" }, set: set { $0.volume = $1 })]))
        }
    }

    /// Changes how long an insert plays, and shows the picture that is
    /// chosen by it: the first one or the last one.
    private func insertSlider(_ title: String, _ range: ClosedRange<Double>, id: UUID, showsEnd: Bool, get: @escaping () -> Double,
                              set: @escaping (VideoInsertSegment, Double) -> Void) -> InspectorSliderRow {
        let row = InspectorSliderRow(title: title, min: range.lowerBound, max: range.upperBound, value: get(),
            format: { String(format: "%.1fs", $0) },
            onBegin: { [weak self] in self?.document.beginGesture() },
            onChange: { [weak self] value in
                guard let self else { return }
                self.document.edit([.render, .segments, .timing]) { p in p.inserts.first { $0.id == id }.map { set($0, value) } }
                guard let insert = self.document.project.inserts.first(where: { $0.id == id }) else { return }
                self.controller?.playback.pause()
                self.controller?.playback.reveal(insert: id, offset: showsEnd ? VideoInsertPlan.lastWholePicture(of: insert, in: self.document.project)
                                                                              : VideoInsertPlan.firstWholePicture(of: insert))
            },
            onEnd: { [weak self] in self?.document.endGesture() })
        refreshers.append { [weak row] in row?.setValue(get()) }
        return row
    }

    private static let cardTitle = NSUserInterfaceItemIdentifier("insert.card.title")

    /// Puts the cursor into a selected card's title, with all of it selected:
    /// the next thing typed replaces it.
    func editCardTitle() {
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.identifier == Self.cardTitle { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        field(in: self)?.selectText(nil)
    }
}
