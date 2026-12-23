import AppKit
import CoreMedia

/// Clips, pictures and title cards shown between two moments of the recording.
extension VideoEditorWindowController {

    // MARK: Adding

    /// Several files picked at once are joined: they play one after another.
    @objc func addInsertMediaAction() {
        let time = playback.currentSourceTime
        pickFiles(Self.movieContentTypes + Self.pictureContentTypes) { [weak self] urls in
            self?.importInserts(from: VideoDroppedFiles.inNameOrder(urls), at: time)
        }
    }

    @objc func addTitleCardAction() {
        let card = VideoInsertSegment(kind: .card, atTime: playback.currentSourceTime,
                                      duration: VideoInsertSegment.defaultStillDuration)
        card.card.title = L("Title")
        addInserts([card])
        inspector.editCardTitle()
    }

    func importInserts(from urls: [URL], at time: Double) {
        importFiles(urls, prefix: "insert", fallbackExtension: "mov", status: L("Importing clip..."),
                    refusal: { Self.pictureRefusal($0) }) { [weak self] media in
            guard let self else { return }
            self.addInserts(media.map { VideoInsertSegment($0, atTime: time) }, areShown: !self.inspector.isInUse)
        }
    }

    /// One edit, so one Undo takes all of them out again.
    func addInserts(_ inserts: [VideoInsertSegment], areShown: Bool = true) {
        guard let first = inserts.first else { return }
        let project = editorDocument.project
        // Outside the trim it would never play.
        for insert in inserts { insert.atTime = min(max(project.trimStart, insert.atTime), project.trimEnd) }
        editorDocument.edit([.segments, .render, .timing]) { $0.inserts += inserts }
        if areShown { show(first) }
    }

    private func show(_ insert: VideoInsertSegment) {
        editorDocument.select(.insert(insert.id))
        playback.pause()
        playback.reveal(insert: insert.id, offset: VideoInsertPlan.firstWholePicture(of: insert))
    }

    // MARK: Changing

    func editCard(id: UUID) {
        guard let card = editorDocument.project.inserts.first(where: { $0.id == id && $0.kind == .card }) else { return }
        show(card)
        inspector.editCardTitle()
    }

    func replaceInsertMedia(id: UUID) {
        pickMedia(Self.movieContentTypes + Self.pictureContentTypes) { [weak self] url in self?.importReplacement(url, forInsert: id) }
    }

    func importReplacement(_ url: URL, forInsert id: UUID) {
        importMedia(from: url, prefix: "insert", fallbackExtension: "mov", status: L("Importing clip..."),
                    refusal: { Self.pictureRefusal($0) }) { [weak self] media in
            guard let self, self.editorDocument.project.inserts.contains(where: { $0.id == id }) else { return }
            self.editorDocument.edit([.segments, .render, .timing]) { p in p.inserts.first { $0.id == id }?.replaceMedia(with: media) }
            // The panel shows other rows for a picture than for a clip.
            self.inspector.rebuildWhenFree()
            guard !self.inspector.isInUse else { return }
            if let insert = self.editorDocument.project.inserts.first(where: { $0.id == id }) { self.show(insert) }
        }
    }

    func addInsertMenuItems(id: UUID, add: (String, String?, @escaping () -> Void) -> Void) {
        let project = editorDocument.project
        guard let insert = project.inserts.first(where: { $0.id == id }) else { return }
        func change(_ title: String, _ symbol: String, _ edit: @escaping (VideoProject) -> Void) {
            add(title, symbol) { [weak self] in
                self?.editorDocument.edit([.segments, .render, .timing], edit)
                if let insert = self?.editorDocument.project.inserts.first(where: { $0.id == id }) { self?.show(insert) }
            }
        }
        if insert.kind != .card {
            add(L("Replace…"), "arrow.triangle.2.circlepath") { [weak self] in self?.replaceInsertMedia(id: id) }
            let fills = insert.fit == .fill
            change(fills ? L("Fit in Frame") : L("Fill Frame"), fills ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { p in
                p.inserts.first { $0.id == id }?.fit = fills ? .fit : .fill
            }
        }
        // Only where there is another one to change places with.
        for (title, symbol, earlier) in [(L("Play Earlier"), "arrow.left", true), (L("Play Later"), "arrow.right", false)]
            where VideoInsertPlan.neighbour(of: id, earlier: earlier, in: project) != nil {
            change(title, symbol) { p in
                guard let index = p.inserts.firstIndex(where: { $0.id == id }),
                      let other = VideoInsertPlan.neighbour(of: id, earlier: earlier, in: p) else { return }
                p.inserts.swapAt(index, other)
            }
        }
        change(L("Move to Start"), "arrow.left.to.line") { VideoInsertPlan.move(id, toStart: true, in: $0) }
        change(L("Move to End"), "arrow.right.to.line") { VideoInsertPlan.move(id, toStart: false, in: $0) }
    }

    /// I and O trim the recording at the playhead. With a clip selected and
    /// the playhead inside it they trim that clip instead: it begins or ends
    /// with the picture on screen. A slider is too coarse for that once a
    /// whole recording is joined.
    func trimSelectedClipAtPlayhead(start: Bool) -> Bool {
        guard case .insert(let id)? = editorDocument.selection, let now = playback.currentInsert, now.id == id,
              let clip = editorDocument.project.inserts.first(where: { $0.id == id }), clip.kind == .clip else { return false }
        let moment = clip.mediaStart + now.offset, frame = editorDocument.frameDuration.seconds
        playback.pause()
        editorDocument.edit([.segments, .render, .timing]) { p in
            let clip = p.inserts.first { $0.id == id }
            if start { clip?.trimHead(to: moment, exactly: true) } else { clip?.trimTail(to: moment + frame, exactly: true) }
        }
        // The same picture stays on screen, now the first one or the last.
        playback.reveal(insert: id, offset: start ? 0 : now.offset)
        return true
    }

    // MARK: The playhead inside an insert

    /// Any moment of the edit, for a user action like `seekAndReveal`.
    func goTo(_ time: Double) {
        playback.seek(toComposition: time)
        timeline.followPlayhead(time: playback.currentSourceTime)
    }

    func timelineCurrentInsert(_ timeline: VideoTimelineView) -> VideoTimelineMapping.InsertMoment? { playback?.currentInsert }

    func timeline(_ timeline: VideoTimelineView, show moment: VideoTimelineMapping.InsertMoment) {
        playback.pause()
        playback.reveal(insert: moment.id, offset: moment.offset)
    }

    func timeline(_ timeline: VideoTimelineView, showRecordingAt time: Double) { playback.seek(toRecordingAt: time) }

    func timeline(_ timeline: VideoTimelineView, canShow insert: VideoInsertSegment) -> Bool {
        playback?.planner.inserts.isReadable(insert) ?? true
    }

    /// Texts, blurs, drawings, pictures and webcam layouts belong to the recording,
    /// which an insert hides: selecting one shows it.
    func leaveInsertToEditSelection() {
        switch editorDocument.selection {
        case .zoom?, .censor?, .text?, .overlay?, .annotation?, .cameraLayout?: break
        default: return
        }
        guard !playback.isPlaying, playback.currentInsert != nil else { return }
        playback.seek(toRecordingAt: playback.currentSourceTime)
    }
}

extension VideoInsertSegment {
    /// An imported file as an insert that plays all of it.
    convenience init(_ media: VideoEditorWindowController.ImportedMedia, atTime time: Double) {
        self.init(kind: .picture, atTime: time, duration: Self.defaultStillDuration)
        replaceMedia(with: media)
    }

    /// Puts another file in this one's place. The moment, the look and the
    /// volume stay; so does the length, as far as the file reaches. A clip
    /// that played to the end does that again.
    func replaceMedia(with media: VideoEditorWindowController.ImportedMedia) {
        let info = media.info
        let playedAll = kind != .clip || mediaStart + duration >= mediaDuration - 0.05
        let isPicture = info.kind == .image
        fileName = media.fileName
        displayName = media.displayName
        mediaDuration = info.duration
        mediaSize = info.size
        hasAudio = info.hasAudio
        mediaBitrate = info.videoBitrate
        mediaStart = 0
        if isPicture { duration = kind == .picture ? duration : Self.defaultStillDuration }
        else { duration = max(Self.minDuration, playedAll ? info.duration : min(duration, info.duration)) }
        kind = isPicture ? .picture : .clip
    }
}
