import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The video editor window: inspector on the left, the framed preview in the
/// middle, transport and a multi-lane timeline at the bottom.
final class VideoEditorWindowController: NSWindowController, NSWindowDelegate {

    private static var activeControllers: [VideoEditorWindowController] = []
    private var preparationJob: MediaExportCoordinator.Job?
    /// The file this editor was opened for (`openFileIdentity`).
    private var openedFile: URL?

    private(set) var editorDocument: VideoEditorDocument!
    private(set) var playback: VideoEditorPlayback!
    var exporter: VideoEditorExporter!
    var inspector: VideoInspectorView!
    var stage: VideoStageView!
    private var stageToolbar: VideoStageToolbar!
    var topBar: VideoEditorTopBar!
    var transport: VideoTransportBar!
    var timeline: VideoTimelineView!
    private var timelineScroll: NSScrollView!
    private var gutter: VideoTimelineGutter!
    private var observerID: UUID?
    private var wasPlayingBeforeScrub = false

    // Export state
    var exportSettings = VideoExportSettings.load()
    /// The export preset picked last in this window.
    var exportPresetID: String?
    var isExporting = false
    var activeExportJob: MediaExportCoordinator.Job?
    var savedURL: URL?
    var savedRevision: UInt64?
    private var statusTimer: Timer?
    private var captionTask: Task<Void, Never>?
    /// The Remove Pauses run in progress; one at a time.
    private var pauseTask: Task<Void, Never>?
    private var pauseRun: UUID?
    /// The take's transcript, kept for this window so removing pauses again
    /// (after an undo or a new trim) doesn't transcribe again.
    private var transcript: VideoCaptionTranscriber.Transcript?
    /// True while a frame grab or the annotator window is up, so a second
    /// "Annotate" press (menu, shortcut, or edit) can't open a second window.
    private var isAnnotatorOpen = false
    /// Files on their way into the project, one at a time.
    let imports = VideoImportQueue()
    let keys = VideoEditingKeys()
    let dullParts = VideoDullPartsSearch()
    /// The voice-over being recorded, and what covers the window meanwhile.
    var voiceover: (session: VoiceoverSession, overlay: VoiceoverOverlayView)?
    /// What the clean-up last said in the status line.
    var cleanupStatus = ""

    /// Opens a video in the editor, or brings its editor forward if it is
    /// already open.
    /// - Parameter deleteOnClose: Temporary input is removed after the editor
    ///   and its readers release it. Durable recordings are always retained.
    /// - Parameter exportFormat: Preselects the export format for this window
    ///   only (Record GIF opens its take ready to export a GIF). The user's
    ///   remembered format changes only if they pick one in the export panel.
    static func open(url: URL, deleteOnClose: Bool = true, exportFormat: VideoExportSettings.Format? = nil) {
        // Two editors on one video save the same project file, each over the
        // other's edits. One still preparing shows its window when it's ready.
        let file = url.openFileIdentity
        if let editor = activeControllers.first(where: { $0.openedFile == file }) {
            editor.window?.bringEditorForward()
            return
        }
        let controller = VideoEditorWindowController(window: nil)
        controller.openedFile = file
        if let exportFormat { controller.exportSettings.format = exportFormat }
        activeControllers.append(controller)
        // Every time, not only for the first editor (DockPresence).
        NSApp.setActivationPolicy(.regular)
        controller.prepare(url: url, deleteOnClose: deleteOnClose)
    }

    /// Video editors open or still preparing their video, minimized or not.
    /// Each keeps macshot in the Dock (DockPresence).
    static var openEditorCount: Int { activeControllers.count }

    /// The editors that have a video of the take in `folder` open, or are
    /// still preparing it.
    static func editors(ofTakeIn folder: URL) -> [VideoEditorWindowController] {
        let path = folder.openFileIdentity.path
        return activeControllers.filter { $0.openedFile?.deletingLastPathComponent().path == path }
    }

    private func prepare(url: URL, deleteOnClose: Bool) {
        var prepared: PreparedVideoSource?
        let job = MediaExportCoordinator.shared.start(title: url.lastPathComponent, status: L("Preparing video..."),
            operation: { cancellation, progress in
                let source = try await MediaExportIO.perform {
                    try VideoSourceSnapshot.prepare(url: url, deleteOnClose: deleteOnClose,
                                                    cancellation: cancellation, progress: progress)
                }
                prepared = try await PreparedVideoSource.load(source)
                try cancellation.beginPublication()
            }, completion: { [weak self] result in
                guard let self else { return }
                self.preparationJob = nil
                switch result {
                case .success:
                    if let prepared, self.show(prepared: prepared) {
                        // A GIF opened in its own viewer, which hands focus
                        // back when it closes. Kept here, this controller
                        // would stop every later video editor's close from
                        // doing the same and from leaving the Dock.
                        if self.editorDocument == nil { Self.activeControllers.removeAll { $0 === self } }
                        return
                    }
                    (NSApp.delegate as? AppDelegate)?.showFailureToast(CocoaError(.fileReadUnknown).localizedDescription)
                case .failure(let error):
                    if !(error is CancellationError) {
                        (NSApp.delegate as? AppDelegate)?.showFailureToast(error.localizedDescription)
                    }
                }
                Self.activeControllers.removeAll { $0 === self }
                (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
            })
        preparationJob = job
        MediaExportProgressController.show(for: job)
    }

    private func show(prepared: PreparedVideoSource) -> Bool {
        guard let asset = prepared.asset else {
            // Animated GIF input: AVFoundation cannot edit it; show a viewer.
            return GIFPreviewController.show(prepared: prepared, owner: self)
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return false }
        let editorDocument = VideoEditorDocument(prepared: prepared, asset: asset)
        self.editorDocument = editorDocument
        playback = VideoEditorPlayback(document: editorDocument)
        exporter = VideoEditorExporter(document: editorDocument)

        let visible = screen.visibleFrame
        let width = min(visible.width * 0.9, max(1100, visible.width * 0.84))
        let height = min(visible.height * 0.92, max(720, visible.height * 0.86))
        let window = VideoEditorWindow(contentRect: NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                                                           width: width, height: height),
                                       styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                       backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = VideoEditorStyle.window
        window.minSize = NSSize(width: 980, height: 640)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.title = RecordingSessionStore.displayName(forMovie: prepared.snapshot.originalURL)
        RecordingSessionStore.noteMovieOpened(prepared.snapshot.originalURL)
        window.setFrameAutosaveName("macshot.videoEditor")
        window.delegate = self
        window.editor = self
        self.window = window
        buildInterface(in: window)
        #if VIDEO_EDITOR_PROBE
        // Scripted probes must not take focus from whatever the user is doing.
        window.orderBack(nil)
        #else
        window.bringEditorForward()
        #endif
        window.makeFirstResponder(timeline)
        return true
    }

    // MARK: Interface

    private func buildInterface(in window: NSWindow) {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = VideoEditorStyle.window.cgColor
        window.contentView = root

        topBar = VideoEditorTopBar(target: self)
        inspector = VideoInspectorView(document: editorDocument)
        inspector.controller = self
        inspector.translatesAutoresizingMaskIntoConstraints = false
        stageToolbar = VideoStageToolbar(target: self)
        stage = VideoStageView(document: editorDocument, playback: playback)
        stage.translatesAutoresizingMaskIntoConstraints = false
        transport = VideoTransportBar(target: self)
        transport.setPreviewRate(playback.previewRate)

        timeline = VideoTimelineView(document: editorDocument)
        timeline.delegate = self
        timelineScroll = NSScrollView()
        timelineScroll.translatesAutoresizingMaskIntoConstraints = false
        timelineScroll.hasHorizontalScroller = true
        timelineScroll.hasVerticalScroller = true
        timelineScroll.autohidesScrollers = true
        timelineScroll.scrollerStyle = .overlay
        timelineScroll.drawsBackground = true
        timelineScroll.backgroundColor = VideoEditorStyle.panel
        timelineScroll.borderType = .noBorder
        timelineScroll.documentView = timeline
        timeline.translatesAutoresizingMaskIntoConstraints = true
        timelineScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(timelineScrolled),
                                               name: NSView.boundsDidChangeNotification, object: timelineScroll.contentView)
        gutter = VideoTimelineGutter()
        gutter.timeline = timeline
        gutter.translatesAutoresizingMaskIntoConstraints = false
        timeline.onLayoutChange = { [weak self] in self?.layoutTimeline() }
        timeline.onZoomChange = { [weak self] in self?.layoutTimeline() }

        let divider = NSBox()
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = VideoEditorStyle.separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        for view in [topBar!, inspector!, divider, stageToolbar!, stage!, transport!, gutter!, timelineScroll!] as [NSView] {
            root.addSubview(view)
        }
        let timelineHeight = timelineScroll.heightAnchor.constraint(equalToConstant: 230)
        timelineHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            inspector.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            inspector.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            inspector.widthAnchor.constraint(equalToConstant: VideoInspectorView.railWidth + VideoInspectorView.panelWidth),
            inspector.bottomAnchor.constraint(equalTo: transport.topAnchor),
            divider.leadingAnchor.constraint(equalTo: inspector.trailingAnchor),
            divider.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: transport.topAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            stageToolbar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            stageToolbar.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            stageToolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stage.topAnchor.constraint(equalTo: stageToolbar.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            stage.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: transport.topAnchor),

            transport.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            transport.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.bottomAnchor.constraint(equalTo: timelineScroll.topAnchor),

            gutter.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            gutter.widthAnchor.constraint(equalToConstant: 38),
            gutter.topAnchor.constraint(equalTo: timelineScroll.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: timelineScroll.bottomAnchor),
            timelineScroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            timelineScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            timelineScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            timelineHeight,
            timelineScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
        ])

        playback.onTime = { [weak self] t in self?.timeChanged(t) }
        playback.onPlayStateChange = { [weak self] playing in
            self?.transport.setPlaying(playing)
            self?.transport.setPreviewRate(self?.playback.rate ?? 1)
            self?.stage.isPlaying = playing
        }
        playback.onLoop = { [weak self] in self?.loopWentRound() }
        playback.onError = { [weak self] message in self?.showStatus(message, isError: true) }
        observerID = editorDocument.observe { [weak self] change in self?.documentChanged(change) }
        observeCleanup()
        restoreVoiceovers()
        topBar.titleLabel.stringValue = window.title
        refreshChrome()
        timeChanged(0)
        DispatchQueue.main.async { [weak self] in self?.layoutTimeline() }
        // Someone who marked moments while recording wants something from them.
        if editorDocument.isNewProject, !editorDocument.project.markers.isEmpty { inspector.show(section: .timeline) }
        // Like Screen Studio: a fresh recording opens with zooms already placed.
        if editorDocument.takesFirstAutoZoom() {
            DispatchQueue.main.async { [weak self] in self?.autoZoom(quiet: true) }
        }
    }

    private func layoutTimeline() {
        guard let timelineScroll, let timeline else { return }
        timeline.fitWidth = timelineScroll.contentView.bounds.width
        let size = timeline.intrinsicContentSize
        timeline.setFrameSize(NSSize(width: max(size.width, timelineScroll.contentView.bounds.width),
                                     height: max(size.height, timelineScroll.contentView.bounds.height)))
        timeline.needsDisplay = true
        gutter.needsDisplay = true
        timeline.updatePlayhead(time: playback.currentSourceTime)
    }

    @objc private func timelineScrolled() {
        gutter.needsDisplay = true
        timeline.requestThumbnailsIfNeeded()
    }

    func windowDidResize(_ notification: Notification) { layoutTimeline() }

    private func documentChanged(_ change: VideoEditChange) {
        if change.contains(.segments) || change.contains(.timing) || change.contains(.render) { layoutTimeline() }
        if change.contains(.history) || change.contains(.render) { refreshChrome() }
        if change.contains(.render) || change.contains(.timing) || change.contains(.segments) {
            if savedRevision != editorDocument.revision { savedURL = nil }
        }
        if change.contains(.selection) { leaveInsertToEditSelection() }
    }

    func refreshChrome() {
        topBar.undoButton.isEnabled = editorDocument.canUndo
        topBar.redoButton.isEnabled = editorDocument.canRedo
        transport.setMuted(editorDocument.project.muted)
        transport.durationLabel.stringValue = "/ " + VideoTransportBar.format(VideoRenderPlanner.outputDuration(project: editorDocument.project))
        let aspect = editorDocument.project.look.frame.aspect
        stageToolbar.aspectPopup.selectItem(at: VideoAspectRatio.allCases.firstIndex(of: aspect) ?? 0)
        stageToolbar.fillPopup.show(editorDocument.fillState)
        stageToolbar.cropButton.title = stage.isCropping ? L("Done") : L("Crop")
        stageToolbar.cropButton.fill = stage.isCropping ? VideoEditorStyle.accent : VideoEditorStyle.control
        stageToolbar.cropButton.textColor = stage.isCropping ? .white : VideoEditorStyle.textPrimary
        stageToolbar.resetCropButton.isHidden = !stage.isCropping
        transport.autoZoomButton.isHidden = !editorDocument.hasPointerData
        var subtitle: [String] = []
        if let size = exporter.nativeCanvasSize { subtitle.append("\(Int(size.width))×\(Int(size.height))") }
        subtitle.append(ByteCountFormatter.string(fromByteCount: editorDocument.fileSize, countStyle: .file))
        topBar.subtitleLabel.stringValue = subtitle.joined(separator: "  ·  ")
    }

    private func timeChanged(_ t: Double) {
        transport.timeLabel.stringValue = VideoTransportBar.format(playback.currentOutputTime)
        timeline.updatePlayhead(time: t)
        if playback.isPlaying { timeline.revealPlayhead(time: t, backwards: playback.rate < 0) }
        // An animated annotation/overlay's stage chrome and inspector values
        // are sampled at the playhead — keep them live while scrubbing.
        // Playback itself hides stage chrome (`hidesForPlayback`), and the
        // inspector's refresh is cheap, so this is safe unconditionally.
        stage.overlay.needsDisplay = true
        stage.cameraBubble.refresh()
        inspector.refreshLiveValues()
    }

    /// Play from a user action: the timeline follows the playhead again.
    /// (Playback resuming after an item swap is not a user action.)
    func startPlayback() {
        playback.play()
        timeline.followPlayhead(time: playback.currentSourceTime)
    }

    func togglePlayback() {
        if playback.isPlaying { playback.pause() } else { startPlayback() }
    }

    /// Seek for a user action (keys, buttons, menus): the timeline follows
    /// the playhead again and shows it, in either direction.
    func seekAndReveal(_ time: Double) {
        playback.seek(toSource: time)
        timeline.followPlayhead(time: playback.currentSourceTime)
    }

    // MARK: Window lifecycle

    func windowWillClose(_ notification: Notification) {
        voiceover?.session.finishNow()
        captionTask?.cancel()
        dullParts.cancel()
        cancelPauseRun()
        // Commit an in-progress inline text edit before the final save.
        stage?.tearDown()
        editorDocument?.saveNow(synchronously: true)
        inspector?.tearDown()
        timeline?.tearDown()
        playback?.tearDown()
        editorDocument?.sounds.cleaner.onChange = nil
        if let observerID { editorDocument?.removeObserver(observerID) }
        NotificationCenter.default.removeObserver(self)
        Self.activeControllers.removeAll { $0 === self }
        if Self.activeControllers.isEmpty { (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded() }
    }

    // MARK: Actions

    @objc func undoAction() { stage.overlay.endTextEditing(commit: true); inspector.endTyping(); endNudging(); editorDocument.undo() }
    @objc func redoAction() { stage.overlay.endTextEditing(commit: true); inspector.endTyping(); endNudging(); editorDocument.redo() }
    @objc func togglePlayAction() { togglePlayback() }

    @objc func showPreviewSpeedMenu(_ sender: NSView) {
        let menu = NSMenu()
        let rates: [Float] = [1, 1.5, 2]
        for rate in rates {
            let item = NSMenuItem(title: VideoTimelineView.speedLabel(Double(rate)),
                                  action: #selector(changePreviewRate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = rate
            item.state = rate == playback.previewRate ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func changePreviewRate(_ sender: NSMenuItem) {
        guard let rate = sender.representedObject as? Float else { return }
        playback.previewRate = rate
        transport.setPreviewRate(rate)
    }

    @objc func toggleMuteAction() {
        editorDocument.edit([.render]) { $0.muted.toggle() }
    }

    /// Edit boundaries for previous/next navigation.
    private var editBoundaries: [Double] {
        let p = editorDocument.project
        var times = [p.trimStart, p.trimEnd]
        for z in p.zooms { times += [z.startTime, z.endTime] }
        for c in p.cuts { times += [c.startTime, c.endTime] }
        for s in p.speeds { times += [s.startTime, s.endTime] }
        for f in p.freezes { times.append(f.atTime) }
        for t in p.texts { times += [t.startTime, t.endTime] }
        for c in p.censors { times += [c.startTime, c.endTime] }
        for a in p.annotations { times += [a.startTime, a.endTime] }
        for o in p.overlays { times += [o.startTime, min(o.startTime + o.duration, editorDocument.duration)] }
        for i in p.inserts { times.append(min(max(p.trimStart, i.atTime), p.trimEnd)) }
        for s in p.audioClips { times += [s.startTime, editorDocument.sounds.clock.end(of: s)] }
        for l in p.cameraLayouts { times += [l.startTime, l.endTime] }
        for m in p.markers { times.append(m.time) }
        return Array(Set(times)).sorted()
    }

    @objc func previousEditAction() {
        playback.pause()
        goTo(playback.editTimes(editBoundaries).last { $0 < playback.currentCompositionTime - 0.02 } ?? playback.editRange.lowerBound)
    }

    @objc func nextEditAction() {
        playback.pause()
        goTo(playback.editTimes(editBoundaries).first { $0 > playback.currentCompositionTime + 0.02 } ?? playback.editRange.upperBound)
    }

    @objc func timelineZoomIn() { timeline.zoom(by: 1.6, around: zoomAnchor) }
    @objc func timelineZoomOut() { timeline.zoom(by: 1 / 1.6, around: zoomAnchor) }
    @objc func timelineFit() { timeline.pointsPerSecond = 0; layoutTimeline(); timelineScroll.contentView.scroll(to: .zero) }
    /// The playhead while it is on screen, else the middle of the view.
    private var zoomAnchor: CGFloat {
        PlayheadFollowPolicy.zoomAnchor(visible: timelineScroll.contentView.bounds,
                                        playheadX: timeline.x(for: playback.currentSourceTime))
    }

    @objc func aspectChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let aspect = VideoAspectRatio(rawValue: raw) else { return }
        editorDocument.edit([.render]) { $0.look.frame.aspect = aspect }
        editorDocument.rememberLook()
        stage.needsLayout = true
    }

    @objc func fillChanged(_ sender: NSPopUpButton) { editorDocument.setFillsCanvas(sender.indexOfSelectedItem == 1) }

    @objc func toggleCrop() {
        stage.isCropping.toggle()
        if stage.isCropping { editorDocument.select(nil) }
        refreshChrome()
    }

    @objc func resetCrop() {
        editorDocument.edit([.render]) { $0.crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
    }

    @objc func showAddMenu(_ sender: NSView) {
        let menu = NSMenu()
        func item(_ title: String, _ symbol: String, _ lane: VideoTimelineView.Lane?, _ action: Selector? = nil, key: String = "") -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action ?? #selector(addMenuItem(_:)), keyEquivalent: key)
            entry.target = self
            entry.image = VideoEditorStyle.symbol(symbol, size: 12)
            if let lane { entry.representedObject = lane.rawValue }
            return entry
        }
        menu.addItem(item(L("Zoom"), "plus.magnifyingglass", .zoom))
        if editorDocument.hasPointerData { menu.addItem(item(L("Auto Zoom"), "wand.and.stars", nil, #selector(autoZoomAction))) }
        if !editorDocument.project.markers.isEmpty { menu.addItem(item(L("Add Zooms at Markers"), "flag", nil, #selector(addZoomsAtMarkers))) }
        menu.addItem(.separator())
        menu.addItem(item(L("Cut"), "scissors", .edits))
        menu.addItem(item(cutMenuTitle, "scissors", nil, #selector(cutToPlayheadAction)))
        let speed = item(L("Speed"), "gauge.with.dots.needle.67percent", nil, #selector(addSpeedAction))
        menu.addItem(speed)
        menu.addItem(item(L("Speed Up Idle Time"), "hare", nil, #selector(speedUpIdleTimeAction)))
        menu.addItem(item(L("Freeze Frame"), "snowflake", nil, #selector(addFreezeAction)))
        menu.addItem(.separator())
        menu.addItem(item(L("Text"), "textformat", .overlays))
        menu.addItem(item(L("Annotate"), "scribble.variable", nil, #selector(annotateAction)))
        let overlayItem = item(L("Overlay…"), "square.stack.3d.up", nil, #selector(addOverlayAction))
        menu.addItem(overlayItem)
        menu.addItem(item(L("Blur"), "eye.slash", nil, #selector(addBlurAction)))
        menu.addItem(.separator())
        let clipItem = item(L("Clip or Picture…"), "film.stack", nil, #selector(addInsertMediaAction))
        menu.addItem(clipItem)
        menu.addItem(item(L("Title Card"), "textformat.size", nil, #selector(addTitleCardAction)))
        let soundItem = item(L("Sound…"), "music.note", nil, #selector(addSoundAction))
        menu.addItem(soundItem)
        let voiceoverItem = item(L("Voiceover…"), "mic", nil, #selector(recordVoiceoverAction))
        menu.addItem(voiceoverItem)
        menu.addItem(.separator())
        if editorDocument.cameraURL != nil { menu.addItem(item(L("Camera Layout"), "person.crop.rectangle", .camera)) }
        menu.addItem(item(L("Timeline Marker"), "flag", nil, #selector(addMarkerAction)))
        if editorDocument.projectDirectory == nil {
            // Validation would enable them again.
            menu.autoenablesItems = false
            for importing in [overlayItem, clipItem, soundItem, voiceoverItem] {
                importing.isEnabled = false
                importing.toolTip = L("This project doesn't have a folder to import files into.")
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func addMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int, let lane = VideoTimelineView.Lane(rawValue: raw) else { return }
        addItem(lane, at: playback.currentSourceTime)
    }

    @objc private func addSpeedAction() { addSpeed(at: playback.currentSourceTime) }
    @objc private func addFreezeAction() { addFreeze(at: playback.currentSourceTime) }
    @objc private func addBlurAction() { addCensor(at: playback.currentSourceTime) }
    @objc private func annotateAction() { beginAnnotate() }
    @objc func autoZoomAction() { autoZoom() }

    // MARK: Adding items

    func addItem(_ lane: VideoTimelineView.Lane, at time: Double) {
        switch lane {
        case .zoom: addZoom(at: time)
        case .edits: addCut(at: time)
        case .overlays: addText(at: time)
        case .camera: addCameraLayout(at: time)
        case .audio: addSound(at: time)
        case .clip, .captions: break
        }
    }

    /// The free interval around `t` among ranges (e.g. existing zooms).
    func gap(around t: Double, in ranges: [(Double, Double)]) -> (Double, Double)? {
        if ranges.contains(where: { $0.0 <= t && t < $0.1 }) { return nil }
        let before = ranges.map(\.1).filter { $0 <= t }.max() ?? 0
        let after = ranges.map(\.0).filter { $0 > t }.min() ?? editorDocument.duration
        return (before, after)
    }

    func place(length: Double, around t: Double, in gap: (Double, Double)) -> (Double, Double)? {
        let room = gap.1 - gap.0
        guard room >= 0.3 else { return nil }
        let d = min(length, room)
        let start = min(max(gap.0, t - 0.25), gap.1 - d)
        return (start, start + d)
    }

    private func addZoom(at t: Double) {
        let p = editorDocument.project
        let ranges = p.zooms.map { ($0.startTime, $0.endTime) }
        guard let g = gap(around: t, in: ranges) else {
            if let hit = p.zooms.first(where: { $0.startTime <= t && t < $0.endTime }) { editorDocument.select(.zoom(hit.id)) }
            return
        }
        guard let (start, end) = place(length: 3.5, around: t, in: g) else { showStatus(L("Not enough room here"), isError: true); return }
        let follows = editorDocument.hasPointerData
        let center = editorDocument.recording?.rawPosition(at: t).map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) }
            ?? CGPoint(x: 0.5, y: 0.5)
        let transition = p.look.zoom.transition.duration
        let zoom = VideoZoomSegment(startTime: start, endTime: end, zoomLevel: editorDocument.defaultZoomLevel,
                                    center: center, fadeIn: transition, fadeOut: transition * 0.85, followsCursor: follows)
        editorDocument.edit([.segments, .render]) { $0.zooms.append(zoom) }
        editorDocument.select(.zoom(zoom.id))
    }

    private func addCut(at t: Double) {
        let p = editorDocument.project
        let start = min(max(p.trimStart, t - 0.5), max(p.trimStart, p.trimEnd - 1))
        let cut = VideoCutSegment(startTime: start, endTime: min(p.trimEnd, start + 1))
        guard cut.endTime - cut.startTime >= VideoCutSegment.minDuration else { return }
        editorDocument.edit([.segments, .render, .timing]) { $0.cuts.append(cut) }
        editorDocument.select(.cut(cut.id))
    }

    private func addSpeed(at t: Double) {
        let p = editorDocument.project
        guard let g = gap(around: t, in: p.speeds.map { ($0.startTime, $0.endTime) }),
              let (start, end) = place(length: 3, around: t, in: g) else {
            showStatus(L("Not enough room here"), isError: true)
            return
        }
        let speed = VideoSpeedSegment(startTime: start, endTime: end, speedFactor: 2)
        editorDocument.edit([.segments, .render, .timing]) { $0.speeds.append(speed) }
        editorDocument.select(.speed(speed.id))
    }

    private func addFreeze(at t: Double) {
        let time = min(max(0.001, t), editorDocument.duration - 0.001)
        if let existing = editorDocument.project.freezes.first(where: { abs($0.atTime - time) < 0.01 }) {
            editorDocument.select(.freeze(existing.id))
            return
        }
        let freeze = VideoFreezeSegment(atTime: time)
        editorDocument.edit([.segments, .render, .timing]) { $0.freezes.append(freeze) }
        editorDocument.select(.freeze(freeze.id))
    }

    /// Where something new starts: where it shows, in a recording that runs
    /// off the canvas too.
    /// - Parameter shown: The scene it shows in, when that isn't the usual one.
    private func startingRect(in shown: VideoSceneLayout? = nil, _ usual: (CGSize) -> CGRect) -> CGRect {
        (shown ?? playback.planner.layout(for: editorDocument.project))?.startingRect(usual) ?? usual(editorDocument.contentSize)
    }

    private func addText(at t: Double) {
        let start = min(max(0, t), max(0, editorDocument.duration - 3))
        let text = VideoTextSegment.withLastUsedStyle(startTime: start, endTime: min(editorDocument.duration, start + 3))
        text.text = L("Title")
        text.rect = VideoTextSegment.clampedRect(startingRect { _ in text.rect })
        editorDocument.edit([.segments, .render]) { $0.texts.append(text) }
        editorDocument.select(.text(text.id))
        playback.pause()
        seekAndReveal(start + 0.3)
    }

    private func addCensor(at t: Double) {
        let start = min(max(0, t), max(0, editorDocument.duration - 3))
        let censor = VideoCensorSegment(startTime: start, endTime: min(editorDocument.duration, start + 3), style: .blur)
        censor.rect = VideoCensorSegment.clampedRect(startingRect(in: stage.shownLayout) { _ in censor.rect })
        editorDocument.edit([.segments, .render]) { $0.censors.append(censor) }
        editorDocument.select(.censor(censor.id))
        playback.pause()
        seekAndReveal(start + 0.3)
    }

    // MARK: Pause-and-annotate

    /// Pauses on the current frame and opens the screenshot annotation
    /// toolkit over it (`VideoFrameAnnotator`). A non-empty result becomes a
    /// new `VideoAnnotationSegment` on the timeline.
    private func beginAnnotate() {
        guard !isAnnotatorOpen else { return }
        playback.pause()
        let t = playback.currentSourceTime
        isAnnotatorOpen = true
        let canvasSize = VideoAnnotationSegment.canvasSize(forContent: editorDocument.contentSize)
        grabFrame(at: t) { [weak self] cgImage in
            guard let self else { return }
            guard let cgImage else {
                self.isAnnotatorOpen = false
                self.showStatus(L("Couldn't capture this frame"), isError: true)
                return
            }
            VideoFrameAnnotator.open(frame: cgImage, canvasSize: canvasSize, annotations: [], title: L("Annotate Frame")) { [weak self] result in
                guard let self else { return }
                self.isAnnotatorOpen = false
                guard let result, !result.isEmpty else { return }
                self.appendAnnotationSegment(result, canvasSize: canvasSize, at: t)
            }
        }
    }

    private func appendAnnotationSegment(_ annotations: [Annotation], canvasSize: CGSize, at t: Double) {
        let trimEnd = editorDocument.project.trimEnd
        var start = t
        let end = min(start + VideoAnnotationSegment.defaultDuration, trimEnd)
        if end - start < VideoAnnotationSegment.minDuration {
            start = max(0, end - VideoAnnotationSegment.minDuration)
        }
        guard end > start, let data = AnnotationSerializer.encode(annotations) else { return }
        let defaults = VideoAnnotationSegment.lastUsedAnimationDefaults()
        let segment = VideoAnnotationSegment(startTime: start, endTime: end, canvasSize: canvasSize, annotationData: data,
                                             fadeIn: defaults.fadeIn, fadeOut: defaults.fadeOut,
                                             entrance: defaults.entrance, exit: defaults.exit, stagger: defaults.stagger)
        editorDocument.edit([.segments, .render]) { $0.annotations.append(segment) }
        editorDocument.select(.annotation(segment.id))
    }

    /// Re-opens an existing drawing for editing. Grabs the frame at the
    /// segment's start (the moment it was originally drawn over) so the
    /// canvas matches what the user drew on, then writes the result back as
    /// one undo step. An empty result (everything deleted) removes the segment.
    ///
    /// The stage's `offset` is baked into the annotations before opening
    /// (`Annotation.move`, converting the content-normalized offset to
    /// canvas points — bottom-left/y-up, so a positive content-space
    /// downward offset is a *negative* canvas-point dy) and reset to zero:
    /// otherwise a moved drawing would reopen looking unmoved (the editor
    /// only ever shows the annotations themselves, not the stage transform)
    /// and then jump back to its offset position on close. `scale`/`rotation`
    /// stay as segment-level transform — after editing, the pivot is simply
    /// recomputed from the new drawing, which is an acceptable reset of
    /// "what point it scales/rotates about" for a shape that just changed.
    func editAnnotation(id: UUID) {
        guard !isAnnotatorOpen, let segment = editorDocument.project.annotations.first(where: { $0.id == id }) else { return }
        playback.pause()
        isAnnotatorOpen = true
        let canvasSize = segment.canvasSize
        // An animated drawing's offset is keyframed, not `segment.offset` —
        // baking that (now-irrelevant) static field into the shapes would
        // apply a stale or meaningless shift. Non-animated behavior (offset
        // baked in, scale/rotation kept as a segment-level transform) is
        // unchanged.
        let bakedOffset = VideoKeyframeEditing.isAnimated(segment.keyframes) ? .zero : segment.offset
        let startingAnnotations = segment.annotations
        if bakedOffset != .zero {
            let delta = VideoAnnotationSegment.canvasDelta(forContentOffset: bakedOffset, canvasSize: canvasSize)
            for annotation in startingAnnotations { annotation.move(dx: delta.x, dy: delta.y) }
        }
        grabFrame(at: segment.startTime) { [weak self] cgImage in
            guard let self else { return }
            guard let cgImage else {
                self.isAnnotatorOpen = false
                self.showStatus(L("Couldn't capture this frame"), isError: true)
                return
            }
            VideoFrameAnnotator.open(frame: cgImage, canvasSize: canvasSize, annotations: startingAnnotations,
                                     title: L("Annotate Frame")) { [weak self] result in
                guard let self else { return }
                self.isAnnotatorOpen = false
                guard let result else { return }
                self.editorDocument.edit([.segments, .render, .timing]) { project in
                    if result.isEmpty {
                        project.annotations.removeAll { $0.id == id }
                    } else if let data = AnnotationSerializer.encode(result),
                              let seg = project.annotations.first(where: { $0.id == id }) {
                        seg.offset = .zero
                        // The annotation count feeds into `holdTime` (stagger
                        // multiplies by count - 1), so adding or removing
                        // items here can move it — keep an attached freeze
                        // with it, in this same undo step.
                        let oldHold = seg.holdTime
                        seg.annotationData = data
                        self.editorDocument.relocateAnnotationFreeze(in: project, from: oldHold, to: seg.holdTime)
                    }
                }
                if result.isEmpty, self.editorDocument.selection == .annotation(id) { self.editorDocument.select(nil) }
            }
        }
    }

    /// The asset is only read off the main actor by the frame-grab task,
    /// exactly like the timeline's thumbnail and waveform generators.
    private struct FrameGrabInput: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
    }

    /// Grabs the exact upright, uncropped frame at `time` from the untouched
    /// source asset — not the (possibly cropped/zoomed) preview composition —
    /// so canvas points drawn here map directly via `VideoAnnotationSegment`.
    /// Where the webcam fills the picture, a drawing lies on the webcam.
    private func grabFrame(at time: Double, completion: @escaping (CGImage?) -> Void) {
        guard !playback.planner.liesOnWebcam(startingAt: time) else {
            Task { completion(try? await exporter.webcamPicture(at: time)) }
            return
        }
        let input = FrameGrabInput(asset: editorDocument.asset)
        let lease = editorDocument.source.lease
        Task {
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                let generator = AVAssetImageGenerator(asset: input.asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                defer { withExtendedLifetime(lease) {} }
                return try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil)
            }.value
            completion(image)
        }
    }

    // MARK: Overlay import

    @objc private func addOverlayAction() {
        let time = playback.currentSourceTime
        pickMedia(Self.movieContentTypes + Self.pictureContentTypes) { [weak self] url in
            self?.importOverlay(from: url, at: time, replacing: nil)
        }
    }

    /// Re-imports media for an existing overlay, keeping its timing and
    /// placement (start, duration/rect) — only the underlying file and its
    /// probed metadata change. Reachable from the inspector's "Replace
    /// Media…" button and the timeline's context menu.
    func replaceOverlayMedia(id: UUID) {
        guard editorDocument.project.overlays.contains(where: { $0.id == id }) else { return }
        pickMedia(Self.movieContentTypes + Self.pictureContentTypes) { [weak self] url in
            self?.importOverlay(from: url, at: self?.playback.currentSourceTime ?? 0, replacing: id)
        }
    }

    func importOverlay(from url: URL, at time: Double, replacing existingID: UUID?) {
        importMedia(from: url, prefix: "overlay", fallbackExtension: "mov", status: L("Importing overlay..."),
                    refusal: { Self.pictureRefusal($0) }) { [weak self] media in
            self?.finishOverlayImport(media, at: time, replacing: existingID)
        }
    }

    func finishOverlayImport(_ media: ImportedMedia, at time: Double, replacing existingID: UUID?, center: CGPoint? = nil) {
        let info = media.info
        let kind: VideoOverlaySegment.Kind = info.kind == .image ? .image : .video
        if let existingID {
            editorDocument.edit([.segments, .render, .timing]) { project in
                guard let seg = project.overlays.first(where: { $0.id == existingID }) else { return }
                seg.fileName = media.fileName
                seg.displayName = media.displayName
                seg.kind = kind
                seg.mediaDuration = info.duration
                seg.mediaSize = info.size
                seg.mediaStart = 0
                let cap = kind == .image ? .greatestFiniteMagnitude : max(VideoOverlaySegment.minDuration, info.duration)
                seg.duration = min(max(VideoOverlaySegment.minDuration, seg.duration), cap)
            }
            editorDocument.select(.overlay(existingID))
        } else {
            let trimEnd = editorDocument.project.trimEnd
            let start = min(max(0, time), max(0, trimEnd - VideoOverlaySegment.minDuration))
            let duration = kind == .image ? VideoOverlaySegment.defaultImageDuration
                : max(VideoOverlaySegment.minDuration, min(info.duration, trimEnd - start))
            var rect = startingRect { VideoOverlaySegment.defaultRect(mediaSize: info.size, contentSize: $0) }
            if let center {
                // Where it was dropped, as far as the picture reaches.
                rect.origin = CGPoint(x: min(max(0, center.x - rect.width / 2), max(0, 1 - rect.width)),
                                      y: min(max(0, center.y - rect.height / 2), max(0, 1 - rect.height)))
            }
            let segment = VideoOverlaySegment(kind: kind, fileName: media.fileName, displayName: media.displayName,
                                              startTime: start, duration: duration, mediaDuration: info.duration,
                                              mediaSize: info.size, rect: rect)
            editorDocument.edit([.segments, .render]) { $0.overlays.append(segment) }
            editorDocument.select(.overlay(segment.id))
        }
        if kind == .video, !info.hasAlpha {
            showStatus(L("This video has no transparency — it will cover the picture"))
        }
    }

    func autoZoom(quiet: Bool = false) {
        guard let recording = editorDocument.recording else { return }
        let p = editorDocument.project
        let manual = p.zooms.filter { !$0.isAutomatic }.map { $0.startTime...$0.endTime }
        let track = editorDocument.cursorTrack(onReady: {})
        let suggestions = AutoZoomPlanner.suggestions(recording: recording, track: track, range: p.trimStart...p.trimEnd,
                                                      level: CGFloat(p.look.zoom.defaultLevel), avoiding: manual)
        guard !suggestions.isEmpty else {
            if !quiet { showStatus(L("No clicks or typing found to zoom into"), isError: true) }
            return
        }
        let transition = p.look.zoom.transition.duration
        editorDocument.edit([.segments, .render]) { project in
            project.zooms.removeAll { $0.isAutomatic }
            for s in suggestions {
                project.zooms.append(VideoZoomSegment(startTime: s.start, endTime: s.end, zoomLevel: s.level, center: s.center,
                                                      fadeIn: transition, fadeOut: transition * 0.85,
                                                      followsCursor: true, isAutomatic: true))
            }
        }
        showStatus(String(format: L("Added %d zooms"), suggestions.count))
    }

    // MARK: Context menus

    func menu(for selection: VideoSelection) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String?, _ block: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runMenuBlock(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuBlock(block)
            if let symbol { item.image = VideoEditorStyle.symbol(symbol, size: 12) }
            menu.addItem(item)
        }
        switch selection {
        case .zoom(let id):
            for level in [1.25, 1.5, 1.8, 2.2, 3.0] {
                add(String(format: "%.2g×", level), nil) { [weak self] in
                    guard let self else { return }
                    let window = self.editorDocument.fillWindow
                    self.editorDocument.edit([.render, .segments]) { $0.zooms.first { $0.id == id }?.set(level: CGFloat(level), in: window) }
                }
            }
            menu.addItem(.separator())
            if editorDocument.hasPointerData {
                let follows = editorDocument.project.zooms.first { $0.id == id }?.followsCursor == true
                add(follows ? L("Hold Focus") : L("Follow Pointer"), follows ? "scope" : "cursorarrow.motionlines") { [weak self] in
                    self?.editorDocument.edit([.render, .segments]) { p in
                        guard let z = p.zooms.first(where: { $0.id == id }) else { return }
                        z.followsCursor.toggle()
                        z.takeOver(in: self?.editorDocument.fillWindow)
                    }
                }
            }
            addZoomMenuItems(id: id, add: add)
        case .speed(let id):
            for factor in VideoSpeedSegment.presetFactors {
                add(VideoTimelineView.speedLabel(factor), nil) { [weak self] in
                    self?.editorDocument.edit([.render, .segments, .timing]) { $0.speeds.first { $0.id == id }?.chooseFactor(factor) }
                }
            }
        case .freeze(let id):
            for d in VideoFreezeSegment.presetDurations {
                add(String(format: "%.2gs", d), nil) { [weak self] in
                    self?.editorDocument.edit([.render, .segments, .timing]) { $0.freezes.first { $0.id == id }?.holdDuration = d }
                }
            }
        case .censor(let id):
            for (title, style) in [(L("Blur"), VideoCensorSegment.Style.blur), (L("Pixelate"), .pixelate), (L("Solid"), .solid)] {
                add(title, nil) { [weak self] in
                    self?.editorDocument.edit([.render, .segments]) { $0.censors.first { $0.id == id }?.style = style }
                }
            }
        case .text(let id):
            add(L("Edit Text"), "character.cursor.ibeam") { [weak self] in self?.editText(id: id) }
        case .annotation(let id):
            add(L("Edit Drawing…"), "scribble.variable") { [weak self] in self?.editAnnotation(id: id) }
        case .overlay(let id):
            add(L("Replace Media…"), "arrow.triangle.2.circlepath") { [weak self] in self?.replaceOverlayMedia(id: id) }
        case .insert(let id):
            addInsertMenuItems(id: id, add: add)
        case .audio(let id):
            addSoundMenuItems(id: id, add: add)
        case .cameraLayout(let id):
            addCameraLayoutMenuItems(id: id, add: add)
        case .marker(let id):
            addMarkerMenuItems(id: id, add: add)
        case .cut, .caption:
            break
        }
        if menu.items.count > 0 { menu.addItem(.separator()) }
        add(L("Duplicate"), "plus.square.on.square") { [weak self] in self?.duplicateSelection() }
        add(L("Delete"), "trash") { [weak self] in self?.editorDocument.deleteSelection() }
        return menu
    }

    @objc private func runMenuBlock(_ sender: NSMenuItem) { (sender.representedObject as? MenuBlock)?.block() }

    private func editText(id: UUID) {
        guard let text = editorDocument.project.texts.first(where: { $0.id == id }) else { return }
        editorDocument.select(.text(id))
        playback.pause()
        if playback.currentSourceTime < text.startTime || playback.currentSourceTime > text.endTime {
            seekAndReveal((text.startTime + text.endTime) / 2)
        }
        DispatchQueue.main.async { [weak self] in self?.stage.overlay.beginTextEditing(id: id) }
    }

    // MARK: Keyboard

    enum EscapeAction: Equatable { case exitCrop, deselect, passThrough }

    /// What Esc does in the editor. It is the reflex for leaving Crop or
    /// deselecting, so it never cancels a running export: only the progress
    /// panel's Cancel button does.
    static func escapeAction(isCropping: Bool, hasSelection: Bool) -> EscapeAction {
        if isCropping { return .exitCrop }
        if hasSelection { return .deselect }
        return .passThrough
    }

    /// Handles editor shortcuts; returns false to let the event continue.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        if let handled = handleVoiceoverKey(event) { return handled }
        if let responder = window?.firstResponder as? NSTextView, responder.isEditable { return false }
        let mods = KeyboardShortcutMatcher.modifiers(in: event)
        // Arrows already play/scrub the video (below) at this same window
        // level. A spatial item (annotation/overlay) also wants arrows to
        // nudge it — those only take over while the stage itself has focus
        // and something spatial is selected, so playback scrubbing from
        // anywhere else in the window (the common case) is unaffected.
        if [123, 124, 125, 126].contains(event.keyCode), !mods.contains(.option), window?.firstResponder === stage.overlay,
           stage.overlay.nudgeSelection(keyCode: event.keyCode, shift: mods.contains(.shift)) {
            return true
        }
        if handleQuickEditingKey(event, mods) { return true }
        switch event.keyCode {
        case 49 where mods.isEmpty: togglePlayback(); return true
        case 123: mods.contains(.shift) ? seekBy(-1) : step(frames: -1); return true
        case 124: mods.contains(.shift) ? seekBy(1) : step(frames: 1); return true
        case 115: seekAndReveal(editorDocument.project.trimStart); return true
        case 119: playback.seekToEnd(); timeline.followPlayhead(time: playback.currentSourceTime); return true
        case 51 where editorDocument.selection != nil, 117 where editorDocument.selection != nil:
            editorDocument.deleteSelection(); return true
        case 53:
            switch Self.escapeAction(isCropping: stage.isCropping, hasSelection: editorDocument.selection != nil) {
            case .exitCrop: toggleCrop(); return true
            case .deselect: editorDocument.select(nil); return true
            case .passThrough: return false
            }
        default: break
        }
        guard mods.isEmpty else { return false }
        let characters = KeyboardShortcutMatcher.toolCharacters(for: event)
        if characters.contains("i") { setTrim(start: true); return true }
        if characters.contains("o") { setTrim(start: false); return true }
        if characters.contains("z") { addZoom(at: playback.currentSourceTime); return true }
        if characters.contains("c") { addCut(at: playback.currentSourceTime); return true }
        if characters.contains("t") { addText(at: playback.currentSourceTime); return true }
        if characters.contains("a") { beginAnnotate(); return true }
        if characters.contains("=") || characters.contains("+") { timelineZoomIn(); return true }
        if characters.contains("-") { timelineZoomOut(); return true }
        return false
    }

    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        if let handled = handleVoiceoverKeyEquivalent(event) { return handled }
        if let responder = window?.firstResponder as? NSTextView, responder.isEditable { return false }
        // A popover's text field over the editor (e.g. a color picker's hex
        // code): ⌘C must copy the typed text, not the video.
        if ForeignTextEditing.isActive(outside: window) {
            return ForeignTextEditing.keyEquivalentResult(for: event)
        }
        switch EditorCommandShortcutManager.action(for: event) {
        case .undo?: undoAction(); return true
        case .redo?: redoAction(); return true
        case nil: break
        }
        if KeyboardShortcutMatcher.matches(event, character: "s", modifiers: [.command]) { saveVideo(); return true }
        if KeyboardShortcutMatcher.matches(event, character: "s", modifiers: [.command, .shift]) { saveVideoAs(); return true }
        if KeyboardShortcutMatcher.matches(event, character: "c", modifiers: [.command]) { copyAction(); return true }
        if KeyboardShortcutMatcher.matches(event, character: "e", modifiers: [.command]) { showExportPanel(topBar.exportButton); return true }
        return handleQuickEditingKeyEquivalent(event)
    }

    func seekBy(_ seconds: Double) {
        playback.pause()
        playback.move(by: seconds)
        timeline.followPlayhead(time: playback.currentSourceTime)
    }

    func step(frames: Int) {
        playback.step(frames: frames)
        timeline.followPlayhead(time: playback.currentSourceTime)
    }

    private func setTrim(start: Bool) {
        if trimSelectedClipAtPlayhead(start: start) { return }
        let t = playback.currentSourceTime
        editorDocument.edit([.timing, .render]) { p in
            let carried = VideoInsertPlan.inserts(at: start ? p.trimStart : p.trimEnd, in: p)
            if start { p.trimStart = min(t, p.trimEnd - 0.1) } else { p.trimEnd = max(t, p.trimStart + 0.1) }
            // Only inserts that sat on the edge move along, not those the
            // edge passes: they stay where they are and are trimmed away.
            VideoInsertPlan.move(carried, to: start ? p.trimStart : p.trimEnd, in: p)
        }
    }

    // MARK: Status

    func showStatus(_ message: String, isError: Bool = false, persist: Bool = false) {
        topBar.statusLabel.stringValue = message
        topBar.statusLabel.textColor = isError ? NSColor(srgbRed: 1, green: 0.5, blue: 0.5, alpha: 1) : VideoEditorStyle.textSecondary
        statusTimer?.invalidate()
        guard !persist else { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: isError ? 6 : 3.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.topBar.statusLabel.stringValue = "" }
        }
    }

    // MARK: Captions

    func generateCaptions() {
        captionTask?.cancel()
        showStatus(L("Transcribing…"), persist: true)
        let maxWords = editorDocument.project.look.captions.maxWords
        captionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let transcript = try await VideoCaptionTranscriber.transcribe(asset: self.editorDocument.asset,
                                                                             lease: self.editorDocument.source.lease)
                guard !Task.isCancelled else { return }
                self.transcript = transcript
                let captions = CaptionTimeline.segments(from: transcript.words, maxWords: maxWords)
                guard !captions.isEmpty else {
                    self.showStatus(L("No speech was recognized"), isError: true)
                    return
                }
                self.editorDocument.edit([.render, .segments]) { $0.captions = captions; $0.look.captions.show = true }
                // The panel's buttons and caption settings depend on the result.
                self.inspector.rebuild()
                self.showStatus(String(format: L("Added %d captions"), captions.count))
            } catch {
                // A cancelled recognition can fail with Speech's own error.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.showStatus(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: Pauses

    /// A Remove Pauses run is transcribing or reading frames.
    var isRemovingPauses: Bool { pauseTask != nil }

    /// Transcribes on this Mac (once per window), then cuts pauses and
    /// hesitations. Silence in a screen demo often means the presenter is
    /// clicking, typing or waiting for a result, so every moment where
    /// something happens on screen stays: recorded pointer, click and
    /// keystroke activity, frames that visibly change, and the user's own
    /// texts, zooms and freezes. Replaces any earlier automatic cuts; one
    /// Undo restores everything.
    func removePauses() {
        guard pauseTask == nil else { return }
        showStatus(L("Finding pauses…"), persist: true)
        let run = UUID()
        pauseRun = run
        let recording = editorDocument.recording
        pauseTask = Task { [weak self] in
            guard let self else { return }
            defer { self.finishPauseRun(run) }
            do {
                let transcript: VideoCaptionTranscriber.Transcript
                if let cached = self.transcript {
                    transcript = cached
                } else {
                    transcript = try await VideoCaptionTranscriber.transcribe(asset: self.editorDocument.asset,
                                                                             lease: self.editorDocument.source.lease)
                }
                guard !Task.isCancelled else { return }
                self.transcript = transcript
                let fillers = PauseTrimmer.fillers(forLanguage: transcript.language)
                guard transcript.words.contains(where: { !PauseTrimmer.isFiller($0.text, fillers: fillers) }) else {
                    self.showStatus(L("No speech was recognized"), isError: true)
                    return
                }
                let project = self.editorDocument.project
                let planned = PauseTrimmer.cutRanges(words: transcript.words, trimStart: project.trimStart,
                                                     trimEnd: project.trimEnd, fillers: fillers)
                let activity = await Task.detached(priority: .userInitiated) {
                    recording.map { PauseTrimmer.activityRanges(in: $0) } ?? []
                }.value
                guard !Task.isCancelled else { return }
                // A chunk the recognizer gave up on may hold speech.
                var protected = activity + transcript.unrecognized + Self.editRanges(in: self.editorDocument.project)
                // Frames are read only where a cut is still planned.
                let candidates = PauseTrimmer.excluding(protected, from: planned).cuts
                let changes = try await Self.screenChanges(in: candidates, of: self.editorDocument)
                guard !Task.isCancelled else { return }
                protected += PauseTrimmer.ranges(around: changes)
                self.applyPauseCuts(planned, protecting: protected)
            } catch {
                // A cancelled recognition can fail with Speech's own error.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.showStatus(error.localizedDescription, isError: true)
            }
        }
        inspector.rebuild()
    }

    private func finishPauseRun(_ run: UUID) {
        guard pauseRun == run else { return }
        pauseRun = nil
        pauseTask = nil
        inspector.rebuild()
    }

    /// Stops a run in progress without applying anything.
    private func cancelPauseRun() {
        pauseTask?.cancel()
        pauseTask = nil
        pauseRun = nil
    }

    /// Texts, zooms, drawings and overlays stay whole, and so does the moment
    /// of each freeze and insert. (An overlay whose start is cut out never
    /// appears.) So does the picture under a voice-over, which was spoken to
    /// it; music just plays on over a cut.
    /// - Parameter zooms: What to leave of the zooms; all of each when nil.
    static func editRanges(in project: VideoProject, zooms: [(Double, Double)]? = nil) -> [(Double, Double)] {
        PauseTrimmer.editRanges(texts: project.texts.map { ($0.startTime, $0.endTime) }
                                    + project.annotations.map { ($0.startTime, $0.endTime) }
                                    + project.overlays.map { ($0.startTime, $0.startTime + $0.duration) }
                                    + project.audioClips.filter { $0.kind == .voiceover }
                                        .map { ($0.startTime, VideoSoundClock(project: project).end(of: $0)) },
                                zooms: zooms ?? project.zooms.map { ($0.startTime, $0.endTime) },
                                freezes: project.freezes.map(\.atTime) + project.inserts.map(\.atTime))
    }

    /// Times in `spans` where the recording visibly changes, within the
    /// crop the edit shows.
    static func screenChanges(in spans: [(Double, Double)], of editorDocument: VideoEditorDocument) async throws -> [Double] {
        guard !spans.isEmpty else { return [] }
        // A reader of its own, so the scan never shares a track with playback.
        let asset = AVURLAsset(url: editorDocument.source.mediaURL,
                               options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ScreenChangeDetector.ScanError.unreadable
        }
        // The crop is relative to the upright video; a rotated track's frames aren't.
        let upright = try await track.load(.preferredTransform).isIdentity
        let crop = upright ? VideoProjectLimits.normalizedRect(editorDocument.project.crop)
                           : CGRect(x: 0, y: 0, width: 1, height: 1)
        return try await ScreenChangeDetector.changeTimes(.init(asset: asset, track: track, spans: spans, crop: crop,
                                                                lease: editorDocument.source.lease))
    }

    /// Replaces earlier automatic cuts with the planned pauses minus the
    /// protected moments, as one undo step.
    private func applyPauseCuts(_ planned: [(Double, Double)], protecting protected: [(Double, Double)]) {
        // Edits made while the run was working are kept as well.
        let (ranges, kept) = PauseTrimmer.excluding(protected + Self.editRanges(in: editorDocument.project), from: planned)
        var added = 0
        var saved = 0.0
        editorDocument.edit([.segments, .render, .timing]) { project in
            project.cuts.removeAll { $0.isAutomatic }
            // A pause inside a cut made by hand is already gone.
            let manual = project.cuts.map { ($0.startTime, $0.endTime) }
            let fresh = ranges.filter { range in !manual.contains { $0.0 <= range.0 && $0.1 >= range.1 } }
            let before = VideoRenderPlanner.outputDuration(project: project)
            project.cuts.append(contentsOf: fresh.map { VideoCutSegment(startTime: $0.0, endTime: $0.1, isAutomatic: true) })
            saved = before - VideoRenderPlanner.outputDuration(project: project)
            added = fresh.count
        }
        // A replaced automatic cut can't stay selected.
        editorDocument.select(editorDocument.selection)
        inspector.rebuild()
        var message = added == 0 ? L("No pauses to remove")
            : String(format: L("Removed %d pauses (%d s shorter)"), added, Int(saved.rounded()))
        if kept > 0 { message += " · " + String(format: L("%d kept for on-screen activity or your edits"), kept) }
        showStatus(message)
    }

    func restorePauses() {
        // A run still working would bring the cuts back when it finishes.
        cancelPauseRun()
        editorDocument.edit([.segments, .render, .timing]) { $0.cuts.removeAll { $0.isAutomatic } }
        editorDocument.select(editorDocument.selection)
        showStatus(L("Pauses restored"))
    }

    func exportSubtitles() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.nameFieldStringValue = suggestedName + ".srt"
        panel.directoryURL = SaveDirectoryAccess.recordingDirectoryHint()
        let text = exporter.captionsSRT()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                self?.showStatus(String(format: L("Saved to %@"), url.lastPathComponent))
            } catch {
                self?.showStatus(L("Save failed") + ": " + error.localizedDescription, isError: true)
            }
        }
    }
}

// MARK: - Timeline delegate

extension VideoEditorWindowController: VideoTimelineDelegate {
    func timeline(_ timeline: VideoTimelineView, seekTo sourceTime: Double) {
        playback.seek(toSource: sourceTime)
    }

    func timelineDidBeginScrub(_ timeline: VideoTimelineView) {
        wasPlayingBeforeScrub = playback.isPlaying
        playback.pause()
    }

    func timelineDidEndScrub(_ timeline: VideoTimelineView) {
        // A click or drag on the ruler is an explicit seek: follow again.
        if wasPlayingBeforeScrub { startPlayback() } else { timeline.followPlayhead(time: playback.currentSourceTime) }
    }

    func timeline(_ timeline: VideoTimelineView, add kind: VideoTimelineView.Lane, at time: Double) {
        addItem(kind, at: time)
    }

    func timelineDidRequestTextEdit(_ timeline: VideoTimelineView, id: UUID) { editText(id: id); editCard(id: id) }

    func timelineDidRequestAnnotationEdit(_ timeline: VideoTimelineView, id: UUID) { editAnnotation(id: id) }

    func timelineCurrentTime(_ timeline: VideoTimelineView) -> Double { playback?.currentSourceTime ?? 0 }
}

private final class MenuBlock: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}

/// Routes editor shortcuts before AppKit's default handling.
final class VideoEditorWindow: NSWindow {
    weak var editor: VideoEditorWindowController?

    override func keyDown(with event: NSEvent) {
        if editor?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editor?.handleKeyEquivalent(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

#if VIDEO_EDITOR_PROBE
// MARK: - UI probe hooks (compiled only into scripts/probe-video-editor.sh)

extension VideoEditorWindowController {
    /// Executes one scripted command and returns a log line.
    func probe(_ line: String) -> String {
        let parts = line.split(separator: " ").map(String.init)
        guard let command = parts.first else { return "" }
        let args = Array(parts.dropFirst())
        let doc = editorDocument!
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        if let answer = probeCamera(command, args) ?? probeQuickEditing(command, args) { return answer }
        switch command {
        case "snapshot":
            let name = args.first ?? "snapshot"
            let dir = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
            return probeSnapshot(to: url) ? "snapshot \(url.path)" : "snapshot failed"
        case "seek": playback.pause(); seekAndReveal(number(0))
        case "play": startPlayback()
        case "pause": playback.pause()
        case "section":
            let map: [String: VideoInspectorView.Section] = ["background": .background, "cursor": .cursor, "zoom": .zoom,
                                                              "keystrokes": .keystrokes, "camera": .camera, "audio": .audio,
                                                              "captions": .captions, "timeline": .timeline]
            if let s = map[args.first ?? ""] { inspector.show(section: s) }
        case "audio": return probeAudio(args)
        case "voiceover": return probeVoiceover(args)
        case "autozoom": autoZoom()
        case "deselect": doc.select(nil)
        case "select":
            let index = Int(number(1))
            let p = doc.project
            switch args.first {
            case "zoom" where index < p.zooms.count: doc.select(.zoom(p.zooms[index].id))
            case "text" where index < p.texts.count: doc.select(.text(p.texts[index].id))
            case "censor" where index < p.censors.count: doc.select(.censor(p.censors[index].id))
            case "cut" where index < p.cuts.count: doc.select(.cut(p.cuts[index].id))
            case "speed" where index < p.speeds.count: doc.select(.speed(p.speeds[index].id))
            case "freeze" where index < p.freezes.count: doc.select(.freeze(p.freezes[index].id))
            case "caption" where index < p.captions.count: doc.select(.caption(p.captions[index].id))
            case "overlay" where index < p.overlays.count: doc.select(.overlay(p.overlays[index].id))
            case "insert" where index < p.inserts.count: doc.select(.insert(p.inserts[index].id))
            case "sound" where index < p.audioClips.count: doc.select(.audio(p.audioClips[index].id))
            case "layout" where index < p.cameraLayouts.count: doc.select(.cameraLayout(p.cameraLayouts[index].id))
            case "marker" where index < p.markers.count: doc.select(.marker(p.markers[index].id))
            default: return "nothing to select"
            }
        case "add":
            let t = number(1)
            switch args.first {
            case "zoom": addZoom(at: t)
            case "cut": addCut(at: t)
            case "text": addText(at: t)
            case "blur": addCensor(at: t)
            case "speed": addSpeed(at: t)
            case "freeze": addFreeze(at: t)
            case "marker": addMarker(at: t)
            case "layout": addCameraLayout(at: t)
            // The rest take the playhead, or a file: add sound <seconds> <path>.
            case "card": playback.pause(); seekAndReveal(t); addTitleCardAction()
            case "sound", "insert", "overlay":
                guard args.count > 2 else { return "no file" }
                let file = URL(fileURLWithPath: args[2...].joined(separator: " "))
                if args[0] == "sound" { importSound(from: file, at: t, replacing: nil) }
                else if args[0] == "insert" { importInserts(from: [file], at: t) }
                else { importOverlay(from: file, at: t, replacing: nil) }
            default: return "unknown item"
            }
        case "insert", "drop": return probeInserts(command, args)
        case "frame":
            doc.edit([.render]) { p in
                switch args.first {
                case "on": p.look.frame.enabled = true
                case "off": p.look.frame.enabled = false
                case "padding": p.look.frame.padding = number(1)
                case "radius": p.look.frame.cornerRadius = number(1)
                case "shadow": p.look.frame.shadow = number(1)
                case "gradient": p.look.frame.background.kind = .gradient; p.look.frame.background.gradientID = args[1]
                case "wallpaper": p.look.frame.background.kind = .wallpaper
                    p.look.frame.background.imageName = VideoWallpapers.all.first?.path
                case "color": p.look.frame.background.kind = .color
                case "blur": p.look.frame.background.blur = number(1)
                case "border": p.look.frame.border = args.count > 1 && args[1] == "on"
                default: break
                }
            }
        case "aspect":
            if let aspect = VideoAspectRatio.allCases.first(where: { $0.label == args.first || $0.rawValue == args.first }) {
                doc.edit([.render]) { $0.look.frame.aspect = aspect }
            }
        case "cursor":
            doc.edit([.render]) { p in
                switch args.first {
                case "size": p.look.cursor.size = number(1)
                case "smoothing": p.look.cursor.smoothing = number(1)
                case "style": p.look.cursor.appearance = VideoCursorStyle.Appearance(rawValue: args[1]) ?? .system
                case "click": p.look.cursor.clickEffect = VideoCursorStyle.ClickEffect(rawValue: args[1]) ?? .ripple
                case "blur": p.look.cursor.motionBlur = number(1)
                case "sway": p.look.cursor.sway = number(1)
                default: break
                }
            }
        case "crop":
            if args.first == "edit" { toggleCrop() }
            else { doc.edit([.render]) { $0.crop = CGRect(x: number(0), y: number(1), width: number(2), height: number(3)) } }
        case "undo": undoAction()
        case "redo": redoAction()
        case "timeline-zoom": timeline.zoom(by: CGFloat(number(0)), around: timeline.x(for: playback.currentSourceTime))
        case "timeline":
            return "timeline \(timeline.probeFollowDescription) t=\(String(format: "%.2f", playback.currentSourceTime)) "
                + "playing=\(playback.isPlaying) items=\(playback.itemGeneration)"
        case "scroll":
            // scroll <dx> [dy]: a live scroll of the timeline, the way a trackpad
            // gesture or a scroller drag delivers one (positive moves later / lower).
            let clip = timelineScroll.contentView
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: timelineScroll)
            clip.scroll(to: NSPoint(x: clip.bounds.minX + CGFloat(number(0)), y: clip.bounds.minY + CGFloat(number(1))))
            timelineScroll.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: timelineScroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: timelineScroll)
            return "scroll \(timeline.probeFollowDescription) scrollY=\(String(format: "%.1f", clip.bounds.minY))"
        case "windows":
            // windows [png name]: child windows of the editor (an export's progress panel), drawn
            // to <name>-<number>.png, and the app's visible panels.
            let children = window?.childWindows ?? []
            for (index, child) in children.enumerated() where !args.isEmpty {
                guard let content = child.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
                content.cacheDisplay(in: content.bounds, to: rep)
                // The window's own background is behind its views.
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                child.effectiveAppearance.performAsCurrentDrawingAppearance {
                    child.backgroundColor.setFill()
                    content.bounds.fill(using: .destinationOver)
                }
                NSGraphicsContext.restoreGraphicsState()
                let dir = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(args[0])-\(index).png"))
            }
            let panels = NSApp.windows.filter { $0 is NSPanel && $0.isVisible }.map(\.title)
            return "windows children=\(children.map { "\($0.title)@\($0.isVisible)" }) visible-panels=\(panels)"
        case "wheel":
            // wheel <points>: a sideways scroll-wheel event handed to the timeline.
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0,
                                   wheel2: -Int32(number(0)), wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { return "no scroll event" }
            timeline.scrollWheel(with: event)
            return "wheel \(timeline.probeFollowDescription)"
        case "export":
            var settings = exportSettings
            settings.format = args.first.flatMap(VideoExportFormat.init) ?? .mp4
            if args.count > 2, let quality = VideoQuality(rawValue: args[2]) { settings.quality = quality }
            exportSettings = settings
            let url = URL(fileURLWithPath: args.count > 1 ? args[1] : NSTemporaryDirectory() + "/probe-export.mp4")
            try? FileManager.default.removeItem(at: url)
            probeExport(to: url)
        case "state":
            let p = doc.project
            func r(_ a: Double, _ b: Double) -> String { String(format: "%.2f-%.2f", a, b) }
            return "zooms=\(p.zooms.map { r($0.startTime, $0.endTime) }) cuts=\(p.cuts.map { r($0.startTime, $0.endTime) }) "
                + "texts=\(p.texts.count) censors=\(p.censors.count) speeds=\(p.speeds.count) freezes=\(p.freezes.count) "
                + "drawings=\(p.annotations.count) overlays=\(p.overlays.count) inserts=\(p.inserts.count) "
                + "sounds=\(p.audioClips.map { r($0.startTime, $0.startTime + $0.duration) }) layouts=\(p.cameraLayouts.count) markers=\(p.markers.count) "
                + "trim=\(r(p.trimStart, p.trimEnd)) t=\(String(format: "%.2f", playback.currentSourceTime)) "
                + "sel=\(String(describing: doc.selection)) muted=\(p.muted) canvas=\(exporter.nativeCanvasSize ?? .zero) "
                + "undo=\(doc.canUndo) redo=\(doc.canRedo) \(timeline.probeFollowDescription)"
        case "camera-state":
            let p = doc.project
            guard let layout = playback.planner.layout(for: p) else { return "no layout" }
            let snapshot = playback.planner.snapshot(project: p, layout: layout, options: VideoRenderPlanner.Options(),
                                                     webcamTrackID: nil)
            let t = number(0)
            let st = snapshot.camera.state(at: t)
            return "t=\(t) zoom=\(st.zoom) focus=\(st.focus) spans=\(snapshot.camera.spans.map { ($0.start, $0.end) }) "
                + "zooms=\(p.zooms.map { ($0.startTime, $0.endTime, $0.zoomLevel, $0.fadeIn, $0.fadeOut) }) options=\(playback.options)"
        case "inspector":
            return inspector.debugDescriptionOfContent()
        case "texts":
            return doc.project.texts.map { "\($0.text) rect=\($0.rect) \($0.startTime)-\($0.endTime)" }.joined(separator: " | ")
        case "look":
            let l = doc.project.look
            return "frame on=\(l.frame.enabled) pad=\(l.frame.padding) radius=\(l.frame.cornerRadius) shadow=\(l.frame.shadow) "
                + "bg=\(l.frame.background.kind) \(l.frame.background.gradientID) blur=\(l.frame.background.blur) aspect=\(l.frame.aspect) "
                + "cursor size=\(l.cursor.size) smooth=\(l.cursor.smoothing) style=\(l.cursor.appearance) click=\(l.cursor.clickEffect)"
        case "click", "dblclick":
            // Points from the window content's top-left corner.
            return probeMouse(at: NSPoint(x: number(0), y: number(1)), to: nil, clicks: command == "dblclick" ? 2 : 1,
                              modifiers: args.count > 2 && args[2] == "cmd" ? .command : [])
        case "drag":
            return probeMouse(at: NSPoint(x: number(0), y: number(1)), to: NSPoint(x: number(2), y: number(3)), clicks: 1,
                              modifiers: [])
        case "key":
            // key <keyCode> [characters] [cmd, shift, option or several, like cmdshift]
            let code = UInt16(number(0))
            let chars = args.count > 1 ? args[1].replacingOccurrences(of: "SPACE", with: " ").replacingOccurrences(of: "RETURN", with: "\r").replacingOccurrences(of: "ESC", with: "\u{1b}") : ""
            var mods: NSEvent.ModifierFlags = []
            if args.count > 2 { if args[2].contains("cmd") { mods.insert(.command) }; if args[2].contains("shift") { mods.insert(.shift) }; if args[2].contains("option") { mods.insert(.option) } }
            guard let window, let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars.lowercased(), isARepeat: false, keyCode: code) else { return "no event" }
            if mods.contains(.command) { if !window.performKeyEquivalent(with: down) { window.sendEvent(down) } }
            else { window.sendEvent(down) }
            return "key \(code) responder=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")"
        case "hit":
            guard let content = window?.contentView else { return "no content" }
            let p = NSPoint(x: number(0), y: content.bounds.height - number(1))
            let view = content.hitTest(p)
            return "hit \(view.map { String(describing: type(of: $0)) } ?? "nil") \((view as? NSButton)?.title ?? "")"
        case "export-panel":
            // export-panel [png name] [format=…] [size=…] [gifsize=…] [rate=…] [limit=…] [quality=…] [alpha=1] [preset=…]
            for (key, value) in args.dropFirst().compactMap({ arg -> (String, String)? in
                let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
                return parts.count == 2 ? (parts[0], parts[1]) : nil
            }) {
                switch key {
                case "format": exportSettings.format = VideoExportFormat(rawValue: value) ?? .mp4
                case "size": exportSettings.mp4Resolution = VideoExportResolution(storedValue: value) ?? .original
                case "gifsize": exportSettings.gifResolution = VideoExportResolution(storedValue: value) ?? .pointSize
                case "rate": exportSettings.frameRate = VideoExportFrameRate(storedValue: value) ?? .source
                case "limit": exportSettings.sizeLimit = Int(value)
                case "quality": exportSettings.quality = VideoQuality(rawValue: value) ?? .high
                case "alpha": exportSettings.transparentBackground = value == "1"
                case "preset":
                    guard let preset = VideoExportPresetStore.builtIns.first(where: { $0.id == value }) else { return "no preset \(value)" }
                    exportPresetID = value
                    exportSettings = preset.applied(to: exportSettings)
                default: return "no setting \(key)"
                }
            }
            let panel = VideoExportPanel(settings: exportSettings, owner: self)
            panel.layoutSubtreeIfNeeded()
            let host = NSView(frame: panel.bounds)
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
            host.appearance = NSAppearance(named: .darkAqua)
            host.addSubview(panel)
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return "no rep" }
            host.cacheDisplay(in: host.bounds, to: rep)
            let dir = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()
            let url = URL(fileURLWithPath: dir).appendingPathComponent((args.first ?? "export-panel") + ".png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            return "export-panel \(url.path) \(panel.fittingSize) \(panel.summary.stringValue) \(panel.message.stringValue)"
        case "result-toast":
            // result-toast [button title…|none]: the toast a save or copy
            // shows when its editor is closed or hidden, rendered to a PNG.
            let title = args.isEmpty ? L("Show in Finder") : args.joined(separator: " ")
            let toast = UploadToastController()
            toast.show(status: "")
            if title == "none" {
                toast.showMessage(L("Copied to clipboard!"))
            } else {
                toast.showMessage(String(format: L("Saved to %@"), doc.source.originalURL.lastPathComponent),
                                  actionTitle: title) {}
            }
            defer { toast.dismiss() }
            guard let panel = NSApp.windows.last(where: { $0 is NSPanel && $0.styleMask.contains(.borderless) && $0.isVisible }),
                  let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return "no toast" }
            content.cacheDisplay(in: content.bounds, to: rep)
            let name = "result-toast-" + String(title.filter { $0.isLetter || $0.isNumber }.prefix(24))
            let dir = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            let buttons = content.subviews.compactMap { $0 as? NSButton }.map { "\($0.title) \($0.frame)" }
            let labels = content.subviews.compactMap { $0 as? NSTextField }.map { "\($0.frame)" }
            return "result-toast \(url.path) size=\(content.bounds.size) buttons=\(buttons) labels=\(labels)"
        case "quit": window?.close(); NSApp.terminate(nil)
        default: return probeLooks(command, args) ?? "unknown \(command)"
        }
        return "ok \(line)"
    }

    /// Synthesizes a click or drag. Follow-up events are queued before the
    /// mouse-down so controls with their own tracking loops receive them.
    private func probeMouse(at start: NSPoint, to end: NSPoint?, clicks: Int, modifiers: NSEvent.ModifierFlags) -> String {
        guard let window, let content = window.contentView else { return "no window" }
        func windowPoint(_ p: NSPoint) -> NSPoint { content.convert(NSPoint(x: p.x, y: content.bounds.height - p.y), to: nil) }
        func event(_ type: NSEvent.EventType, _ p: NSPoint, _ count: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: windowPoint(p), modifierFlags: modifiers,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: count, pressure: 1)
        }
        let target = content.hitTest(NSPoint(x: start.x, y: content.bounds.height - start.y))
        var results: [String] = []
        for click in 1...clicks {
            var queued: [NSEvent] = []
            if let end {
                for step in 1...12 {
                    let f = CGFloat(step) / 12
                    if let e = event(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * f,
                                                                 y: start.y + (end.y - start.y) * f), click) { queued.append(e) }
                }
            }
            if let up = event(.leftMouseUp, end ?? start, click) { queued.append(up) }
            for e in queued { NSApp.postEvent(e, atStart: false) }
            if let down = event(.leftMouseDown, start, click) { window.sendEvent(down) }
            // Deliver whatever the control's tracking loop did not consume.
            while let pending = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(),
                                                inMode: .default, dequeue: true) {
                window.sendEvent(pending)
            }
            results.append(String(describing: type(of: target as Any)))
        }
        return "mouse on \(results.first ?? "nil")"
    }

    private func probeExport(to url: URL) {
        let settings = exportSettings
        do {
            if settings.format == .gif {
                let request = try exporter.gifRequest(settings, outputURL: url)
                startExport(status: "GIF", title: url.lastPathComponent, frames: request.checkPlan.frames, operation: { c, report in
                    try await GIFExporter.export(request, cancellation: c) { report($0) }
                }, completion: { result in print("export-finished \(url.path) \(result)") })
            } else {
                let job = try exporter.mp4Job(settings, outputURL: url)
                startExport(status: settings.format.title, title: url.lastPathComponent, frames: job.frames, operation: { _, report in
                    try await job.export(to: url, progress: { report($0) }, onStart: { frames in
                        report.restart(status: "ready", frames: frames)
                    }, onRetry: { frames in
                        report.restart(status: "retry", frames: frames)
                    })
                }, completion: { result in print("export-finished \(url.path) \(result)") })
            }
        } catch {
            print("export-failed \(error)")
        }
    }

    /// Renders the window's layer tree plus the current preview frame.
    private func probeSnapshot(to url: URL) -> Bool {
        guard let window, let content = window.contentView, let layer = content.layer else { return false }
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let scale = window.backingScaleFactor
        let size = content.bounds.size
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        // AVPlayerLayer content is not part of the layer render: draw the
        // exact composition frame into the canvas.
        if let item = playback.player.currentItem, let composition = item.videoComposition {
            let generator = AVAssetImageGenerator(asset: item.asset)
            generator.videoComposition = composition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            if let frame = try? generator.copyCGImage(at: item.currentTime(), actualTime: nil) {
                let canvas = stage.convert(stage.canvasRectInOverlay, from: stage.overlay)
                let inContent = stage.convert(canvas, to: content)
                ctx.saveGState()
                ctx.draw(frame, in: inContent)
                ctx.restoreGState()
                // Overlay handles are drawn above the video.
                for overlay in [stage.cameraBubble, stage.overlay] where !overlay.isHidden {
                    guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                    overlay.cacheDisplay(in: overlay.bounds, to: rep)
                    if let cg = rep.cgImage {
                        ctx.draw(cg, in: overlay.convert(overlay.bounds, to: content))
                    }
                }
            }
        }
        if let count = voiceover?.overlay.count, !count.isHidden, let layer = count.layer {
            let place = count.convert(count.bounds, to: content)
            ctx.saveGState()
            ctx.translateBy(x: place.minX, y: place.minY)
            layer.render(in: ctx)
            ctx.restoreGState()
        }
        guard let image = ctx.makeImage() else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
#endif
