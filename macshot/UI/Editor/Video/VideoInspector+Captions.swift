import AppKit

/// The Captions panel.
extension VideoInspectorView {

    func buildCaptionsPanel() {
        let hasCaptions = !document.project.captions.isEmpty
        if document.audioTrackCount == 0 {
            add(note(L("This recording has no audio to transcribe.")))
        } else {
            add(actionButton(hasCaptions ? L("Regenerate Captions") : L("Generate Captions"), symbol: "waveform", primary: !hasCaptions) { [weak self] in
                self?.controller?.generateCaptions()
            })
            add(note(L("Captions are transcribed on this Mac. Nothing is uploaded."), symbol: "lock.shield"))
        }
        add(actionButton(L("Import Subtitles…"), symbol: "square.and.arrow.down") { [weak self] in self?.controller?.importSubtitles() })
        if hasCaptions {
            addCaptionStyle()
            addCaptionFiles()
        }
        if document.audioTrackCount > 0 { addPauses() }
    }

    private func addCaptionStyle() {
        add(InspectorSectionHeader(L("Captions")))
        add(toggle(L("Show captions"), get: { [unowned self] in self.look.captions.show }) { p, on in p.look.captions.show = on })
        add(InspectorCard([
            slider(L("Size"), 16...120, get: { [unowned self] in self.look.captions.fontSize },
                   format: { "\(Int($0.rounded())) pt" }) { p, v in p.look.captions.fontSize = v },
            toggle(L("Background"), get: { [unowned self] in self.look.captions.background }) { p, on in
                p.look.captions.background = on },
        ]))
        add(InspectorSectionHeader(L("Position")))
        add(positionGrid(get: { [unowned self] in self.look.captions.position }) { p, pos in p.look.captions.position = pos })
    }

    private func addCaptionFiles() {
        let export = VideoPillButton(title: L("Export Subtitles"), symbol: "doc.text", chevron: true, target: nil, action: nil)
        export.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let menu = ClosureTarget { [weak self, weak export] in
            guard let export else { return }
            self?.subtitleMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: export.bounds.maxY + 4), in: export)
        }
        export.target = menu
        export.action = #selector(ClosureTarget.run(_:))
        objc_setAssociatedObject(export, &ClosureTarget.key, menu, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        add(export)
        add(actionButton(L("Remove Captions"), symbol: "trash") { [weak self] in
            self?.document.edit([.render, .segments]) { $0.captions.removeAll() }
            self?.rebuildSoon()
        })
    }

    private func subtitleMenu() -> NSMenu {
        let menu = NSMenu()
        for format in SubtitleFormat.allCases {
            let target = ClosureTarget { [weak self] in self?.controller?.exportSubtitles(as: format) }
            let item = NSMenuItem(title: format.title, action: #selector(ClosureTarget.run(_:)), keyEquivalent: "")
            item.target = target
            // Menu items don't retain their target.
            item.representedObject = target
            menu.addItem(item)
        }
        return menu
    }

    /// Cuts dead air and “um” / “uh” in one click.
    private func addPauses() {
        add(InspectorSectionHeader(L("Pauses")))
        let hasAutoCuts = document.project.cuts.contains { $0.isAutomatic }
        let remove = actionButton(hasAutoCuts ? L("Remove Pauses Again") : L("Remove Pauses & Filler Words"), symbol: "scissors") { [weak self] in
            self?.controller?.removePauses()
        }
        // One run at a time; the status line shows it working.
        remove.isEnabled = controller?.isRemovingPauses != true
        add(remove)
        add(note(L("Cuts silences longer than 0.7 s and hesitations like “um”, keeping a little breathing room. Undo puts them back.")
                 + "\n" + L("Moments where something moves or changes on screen are kept, and so is everything you placed there, except music."),
                 symbol: "waveform.badge.minus"))
        guard hasAutoCuts else { return }
        // Also stops a run in progress, which would bring cuts back.
        add(actionButton(L("Restore Removed Pauses"), symbol: "arrow.uturn.backward") { [weak self] in
            self?.controller?.restorePauses()
            self?.rebuildSoon()
        })
    }

    // MARK: Selected caption

    func buildCaptionPanel(id: UUID) {
        func caption(_ project: VideoProject) -> VideoCaptionSegment? { project.captions.first { $0.id == id } }
        add(textField(L("Caption"), height: 64, get: { [unowned self] in caption(self.document.project)?.text ?? "" }) { p, text in
            guard let i = p.captions.firstIndex(where: { $0.id == id }) else { return }
            p.captions[i].edit(text)
        })
    }
}
