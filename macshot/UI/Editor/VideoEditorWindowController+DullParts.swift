import AppKit

/// The search for parts to play faster that is running, if one is.
final class VideoDullPartsSearch {
    fileprivate(set) var kind: VideoSpeedSegment.Automatic?
    fileprivate var task: Task<Void, Never>?
    /// What the window says about it.
    fileprivate var status = ""

    func cancel() {
        task?.cancel()
        task = nil
        kind = nil
    }
}

/// Playing the dull parts of a recording faster, in one click.
extension VideoEditorWindowController {

    @objc func speedUpIdleTimeAction() { speedUp(.idle) }
    @objc func speedUpTypingAction() { speedUp(.typing) }

    /// Looks for the parts and places them. They replace what an earlier
    /// search of the same kind placed, and one Undo takes them back.
    func speedUp(_ kind: VideoSpeedSegment.Automatic) {
        guard dullParts.kind == nil else { return }
        dullParts.kind = kind
        dullParts.status = kind == .idle ? L("Looking for idle time…") : L("Looking for typing…")
        showStatus(dullParts.status, persist: true)
        let parts = VideoDullParts(document: editorDocument)
        dullParts.task = Task { [weak self] in
            let result: Result<[VideoDullParts.Span], Error>
            do { result = .success(try await parts.find(kind) { self?.showProgress($0, of: kind) }) } catch { result = .failure(error) }
            // Whoever cancelled it has said so, or closed the window.
            guard let self, !Task.isCancelled else { return }
            self.dullParts.cancel()
            switch result {
            case .success(let spans): self.place(spans, of: kind)
            case .failure(let error): self.showStatus(error.localizedDescription, isError: true)
            }
            self.inspector.searchChanged()
        }
        inspector.searchChanged()
    }

    private func showProgress(_ share: Double, of kind: VideoSpeedSegment.Automatic) {
        guard dullParts.kind == kind, saysItSearches else { return }
        dullParts.status = String(format: L("Looking for idle time… %d%%"), Int(share * 100))
        showStatus(dullParts.status, persist: true)
    }

    /// Something else may have been said since.
    private var saysItSearches: Bool { topBar.statusLabel.stringValue == dullParts.status }

    private func place(_ spans: [VideoDullParts.Span], of kind: VideoSpeedSegment.Automatic) {
        endNudging()
        let (count, saved) = VideoDullParts(document: editorDocument).apply(spans, as: kind)
        let time = VideoChapters.timestamp(Int(saved.rounded()), showsHours: saved >= 3600)
        switch count {
        case 0: showStatus(kind == .idle ? L("No idle time found") : L("No typing found"))
        case 1: showStatus(String(format: L("One part plays faster. The video is %@ shorter."), time))
        default: showStatus(String(format: L("%1$d parts play faster. The video is %2$@ shorter."), count, time))
        }
    }

    func cancelSpeedUp() {
        guard dullParts.kind != nil else { return }
        if saysItSearches { showStatus("") }
        dullParts.cancel()
        inspector.searchChanged()
    }

    func removeSpeedUps() {
        // A search still running would bring them back.
        cancelSpeedUp()
        VideoDullParts(document: editorDocument).removeAll()
        showStatus(L("Automatic speed-ups removed"))
    }
}
