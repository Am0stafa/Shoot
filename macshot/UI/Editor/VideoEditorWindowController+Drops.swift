import AppKit

/// Files dropped on the editor. On the timeline a movie or picture plays at
/// that moment, on the preview it lies over the recording; a sound is heard
/// from there on either way.
extension VideoEditorWindowController {

    func timeline(_ timeline: VideoTimelineView, drop files: VideoDroppedFiles, at time: Double) {
        guard canImportMedia() else { return }
        importInserts(from: files.media, at: time)
        importSounds(from: files.sounds, at: time)
    }

    /// - Parameter place: Where on the canvas they were dropped (0…1 from the top left).
    func dropOnPreview(_ files: VideoDroppedFiles, at place: CGPoint) {
        guard canImportMedia() else { return }
        playback.pause()
        let time = playback.currentSourceTime, heardFrom = playback.soundStartTime, center = contentPoint(at: place)
        importFiles(files.media, prefix: "overlay", fallbackExtension: "mov", status: L("Importing overlay..."),
                    refusal: { Self.pictureRefusal($0) }) { [weak self] media in self?.addOverlays(media, at: time, center: center) }
        importSounds(from: files.sounds, at: heardFrom)
    }

    /// The place on the recording that shows at a point of the canvas, also
    /// while the picture is zoomed in. A recording that fills the canvas moves
    /// under what lies on the picture, zoomed or not.
    private func contentPoint(at place: CGPoint) -> CGPoint {
        guard let layout = playback.planner.layout(for: editorDocument.project) else { return place }
        var place = place
        if layout.fill == nil, !playback.options.suspendCamera {
            let camera = playback.planner.snapshot(project: editorDocument.project, layout: layout, options: .init(), webcamTrackID: nil).camera
            let window = camera.state(at: playback.currentSourceTime).visibleRect
            place = CGPoint(x: window.minX + place.x * window.width, y: window.minY + place.y * window.height)
        }
        return layout.contentNormalized(forScene: place)
    }

    /// One edit, so one Undo takes all of them away again.
    private func addOverlays(_ media: [ImportedMedia], at time: Double, center: CGPoint) {
        guard !media.isEmpty else { return }
        let isShown = !inspector.isInUse
        if isShown { playback.pause() }
        editorDocument.beginGesture()
        var next = time
        for file in media {
            finishOverlayImport(file, at: next, replacing: nil, center: center)
            next = editorDocument.project.overlays.last.map { sourceTime($0.duration, after: $0.startTime) } ?? next
        }
        editorDocument.endGesture()
        if isShown { playback.seek(toRecordingAt: time) }
    }

    /// Each sound starts where the one before it ends.
    private func importSounds(from urls: [URL], at time: Double) {
        var next = time
        for url in urls {
            imports.add { [weak self] in
                guard let self else { return }
                let before = self.editorDocument.project.audioClips.count
                self.importSound(from: url, at: next, replacing: nil)
                self.imports.add(first: true) { [weak self] in
                    guard let self, let clip = self.editorDocument.project.audioClips.last,
                          self.editorDocument.project.audioClips.count > before else { return }
                    next = self.editorDocument.sounds.clock.end(of: clip)
                }
            }
        }
    }

    /// Where on the recording something that began at `start` and played for
    /// `seconds` of the edit ends.
    private func sourceTime(_ seconds: Double, after start: Double) -> Double {
        playback.sourceTime(forComposition: playback.compositionTime(forSource: start) + seconds)
    }
}
