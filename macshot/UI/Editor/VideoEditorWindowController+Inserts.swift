import AppKit

/// Clips, pictures and title cards shown between two moments of the recording.
extension VideoEditorWindowController {

    @objc func addInsertMediaAction() {
        let time = playback.currentSourceTime
        pickMedia(Self.movieContentTypes + Self.pictureContentTypes) { [weak self] url in
            self?.importInsert(from: url, at: time, replacing: nil)
        }
    }

    @objc func addTitleCardAction() {
        let card = VideoInsertSegment(kind: .card, atTime: playback.currentSourceTime,
                                      duration: VideoInsertSegment.defaultStillDuration)
        card.card.title = L("Title")
        addInsert(card)
    }

    func importInsert(from url: URL, at time: Double, replacing existingID: UUID?) {
        importMedia(from: url, prefix: "insert", fallbackExtension: "mov", status: L("Importing clip..."),
                    refusal: Self.pictureRefusal) { [weak self] media in
            guard let self else { return }
            let info = media.info
            self.addInsert(VideoInsertSegment(kind: info.kind == .image ? .picture : .clip, atTime: time,
                                              duration: info.kind == .image ? VideoInsertSegment.defaultStillDuration : info.duration,
                                              fileName: media.fileName, displayName: media.displayName,
                                              mediaDuration: info.duration, mediaSize: info.size))
        }
    }

    private func addInsert(_ insert: VideoInsertSegment) {
        editorDocument.edit([.segments, .render, .timing]) { $0.inserts.append(insert) }
        editorDocument.select(.insert(insert.id))
    }

    func addInsertMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {}
}
