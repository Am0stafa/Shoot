import AppKit

/// The panel for what happens when: the pace of the video and its markers.
extension VideoInspectorView {

    func buildTimelinePanel() {
        buildSpeedUpRows()
        buildMarkerList()
    }

    private func buildSpeedUpRows() {
        let parts = VideoDullParts(document: document)
        let isSpedUp = !VideoDullParts.applied(in: document.project).isEmpty
        let hasTyping = document.recording?.keys.contains(where: DullPartFinder.isTyping) == true
        add(InspectorSectionHeader(L("Speed Up")))
        let factors = VideoDullParts.factors
        let shown = { [weak self] () -> Int in
            // Undo brings back parts that play at another speed than the next ones will.
            let factor = self.flatMap { VideoDullParts.applied(in: $0.document.project).first?.speedFactor } ?? VideoDullParts.factor
            return factors.firstIndex(of: factor) ?? 0
        }
        let speed = InspectorPopupRow(title: L("Speed"), options: factors.map(VideoTimelineView.speedLabel), selected: shown()) {
            parts.choose(factor: factors[$0])
        }
        add(InspectorCard([speed]))
        add(searchButton(.idle, L("Speed Up Idle Time"), symbol: "hare", primary: !isSpedUp),
            searchButton(.typing, L("Speed Up Typing"), symbol: "keyboard", isEnabled: hasTyping))
        if isSpedUp {
            add(actionButton(L("Remove Automatic Speed-Ups"), symbol: "trash") { [weak self] in self?.controller?.removeSpeedUps() })
        }
        var text = String(format: L("Plays parts faster where nothing moves and nothing is heard for %d seconds or more. Everything you placed keeps its own speed."),
                          Int(DullPartFinder.shortestIdle))
        if !hasTyping { text += "\n" + L("Typing is only known in recordings made with Show Keystrokes.") }
        add(note(text, symbol: "gauge.with.dots.needle.67percent"))
        whenProjectChanges { [weak self, weak speed] in
            speed?.setSelected(shown())
            // Undo and the Delete key remove them as well.
            if let self, isSpedUp == VideoDullParts.applied(in: self.document.project).isEmpty { self.rebuildSoon() }
        }
    }

    /// Cancels the search while its kind is running. Only one runs at a time.
    private func searchButton(_ kind: VideoSpeedSegment.Automatic, _ title: String, symbol: String, primary: Bool = false,
                              isEnabled: Bool = true) -> VideoPillButton {
        let running = controller?.dullParts.kind
        if running == kind { return actionButton(L("Cancel"), symbol: "xmark") { [weak self] in self?.controller?.cancelSpeedUp() } }
        let button = actionButton(title, symbol: symbol, primary: primary && running == nil) { [weak self] in self?.controller?.speedUp(kind) }
        button.isEnabled = isEnabled && running == nil
        return button
    }

    /// A search began or ended. Another panel stays as it is: a text may be
    /// being typed there.
    func searchChanged() {
        if document.selection == nil, section == .timeline { rebuildInPlace() }
    }
}
