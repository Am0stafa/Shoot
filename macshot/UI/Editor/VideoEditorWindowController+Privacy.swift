import AppKit

/// Finding private text in the recording, from the Add menu and the Privacy panel.
extension VideoEditorWindowController {

    func connectPrivacySearch() {
        let search = editorDocument.privacySearch
        search.onChange = { [weak self, weak search] in
            guard let self else { return }
            if search?.isSearching == true { self.showStatus(Self.searchingForPrivateText, persist: true) }
            self.inspector.privacySearchChanged()
            self.stage.overlay.needsDisplay = true
        }
        search.onProgress = { [weak self] in self?.showPrivacyProgress() }
        search.onFinish = { [weak self] in self?.showPrivacyEnding($0) }
    }

    /// Whether the list is on screen, and the outlines in the picture with it.
    var listsFindings: Bool { editorDocument.selection == nil && inspector.section == .privacy }

    /// Shows the panel, and starts to search unless there is a list already.
    @objc func findPrivateInformationAction() {
        let search = editorDocument.privacySearch
        inspector.show(section: .privacy)
        guard !search.isSearching, search.results == nil, !RedactionPreferences.enabledKinds.isEmpty else { return }
        search.start()
    }

    private static var searchingForPrivateText: String { L("Looking for private information…") }

    private func showPrivacyProgress() {
        inspector.refreshLiveValues()
        // Something else may have been said since.
        guard topBar.statusLabel.stringValue.hasPrefix(Self.searchingForPrivateText) else { return }
        showStatus("\(Self.searchingForPrivateText) \(Int(editorDocument.privacySearch.progress.share * 100))%", persist: true)
    }

    /// Whichever panel is open.
    private func showPrivacyEnding(_ ending: VideoPrivacySearch.Ending) {
        switch ending {
        case .done(let results) where !results.isComplete:
            showStatus(L("Some of the video couldn't be searched for private information. See the Privacy panel."), isError: true)
        case .done(let results) where results.entries.isEmpty:
            showStatus(L("No private information was found."))
        case .done(let results):
            showStatus(String(format: L("Private information found: %d. Choose what to hide in the Privacy panel."), results.entries.count))
        case .failed(let reason):
            showStatus(String(format: L("The search for private information stopped: %@"), reason), isError: true)
        case .cancelled:
            if topBar.statusLabel.stringValue.hasPrefix(Self.searchingForPrivateText) { showStatus("") }
        }
    }

    /// Goes to where a text can be read, and with every further click to the next time
    /// it is in sight.
    func showFinding(_ finding: PrivateFinding) {
        let moments = finding.moments(in: playback.finishedPieces), now = playback.currentSourceTime
        guard let first = moments.first else { return }
        let here = moments.lastIndex { abs($0 - now) < 0.05 }
        playback.pause()
        // Its frame, not the one before.
        seekAndReveal((here.map { moments[($0 + 1) % moments.count] } ?? first) + 0.002)
    }

    /// Goes to the next place that nobody could read, from the playhead on.
    func showUnreadPlace() { goToNext(of: editorDocument.privacySearch.results?.unread ?? []) }
}
