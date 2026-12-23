import AppKit

/// The Captions panel.
extension VideoInspectorView {

    func buildCaptionsPanel() {
        followTranscription()
        let rows = captionRows
        if rows.isRunning { addTranscriptionProgress() }
        if rows.hasList {
            showCaptions()
            add(captionList)
        }
        if rows.hasCaptions {
            addCaptionStyle()
            addCaptionFiles()
        }
        if !rows.isRunning { addCaptionSources(again: rows.hasCaptions) }
        if document.audioTrackCount > 0 { addPauses() }
        var isUpToDate = true
        refreshers.append { [weak self] in
            guard let self else { return }
            if rows.hasList { self.showCaptions() }
            // The first caption brings the list and the style, the last one takes them along.
            guard isUpToDate, self.captionRows != rows else { return }
            isUpToDate = false
            // How far it is stands at the top.
            let starts = self.captionRows.isRunning && !rows.isRunning
            DispatchQueue.main.async { [weak self] in
                if starts { self?.rebuildFromTop() } else { self?.rebuildWhenFree() }
            }
        }
    }

    /// Shows the panel from its top, where the captions are, unless it is in use.
    func rebuildFromTop() {
        if isInUse { rebuildWhenFree() } else { rebuild() }
    }

    /// Has the list show the project's captions, or what was heard so far.
    private func showCaptions() {
        let heard = heardSoFar
        // What is typed now would be replaced in a moment.
        if heard != nil, captionList.partial == nil { endTyping() }
        captionList.refresh()
        captionList.show(partial: heard)
    }

    func captionListHost() -> CaptionListView.Host {
        CaptionListView.Host(
            goTo: { [weak self] in self?.controller?.show($0) },
            playhead: { [weak self] in self?.controller?.captionMoment ?? CaptionMoment(source: 0) },
            isPlaying: { [weak self] in self?.controller?.playback.isPlaying ?? false },
            say: { [weak self] in self?.controller?.showStatus($0) })
    }

    /// Where captions come from.
    private func addCaptionSources(again: Bool) {
        if document.audioTrackCount == 0, !hasVoiceover {
            add(note(L("This recording has no audio to transcribe.")))
        } else {
            addSpeechAudio()
            addSpeechLanguage()
            add(actionButton(again ? L("Regenerate Captions") : L("Generate Captions"), symbol: "waveform", primary: !again) { [weak self] in
                self?.controller?.generateCaptions()
            })
            add(note(L("Captions are transcribed on this Mac. Nothing is uploaded."), symbol: "lock.shield"))
        }
        add(actionButton(L("Import Subtitles…"), symbol: "square.and.arrow.down") { [weak self] in self?.controller?.importSubtitles() })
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
}
