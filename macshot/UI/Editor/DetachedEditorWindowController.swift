import Cocoa
import Vision
import CoreImage

/// Editor window that intercepts Cmd+Q to close itself instead of quitting the app.
/// Uses performClose so windowShouldClose is called (triggers unsaved changes warning).
private class EditorWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if KeyboardShortcutMatcher.matches(event, character: "q", modifiers: .command) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Hosts a captured screenshot in a standalone editor window.
/// The image (with any overlay annotations baked in) is displayed in a fresh OverlayView
/// that fills the entire window. selectionRect == bounds == image size, so all coordinate
/// systems align trivially. No translation math needed.
@MainActor
class DetachedEditorWindowController: NSObject, NSWindowDelegate {

    private var window: NSWindow?
    private var overlayView: OverlayView?
    private var topBar: EditorTopBarView?
    private var addCaptureHandler: AddCaptureOverlayHandler?
    private var ocrController: OCRResultController?
    private static var activeControllers: [DetachedEditorWindowController] = []

    /// What this editor shows, to find it again (`focusEditor`).
    private var identity = OpenEditorIdentity()
    /// History entry ID — when set, "Done" button appears and commits edits back to history.
    private var historyEntryID: String? {
        get { identity.historyEntryID }
        set { identity.historyEntryID = newValue }
    }
    /// Identifies the saved undo branch, including edits made after an undo.
    private var lastSavedUndoState: UUID?
    private var contentRevision: UInt64 = 0
    private var newestHistorySaveRevision: UInt64 = 0
    /// Snapshot of the post-processing (beautify/effects) state when last saved.
    /// Compared by value (Equatable) rather than via re-serialized bytes — the old
    /// string signature re-encoded PNGs / float JSON, which was unstable and caused
    /// spurious "Save changes?" prompts on close with no edits.
    private var lastSavedEditState: CaptureEditState = CaptureEditState()
    /// True if the image has never been output (copied, saved, etc.) — closing would lose the capture.
    /// Set to false on first output action. Editors opened from files start false.
    private var screenshotNeverOutput: Bool = true
    /// When true, force beautify off on open (image already has beautify baked in).
    private var disableBeautifyOnOpen: Bool = false
    private var initialEditState: CaptureEditState?
    /// The output captured when a drag-out started; recorded only if a destination accepts it.
    private var pendingDragSave: HistorySave?
    /// The `.macshot` project this editor was opened from or last saved to.
    /// Save Project writes back to it; Save & Close on quit does too.
    private var projectURL: URL? {
        didSet { updateWindowTitle() }
    }
    /// What the project files of this editor keep under redactions. Asked once,
    /// and again by Save As: that copy is often for somebody else.
    private var projectRedactions: ProjectRedactions.Choice?
    /// Replaced in tests.
    var askAboutRedactions: (NSWindow?, @escaping (ProjectRedactions.Choice?) -> Void) -> Void = {
        ProjectRedactions.ask(in: $0, completion: $1)
    }
    private var defaultWindowTitle = ""

    /// Optional callbacks for whoever opened the editor (e.g. a floating preview).
    struct Hooks {
        /// Called after each successful save with the final image, its editable
        /// data and the history entry it was written to (nil if history is off).
        var onSaved: ((NSImage, CaptureAnnotationData?, String?) -> Void)?
        /// Called once, after the editor window has closed.
        var onClose: (() -> Void)?

        init(onSaved: ((NSImage, CaptureAnnotationData?, String?) -> Void)? = nil,
             onClose: (() -> Void)? = nil) {
            self.onSaved = onSaved
            self.onClose = onClose
        }
    }
    /// Of whoever opened the editor, and of everyone who asked for the same
    /// history entry since and got this window instead of a second one.
    private var hooks: [Hooks] = []

    /// Open an editor window with the given image (typically from captureSelectedRegion).
    /// When `disableBeautify` is true, beautify starts off regardless of UserDefaults
    /// (used when the image already has beautify baked in).
    ///
    /// `tool`, `color`, and `strokeWidth` are nil by default — when nil, the new
    /// EditorView keeps whatever its property initializers loaded from
    /// UserDefaults (the user's last-used choices). Pass explicit values only
    /// when a caller needs to force a specific state. Don't restore defaults
    /// here: writing `view.currentTool = .arrow` triggers the didSet that
    /// persists "arrow" globally, wiping the user's last-tool memory across
    /// the whole app.
    ///
    /// A history entry has one editor. When it is already open, its window
    /// comes forward with the edits it holds and `image` and `annotations`
    /// are not used.
    static func open(image: NSImage, tool: AnnotationTool? = nil, color: NSColor? = nil, strokeWidth: CGFloat? = nil, annotations: [Annotation] = [], historyEntryID: String? = nil, fromCapture: Bool = false, disableBeautify: Bool = false, editState: CaptureEditState? = nil, projectURL: URL? = nil, hooks: Hooks = Hooks()) {
        // The preview, the history panel, Recent Captures and "also open in
        // editor" can all ask for one entry. A second window would hold a
        // copy whose save replaces the first one's edits.
        if let historyEntryID, let editor = openEditor(forHistoryEntryID: historyEntryID) {
            editor.hooks.append(hooks)
            bringForward(editor)
            return
        }
        let controller = DetachedEditorWindowController()
        controller.projectURL = projectURL
        controller.historyEntryID = historyEntryID
        controller.identity.capturedAt = fromCapture ? Date() : nil
        controller.hooks = [hooks]
        controller.disableBeautifyOnOpen = disableBeautify
        controller.initialEditState = editState
        // Only warn about unsaved capture if the image came from a live capture (not a file on disk)
        controller.screenshotNeverOutput = fromCapture && historyEntryID == nil
        controller.show(image: image, tool: tool, color: color, strokeWidth: strokeWidth, annotations: annotations)
        activeControllers.append(controller)
        // Every time, not only for the first editor: whatever was open
        // before, an open editor shows in the Dock (DockPresence).
        NSApp.setActivationPolicy(.regular)
    }

    /// Image editors open now, minimized or not. Each keeps macshot in the
    /// Dock (DockPresence).
    static var openEditorCount: Int { activeControllers.count }

    /// An editor for an already set-up `view` with no window: the close check
    /// and the outputs run the same code as in a window, without putting one
    /// on screen (tests). The view's current state is the clean baseline.
    /// Given a history entry it is that entry's open editor.
    convenience init(windowlessFor view: OverlayView, fromCapture: Bool = false, historyEntryID: String? = nil) {
        self.init()
        screenshotNeverOutput = fromCapture
        view.overlayDelegate = self
        observeContentChanges(of: view)
        overlayView = view
        captureCleanBaseline(view)
        if let historyEntryID {
            self.historyEntryID = historyEntryID
            Self.activeControllers.append(self)
        }
    }

    private func observeContentChanges(of view: OverlayView) {
        view.onContentChanged = { [weak self] in
            self?.contentRevision &+= 1
            self?.refreshDoneButtonVisibility()
        }
    }

    private func show(image: NSImage, tool: AnnotationTool?, color: NSColor?, strokeWidth: CGFloat?, annotations: [Annotation]) {
        let imgSize = image.size
        // screens can be empty while displays are asleep; a force unwrap here
        // would take the app down rather than open the editor.
        let screenFrame = NSScreen.preferredVisibleFrame

        let minW: CGFloat = 800
        let minH: CGFloat = 400
        let maxW = screenFrame.width * 0.9
        let maxH = screenFrame.height * 0.9
        // Add space for top bar (32), bottom toolbar (44), options row (40), right toolbar (46), padding
        let chromeW: CGFloat = 46 + 60    // right toolbar + horizontal padding
        let chromeH: CGFloat = 32 + 44 + 40 + 40  // top bar + bottom toolbar + options row + padding
        let winW = min(maxW, max(minW, imgSize.width + chromeW))
        let winH = min(maxH, max(minH, imgSize.height + chromeH))

        let win = EditorWindow(
            contentRect: NSRect(x: screenFrame.midX - winW/2,
                                y: screenFrame.midY - winH/2,
                                width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // Timestamp suffix so multiple editor windows are distinguishable
        // in the Dock menu, Window menu, and Mission Control.
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "HH:mm:ss"
        defaultWindowTitle = "macshot Editor · \(dateFmt.string(from: Date()))"
        win.title = defaultWindowTitle
        win.minSize = NSSize(width: minW, height: minH)
        win.maxSize = NSSize(width: screenFrame.width, height: screenFrame.height)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.collectionBehavior = [.fullScreenAuxiliary]

        // Create EditorView as the document view inside an NSScrollView
        let view = EditorView()
        view.frame = NSRect(origin: .zero, size: imgSize)
        view.layoutEditorDocument(forImageSize: imgSize)
        view.autoresizingMask = []  // fixed size — scroll view handles viewport
        view.screenshotImage = image
        view.overlayDelegate = self
        // Only override the EditorView's own initializers when the caller
        // explicitly passed values — otherwise the user's persisted choices
        // (loaded from UserDefaults during EditorView init) survive intact.
        if let tool = tool { view.currentTool = tool }
        if let color = color { view.currentColor = color }
        if let strokeWidth = strokeWidth { view.currentStrokeWidth = strokeWidth }
        if disableBeautifyOnOpen {
            view.beautifyEnabled = false
        }

        // NSScrollView for native zoom/pan/centering.
        // The scroll view is inset from the top by the top bar height (32pt) so the
        // scrollbar and content don't go behind the top bar. Bottom/right toolbars
        // are handled via content insets since their sizes are dynamic.
        let topBarHeight: CGFloat = 32
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: winW, height: winH - topBarHeight))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(white: 0.15, alpha: 1.0)
        // We handle magnification ourselves in OverlayView.scrollWheel/magnify
        // to avoid NSScrollView's internal elastic physics at the zoom boundary.
        // Setting allowsMagnification=false prevents NSScrollView from fighting our zoom.
        scrollView.allowsMagnification = false
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 8.0
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = false
        // Insets so user can scroll past document edges to see content behind toolbars:
        // bottom=80 (bottom toolbar + options row), right=46 (right toolbar)
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 84, right: 50)
        // Extend scrollbar tracks to window edges (negate content insets effect on scrollers)
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -84, right: -50)

        let clipView = CenteringClipView(frame: scrollView.contentView.frame)
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = view

        // Container holds scroll view + toolbars (toolbars are siblings, not inside scroll view)
        let container = NSView(frame: NSRect(origin: .zero, size: NSSize(width: winW, height: winH)))
        container.autoresizingMask = [.width, .height]
        container.addSubview(scrollView)

        // Top bar — real NSView pinned to top of container
        let topBar = EditorTopBarView(frame: NSRect(x: 0, y: winH - 32, width: winW, height: 32))
        topBar.overlayView = view
        container.addSubview(topBar)
        self.topBar = topBar

        // "Done" commits edits back to history. It's only revealed once the user
        // actually edits something (matching the overlay → editor flow, which has
        // no Done until you draw). Wire the action now; visibility is driven by
        // refreshDoneButtonVisibility() via the view's onContentChanged hook.
        topBar.onDone = { [weak self] in self?.commitToHistory() }
        topBar.onSaveProject = { [weak self] in self?.saveMacshotProject(nil) }
        topBar.dragHandle.imageProvider = { [weak self] in self?.beginDragOut() }
        topBar.dragHandle.onDragEnded = { [weak self] accepted in self?.finishDragOut(accepted: accepted) }
        topBar.dragHandle.onClick = { [weak self] in
            self?.overlayView?.commitTextFieldIfNeeded()
            self?.overlayViewDidConfirm()
        }
        observeContentChanges(of: view)
        if let cg = image.backingCGImage {
            topBar.updateSizeLabel(width: cg.width, height: cg.height)
        }

        // Observe scroll view magnification for zoom label
        NotificationCenter.default.addObserver(self, selector: #selector(scrollPositionDidChange(_:)),
            name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrollPositionDidChange(_:)),
            name: NSScrollView.didLiveScrollNotification, object: scrollView)

        // Set chrome parent BEFORE applySelection so toolbars are added to container, not documentView
        view.chromeParentView = container

        view.applySelection(NSRect(origin: .zero, size: imgSize))
        if !annotations.isEmpty { view.setAnnotations(annotations) }
        if let editState = initialEditState {
            view.applyCaptureEditState(editState)
        }

        // Settle any deferred state before snapshotting the clean baseline, so a
        // later draw can't mutate it and trigger a spurious "Save changes?" on
        // close. (The custom beautify background used to lazy-load inside the
        // beautifyConfig getter on first draw.)
        view.ensureCustomBeautifyBackgroundLoaded()

        // Snapshot the clean baseline for unsaved-changes detection.
        captureCleanBaseline(view)

        win.contentView = container
        win.bringEditorForward()
        win.makeFirstResponder(view)

        // Fit-to-window for large images: compute the magnification that makes
        // the image just fit the visible scroll viewport, capped at 1.0 so we
        // never zoom small images up. Without this, opening (e.g.) a 4284x5712
        // photo on a typical screen shows only the top-left corner at 1x (#161).
        // The scrollView's contentView bounds are valid after layout, which
        // happens during makeKeyAndOrderFront. clipView.bounds reflects the
        // inset-aware visible area.
        scrollView.layoutSubtreeIfNeeded()
        let visible = scrollView.contentView.bounds.size
        let insets = scrollView.contentInsets
        // The part of the viewport the toolbars don't cover.
        let usable = NSSize(width: visible.width - insets.left - insets.right,
                            height: visible.height - insets.top - insets.bottom)
        // The document is the image plus its margin on every side.
        let margin = 2 * OverlayView.editorDocumentMargin
        let docSize = NSSize(width: imgSize.width + margin, height: imgSize.height + margin)
        if imgSize.width > 0, imgSize.height > 0, usable.width > 0, usable.height > 0 {
            // An image that fits stays sharp at 1x (its margin just scrolls);
            // a larger one is fitted with its margin so none of it is hidden.
            let imageFits = usable.width >= imgSize.width && usable.height >= imgSize.height
            let fitMag = imageFits ? 1 : min(usable.width / docSize.width, usable.height / docSize.height)
            // Only scale down — leave small images at 1x.
            let initialMag = min(1.0, fitMag)
            // Clamp into the scroll view's allowed range.
            let clamped = max(scrollView.minMagnification, min(scrollView.maxMagnification, initialMag))
            if clamped < 0.999 {
                scrollView.magnification = clamped
                topBar.updateZoom(clamped)
            }
        }

        // Scroll to top so tall images start at the top, not the bottom.
        // Skipped when we fit-to-window because the centering clip view
        // already presents the whole image in view.
        if let docView = scrollView.documentView, scrollView.magnification >= 0.999 {
            // Frame the image, not the margin: centered when it fits, else
            // its top-left corner, within the area the toolbars leave free.
            let usableW = usable.width
            let usableH = usable.height
            let x = imgSize.width <= usableW ? (imgSize.width - usableW) / 2 - insets.left : -insets.left
            let y = imgSize.height <= usableH
                ? (imgSize.height - usableH) / 2 - insets.bottom
                : imgSize.height - usableH - insets.bottom
            docView.scroll(NSPoint(x: x, y: y))
        }

        self.window = win
        self.overlayView = view
        updateWindowTitle()
    }

    /// The editor whose project is `url`, brought to the front. Opening a
    /// project twice would let two windows overwrite each other's saves.
    static func focusEditor(forProjectURL url: URL) -> Bool {
        let target = url.openFileIdentity
        return bringForward(activeControllers.first { $0.projectURL?.openFileIdentity == target })
    }

    /// The editor of a history entry, brought to the front. `open` does the
    /// same; asking first saves reading the entry's images.
    static func focusEditor(forHistoryEntryID id: String) -> Bool {
        bringForward(openEditor(forHistoryEntryID: id))
    }

    private static func openEditor(forHistoryEntryID id: String) -> DetachedEditorWindowController? {
        OpenEditorIdentity.index(forHistoryEntryID: id, in: activeControllers.map(\.identity))
            .map { activeControllers[$0] }
    }

    /// The last capture's editor, brought to the front with its edits as they
    /// are. `newest` is the history's newest entry (nil when it is empty).
    static func focusEditor(forLastCapture newest: HistoryEntry?) -> Bool {
        bringForward(OpenEditorIdentity.index(forLastCapture: newest, in: activeControllers.map(\.identity))
            .map { activeControllers[$0] })
    }

    /// Brings an open editor to the front, out of the Dock if it is minimized.
    /// False when there is no such editor.
    @discardableResult
    private static func bringForward(_ controller: DetachedEditorWindowController?) -> Bool {
        guard let controller else { return false }
        // Add Capture hid the window to select an area over it, and brings it
        // back itself.
        guard let window = controller.window, controller.addCaptureHandler == nil else { return true }
        window.bringEditorForward()
        return true
    }

    private func updateWindowTitle() {
        guard let window else { return }
        if let projectURL {
            window.title = projectURL.deletingPathExtension().lastPathComponent
            window.representedURL = projectURL
        } else {
            window.title = defaultWindowTitle
            window.representedURL = nil
        }
        window.isDocumentEdited = projectURL != nil && isDirty()
    }

    // MARK: - Editable project (.macshot)

    @objc func saveMacshotProject(_ sender: Any?) {
        saveProject(choosingLocation: projectURL == nil)
    }

    @objc func saveMacshotProjectAs(_ sender: Any?) {
        saveProject(choosingLocation: true)
    }

    /// Capture the editor exactly as it is now (image, editable annotations,
    /// edit state, flattened output) before any panel can let it change. Nil
    /// when that fails or the user cancels the question about redactions.
    func captureProjectSave(askAgain: Bool,
                            completion: @escaping ((MacshotProjectFile.Snapshot, HistorySave)?) -> Void) {
        guard let view = overlayView else { return completion(nil) }
        view.commitTextFieldIfNeeded()
        guard let save = captureHistorySave(), let raw = view.captureSelectedRegionRaw() else { return completion(nil) }
        let annotations = view.annotations.map { $0.clone() }
        let finish: (ProjectRedactions.Choice?) -> Void = { [weak self] choice in
            guard let self, let choice else { return completion(nil) }
            do {
                completion((try self.projectSnapshot(of: raw, annotations, choice, save), save))
            } catch {
                (NSApp.delegate as? AppDelegate)?.showFailureToast(
                    String(format: L("Could not save the project: %@"), error.localizedDescription))
                completion(nil)
            }
        }
        guard annotations.contains(where: \.isRedaction) else { return finish(.keepEditable) }
        if !askAgain, let projectRedactions { return finish(projectRedactions) }
        askAboutRedactions(window) { [weak self] choice in
            if let choice { self?.projectRedactions = choice }
            finish(choice)
        }
    }

    private func projectSnapshot(of raw: NSImage, _ annotations: [Annotation], _ redactions: ProjectRedactions.Choice,
                                 _ save: HistorySave) throws -> MacshotProjectFile.Snapshot {
        guard redactions == .flatten else {
            return try MacshotProjectFile.Snapshot(
                rawImage: raw, flattenedImage: save.image, annotations: annotations.filter { $0.isMovable },
                editState: save.editState)
        }
        guard let flat = ProjectRedactions.flatten(annotations, into: raw),
              let picture = AnnotationCompositor.render(flat.annotations, over: flat.image) else {
            throw MacshotProjectFile.ProjectError.cannotEncode
        }
        return try MacshotProjectFile.Snapshot(
            rawImage: flat.image, flattenedImage: applyPostProcessing(picture), annotations: flat.annotations,
            editState: save.editState)
    }

    private func saveProject(choosingLocation: Bool, completion: ((Bool) -> Void)? = nil) {
        if waitsForRedactions({ $0.saveProject(choosingLocation: choosingLocation, completion: completion) }) { return }
        captureProjectSave(askAgain: choosingLocation) { [weak self] captured in
            guard let self, let (snapshot, save) = captured else { completion?(false); return }
            self.saveProject(snapshot, save: save, choosingLocation: choosingLocation, completion: completion)
        }
    }

    private func saveProject(_ snapshot: MacshotProjectFile.Snapshot, save: HistorySave, choosingLocation: Bool,
                             completion: ((Bool) -> Void)?) {
        // A Save As still in the queue already decided where the project lives.
        if !choosingLocation, let target = requestedProjectURL ?? projectURL {
            writeProject(snapshot, save: save, to: target, completion: completion)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [MacshotProjectFile.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let isFlattened = projectRedactions == .flatten && save.annotationData?.annotations.contains(where: \.isRedaction) == true
        panel.message = isFlattened
            ? L("Saves the image with its redactions built in. Open the file in macshot to keep editing.")
            : L("Saves the image with every annotation still editable. Open the file in macshot to keep editing.")
        if let projectURL {
            panel.directoryURL = projectURL.deletingLastPathComponent()
            panel.nameFieldStringValue = projectURL.lastPathComponent
        } else {
            panel.directoryURL = SaveDirectoryAccess.directoryHint()
            panel.nameFieldStringValue = FilenameFormatter.defaultImageFilename(
                fileExtension: MacshotProjectFile.fileExtension)
        }
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { completion?(false); return }
            guard let self else { completion?(false); return }
            self.writeProject(snapshot, save: save, to: url, completion: completion)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    /// One queued project write; later requests replace an unstarted one.
    private struct ProjectWrite {
        let snapshot: MacshotProjectFile.Snapshot
        let save: HistorySave
        let url: URL
        var completions: [(Bool) -> Void]
    }
    private var isWritingProject = false
    private var pendingProjectWrites: [ProjectWrite] = []
    /// Where the newest submitted save goes (ahead of `projectURL`, which
    /// changes only when a write completes).
    private var requestedProjectURL: URL?

    /// Writes are serialized per editor: two quick saves must never let the
    /// older state land last (and leave the file stale while the editor shows
    /// clean). A newer request for the same file replaces a queued one and
    /// every caller hears the outcome of the write that covers its state; a
    /// request for another file (Save As) queues behind it.
    private func writeProject(_ snapshot: MacshotProjectFile.Snapshot, save: HistorySave, to url: URL,
                              completion: ((Bool) -> Void)?) {
        requestedProjectURL = url
        var request = ProjectWrite(snapshot: snapshot, save: save, url: url, completions: completion.map { [$0] } ?? [])
        guard !isWritingProject else {
            if let last = pendingProjectWrites.last, last.url.standardizedFileURL == url.standardizedFileURL {
                request.completions = last.completions + request.completions
                pendingProjectWrites[pendingProjectWrites.count - 1] = request
            } else {
                pendingProjectWrites.append(request)
            }
            return
        }
        startProjectWrite(request)
    }

    private func startProjectWrite(_ request: ProjectWrite) {
        isWritingProject = true
        MacshotProjectFile.write(request.snapshot, to: request.url) { [weak self] result in
            guard let self else {
                let succeeded = (try? result.get()) != nil
                request.completions.forEach { $0(succeeded) }
                return
            }
            self.isWritingProject = false
            let succeeded: Bool
            switch result {
            case .success(let url):
                succeeded = true
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                self.projectURL = url
                self.screenshotNeverOutput = false
                // Clean only if nothing changed while the file was written.
                if self.overlayView?.undoStateIdentity == request.save.undoState
                    && self.overlayView?.captureEditState() == request.save.editState {
                    self.lastSavedUndoState = request.save.undoState
                    self.lastSavedEditState = request.save.editState
                }
                self.refreshDoneButtonVisibility()
                self.playCopySound()
                // Like any other output, keep the capture's history entry
                // (and its thumbnail) in step with what was saved.
                self.autoSaveToHistoryIfNeeded(request.save)
            case .failure(let error):
                succeeded = false
                // A failed Save As must not redirect later saves to a file
                // that was never written.
                if self.pendingProjectWrites.isEmpty { self.requestedProjectURL = self.projectURL }
                if !(error is CancellationError) {
                    (NSApp.delegate as? AppDelegate)?.showFailureToast(
                        String(format: L("Could not save the project: %@"), error.localizedDescription))
                }
            }
            let clean = succeeded && !self.isDirty()
            request.completions.forEach { $0(clean) }
            if !self.pendingProjectWrites.isEmpty {
                self.startProjectWrite(self.pendingProjectWrites.removeFirst())
            }
        }
    }

    /// Record the current state as the "clean" baseline against which a close
    /// prompts (or doesn't). Call after open and after every save.
    private func captureCleanBaseline(_ view: OverlayView) {
        lastSavedUndoState = view.undoStateIdentity
        lastSavedEditState = view.captureEditState()
        refreshDoneButtonVisibility()
    }

    /// True if the user has edited anything since the clean baseline.
    private func isDirty() -> Bool {
        guard let view = overlayView else { return false }
        return screenshotNeverOutput || view.undoStateIdentity != lastSavedUndoState
            || view.captureEditState() != lastSavedEditState
    }

    /// Show the "Done" (commit-to-history) button only when there are unsaved
    /// edits — like the overlay → editor flow, which has no Done until you draw.
    private func refreshDoneButtonVisibility() {
        if isDirty() {
            topBar?.showDoneButton()
        } else {
            topBar?.hideDoneButton()
        }
        window?.isDocumentEdited = projectURL != nil && isDirty()
    }

    // MARK: - NSWindowDelegate

    @objc private func scrollPositionDidChange(_ notification: Notification) {
        if let scrollView = notification.object as? NSScrollView { topBar?.updateZoom(scrollView.magnification) }
    }

    /// Whether closing has to ask "Save changes?".
    ///
    /// Typing that has not left the text box is an edit too: it is committed
    /// first, so it counts instead of closing without a word, and Save & Close
    /// saves it. Only warn when the user actually changed something since the
    /// editor's clean baseline (captured at open, after existing annotations +
    /// edit state were applied). Annotation/image edits change the undo
    /// identity; beautify and effects changes show up in the edit state,
    /// compared by value. We do NOT byte-compare re-serialized state — that
    /// was unstable (re-encoded PNGs / float JSON) and nagged on a pristine
    /// close. Same rule whether or not the entry is linked to history.
    func closeNeedsConfirmation() -> Bool {
        guard let view = overlayView else { return false }
        view.commitTextFieldIfNeeded()
        return isDirty()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let view = overlayView else { return true }
        guard closeNeedsConfirmation() else { return true }

        let alert = NSAlert()
        alert.messageText = L("Save changes?")
        alert.informativeText = L("Your annotations will be lost if you close without saving.")
        alert.addButton(withTitle: L("Save & Close"))
        alert.addButton(withTitle: L("Discard"))
        alert.addButton(withTitle: L("Cancel"))
        alert.alertStyle = .warning

        alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
            guard let self = self else { return }
            switch response {
            case .alertFirstButtonReturn:
                // A project's changes belong in its file; everything else
                // keeps going to history.
                if self.projectURL != nil {
                    self.saveProject(choosingLocation: false) { [weak sender] clean in
                        guard clean else { return }
                        sender?.close()
                    }
                    return
                }
                self.saveToHistory { [weak self, weak sender] success in
                    guard success, let self, !self.isDirty() else { return }
                    sender?.close()
                }
            case .alertSecondButtonReturn:
                // Discard — close without saving, suppress re-triggering the warning
                self.historyEntryID = nil
                self.screenshotNeverOutput = false
                self.captureCleanBaseline(view)
                sender?.close()
            default:
                break  // Cancel
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        overlayView?.reset()
        overlayView?.overlayDelegate = nil
        window?.contentView = nil
        overlayView = nil
        window = nil
        Self.activeControllers.removeAll { $0 === self }
        if Self.activeControllers.isEmpty {
            (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
        }
        let closed = hooks
        hooks = []
        closed.forEach { $0.onClose?() }
    }

    /// One output action owns its image, editable data and clean-state marker.
    /// A file-save completion must not combine that image with later edits.
    struct HistorySave {
        let image: NSImage
        let annotationData: CaptureAnnotationData?
        let undoState: UUID
        let editState: CaptureEditState
        let revision: UInt64
    }

    /// Every editor output renders through here: Done, Copy, Save, Save As,
    /// Save & Close, Pin, Upload, Share, drag-out and project saves.
    func captureHistorySave() -> HistorySave? {
        // The top bar's buttons do not pass through the canvas, so text still
        // being typed would otherwise be left out — and a re-edited label,
        // already lifted out of the annotations, written back to history
        // without it.
        overlayView?.commitTextFieldIfNeeded()
        guard let view = overlayView, let composited = view.captureSelectedRegion() else { return nil }
        return HistorySave(image: applyPostProcessing(composited), annotationData: currentAnnotationData(),
            undoState: view.undoStateIdentity, editState: view.captureEditState(), revision: contentRevision)
    }

    /// First line of every output: true when a redaction is still searching. The
    /// output then runs once everything it found is covered; when nothing was,
    /// it never does and its completion isn't called.
    private func waitsForRedactions(_ output: @escaping (DetachedEditorWindowController) -> Void) -> Bool {
        overlayView?.holdForRedactions { [weak self] in
            if let self { output(self) }
        } ?? false
    }

    /// Save current editor state to the linked history entry (without closing).
    private func saveToHistory(completion: ((Bool) -> Void)? = nil) {
        if waitsForRedactions({ $0.saveToHistory(completion: completion) }) { return }
        guard let save = captureHistorySave() else { completion?(false); return }
        saveToHistory(save, completion: completion)
    }

    private func saveToHistory(_ save: HistorySave, completion: ((Bool) -> Void)? = nil) {
        // File-save callbacks may arrive in a different order from the user's
        // output actions. Never replace an already submitted newer edit.
        guard save.revision >= newestHistorySaveRevision else { completion?(false); return }
        newestHistorySaveRevision = save.revision
        let finalImage = save.image
        let data = save.annotationData
        let finished: (Bool) -> Void = { [weak self] success in
            guard let self else { completion?(success); return }
            let unchanged = self.overlayView?.undoStateIdentity == save.undoState
                && self.overlayView?.captureEditState() == save.editState
            if success {
                self.screenshotNeverOutput = false
                self.lastSavedUndoState = save.undoState
                self.lastSavedEditState = save.editState
                self.refreshDoneButtonVisibility()
                if let id = self.historyEntryID {
                    (NSApp.delegate as? AppDelegate)?.refreshThumbnail(for: id, image: finalImage, annotationData: data)
                }
                self.hooks.forEach { $0.onSaved?(finalImage, data, self.historyEntryID) }
            }
            completion?(success && unchanged)
        }
        let history = ScreenshotHistory.shared
        guard history.maxEntries > 0 else {
            // Save & Close still needs a durable destination when the user has
            // disabled history. Honour the normal save preference/sheet.
            historyEntryID = nil
            ImageSaveService.save(finalImage, sheetWindow: window, completion: finished)
            return
        }
        if let id = historyEntryID, history.containsEntry(id: id) {
            history.updateEntry(id: id, compositedImage: finalImage, rawImage: data?.rawImage,
                annotations: data?.annotations, editState: data?.editState, completion: finished)
        } else {
            historyEntryID = history.add(image: finalImage, rawImage: data?.rawImage,
                annotations: data?.annotations, editState: data?.editState, completion: finished)
            if historyEntryID != nil {
                topBar?.onDone = { [weak self] in self?.commitToHistory() }
            }
        }
    }

    /// Commit current editor state back to the history entry, then close.
    private func commitToHistory() {
        if waitsForRedactions({ $0.commitToHistory() }) { return }
        guard let save = captureHistorySave() else { return }
        saveToHistory(save) { [weak self] success in
            guard success, let self, !self.isDirty() else { return }
            self.window?.close()
            if let entryID = self.historyEntryID {
                (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: save.image, annotationData: save.annotationData, historyEntryID: entryID)
            }
        }
    }

    // MARK: - Drag out (#514)

    /// Snapshot the output for a drag from the top-bar handle. Like Copy, the
    /// image includes annotations, effects and beautify as they are right now.
    func beginDragOut() -> NSImage? {
        // The drag begins now or not at all.
        guard overlayView?.redactions.isBusy != true else {
            overlayView?.showOverlayError(L("Still redacting. Try again in a moment."), isError: false)
            return nil
        }
        overlayView?.commitTextFieldIfNeeded()
        guard let save = captureHistorySave() else { return nil }
        pendingDragSave = save
        return save.image
    }

    /// A dropped image counts as output (no "unsaved capture" warning on close)
    /// and its exact state goes to history, just like Copy.
    private func finishDragOut(accepted: Bool) {
        guard let save = pendingDragSave else { return }
        pendingDragSave = nil
        guard accepted else { return }
        autoSaveToHistoryIfNeeded(save)
    }

    /// Called by output actions (copy, save, etc.) to persist changes to history.
    private func autoSaveToHistoryIfNeeded(_ save: HistorySave) {
        screenshotNeverOutput = false
        guard ScreenshotHistory.shared.maxEntries > 0 else { return }
        saveToHistory(save)
    }

    private func currentAnnotationData() -> CaptureAnnotationData? {
        guard let view = overlayView else { return nil }
        let annotations = view.annotations.filter { $0.isMovable }.map { $0.clone() }
        let editState = view.captureEditState()
        guard !annotations.isEmpty || editState.hasEditableState,
              let rawImage = view.captureSelectedRegionRaw() else { return nil }
        return CaptureAnnotationData(
            rawImage: rawImage,
            annotations: annotations,
            editState: editState.hasEditableState ? editState : nil
        )
    }

    /// Apply image effects and beautify to the captured image.
    private func applyPostProcessing(_ image: NSImage) -> NSImage {
        var result = image
        if let view = overlayView, view.effectsActive {
            result = ImageEffects.apply(to: result, config: view.effectsConfig)
        }
        if let view = overlayView, view.beautifyEnabled {
            result = BeautifyRenderer.render(image: result, config: view.beautifyConfig)
        }
        return result
    }
}

// MARK: - OverlayViewDelegate

extension DetachedEditorWindowController: OverlayViewDelegate {
    func overlayViewDidFinishSelection(_ rect: NSRect) {}
    func overlayViewSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidBeginSelection() {}
    func overlayViewRemoteSelectionDidChange(_ rect: NSRect) {}
    func overlayViewRemoteSelectionDidFinish(_ rect: NSRect) {}
    func overlayViewDidCancel() { window?.performClose(nil) }

    func overlayViewDidConfirm() {
        if waitsForRedactions({ $0.overlayViewDidConfirm() }) { return }
        guard let save = captureHistorySave() else { return }
        ImageEncoder.copyToClipboard(save.image)
        playCopySound()
        autoSaveToHistoryIfNeeded(save)
        if UserDefaults.standard.bool(forKey: "closeEditorAfterCopy") {
            window?.close()
        }
        (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: save.image, annotationData: save.annotationData, historyEntryID: historyEntryID)
    }

    func overlayViewDidRequestSave() {
        switch SaveActionPreference.current {
        case .saveToFolder:
            overlayViewDidRequestFileSave()
        case .askWhereToSave:
            overlayViewDidRequestSaveAs()
        }
    }

    func overlayViewDidRequestSaveAs() {
        if waitsForRedactions({ $0.overlayViewDidRequestSaveAs() }) { return }
        guard let save = captureHistorySave() else { return }
        ImageSaveService.showSavePanel(for: save.image, sheetWindow: window) { [weak self] success in
            if success {
                self?.playCopySound()
                self?.autoSaveToHistoryIfNeeded(save)
            }
        }
    }

    func overlayViewDidRequestPin() {
        if waitsForRedactions({ $0.overlayViewDidRequestPin() }) { return }
        guard let save = captureHistorySave() else { return }
        playCopySound()
        (NSApp.delegate as? AppDelegate)?.showPin(image: save.image)
        autoSaveToHistoryIfNeeded(save)
    }

    func overlayViewDidRequestOCR() {
        if waitsForRedactions({ $0.overlayViewDidRequestOCR() }) { return }
        guard let image = overlayView?.captureSelectedRegion(),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            VisionOCR.performTextAndQRCodeRecognition(cgImage: cgImage) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    // OCR & QR action: 0 = window + copy, 1 = window only, 2 = copy only
                    let ocrAction = UserDefaults.standard.integer(forKey: "ocrAction")
                    let shouldCopy = ocrAction == 0 || ocrAction == 2
                    let shouldShowWindow = ocrAction == 0 || ocrAction == 1

                    if shouldCopy && !result.copyText.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.copyText, forType: .string)
                    }
                    if shouldShowWindow {
                        self.ocrController?.close()
                        let ocr = OCRResultController(result: result, image: image)
                        ocr.onClose = { [weak self, weak ocr] in
                            if self?.ocrController === ocr { self?.ocrController = nil }
                        }
                        self.ocrController = ocr
                        ocr.show()
                    }
                }
            }
        }
    }

    func overlayViewDidRequestQuickSave() {
        if waitsForRedactions({ $0.overlayViewDidRequestQuickSave() }) { return }
        guard let save = captureHistorySave() else { return }

        let mode = QuickCaptureMode.current

        if mode.shouldCopyImage {
            ImageEncoder.copyToClipboard(save.image)
        }
        if mode.shouldSave {
            ImageSaveService.saveToConfiguredFolder(
                save.image,
                sheetWindow: window,
                copyPathToClipboard: mode.copyPathOverride)
        }
        playCopySound()
        autoSaveToHistoryIfNeeded(save)
        (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: save.image, annotationData: save.annotationData, historyEntryID: historyEntryID)
    }

    func overlayViewDidRequestFileSave() {
        if waitsForRedactions({ $0.overlayViewDidRequestFileSave() }) { return }
        guard let save = captureHistorySave() else { return }
        ImageSaveService.saveToConfiguredFolder(save.image, sheetWindow: window) { [weak self] success in
            if success {
                self?.playCopySound()
                self?.autoSaveToHistoryIfNeeded(save)
            }
        }
    }

    func overlayViewDidRequestUpload() {
        #if !OFFLINE
        if waitsForRedactions({ $0.overlayViewDidRequestUpload() }) { return }
        guard let save = captureHistorySave() else { return }
        playCopySound()
        (NSApp.delegate as? AppDelegate)?.uploadImage(save.image)
        autoSaveToHistoryIfNeeded(save)
        #endif
    }

    func overlayViewDidRequestShare(anchorView: NSView?) {
        if waitsForRedactions({ $0.overlayView?.handleToolbarAction(.share) }) { return }
        guard let save = captureHistorySave(), let imageData = ImageEncoder.encode(save.image) else { return }
        let tempURL = TmpScratchDirectory.makeURL(filename: FilenameFormatter.defaultImageFilename())
        try? imageData.write(to: tempURL)

        let picker = NSSharingServicePicker(items: [tempURL])
        if let anchor = anchorView {
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minX)
        } else if let view = overlayView {
            picker.show(relativeTo: .zero, of: view, preferredEdge: .minY)
        }
        autoSaveToHistoryIfNeeded(save)
    }

    @available(macOS 14.0, *)
    func overlayViewDidRequestRemoveBackground() {
        if waitsForRedactions({ $0.overlayViewDidRequestRemoveBackground() }) { return }
        guard let image = overlayView?.captureSelectedRegion(),
              let cgImage = image.backingCGImage else { return }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
                guard let result = request.results?.first else { return }
                let mask = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
                let orig = CIImage(cgImage: cgImage)
                guard let filter = CIFilter(name: "CIBlendWithMask") else { return }
                filter.setValue(orig, forKey: kCIInputImageKey)
                filter.setValue(CIImage(cvPixelBuffer: mask), forKey: kCIInputMaskImageKey)
                filter.setValue(CIImage(color: .clear).cropped(to: orig.extent), forKey: kCIInputBackgroundImageKey)
                guard let out = filter.outputImage,
                      let cg = CIContext().createCGImage(out, from: out.extent) else { return }
                DispatchQueue.main.async {
                    let finalImage = NSImage(cgImage: cg, size: image.size)
                    ImageEncoder.copyToClipboard(finalImage)
                    self.playCopySound()
                    (NSApp.delegate as? AppDelegate)?.showFloatingThumbnail(image: finalImage)
                }
            } catch {}
        }
    }

    func overlayViewDidRequestEnterRecordingMode() {}
    func overlayViewDidRequestStartRecording(rect: NSRect) {}
    func overlayViewDidRequestStopRecording() {}
    func overlayViewDidRequestDetach() {}
    func overlayViewDidRequestScrollCapture(rect: NSRect) {}
    func overlayViewDidRequestStopScrollCapture() {}
    func overlayViewDidRequestCancelScrollCapture() {}
    func overlayViewDidRequestToggleAutoScroll() {}
    func overlayViewDidRequestAccessibilityPermission() {}
    func overlayViewDidRequestInputMonitoringPermission() {}
    func overlayViewDidChangeSnapMode() {}  // Not applicable in editor mode

    func overlayViewDidRequestAddCapture() {
        guard let editorWindow = window else { return }

        // Hide editor window while capturing
        editorWindow.orderOut(nil)
        ColorCopyToastController.dismiss()
        let app = NSApp.delegate as? AppDelegate
        app?.addCaptureStarts()

        ScreenCaptureManager.captureAllScreens { [weak self] captures in
            // The overlays are up by then, and hide the pins that come back.
            defer { app?.addCaptureEnded() }
            guard let self = self else { return }
            guard !captures.isEmpty else {
                editorWindow.makeKeyAndOrderFront(nil)
                return
            }

            let handler = AddCaptureOverlayHandler()
            handler.onCapture = { [weak self] image in
                guard let self = self else { return }
                self.addCapturedImage(image)
                self.addCaptureHandler = nil
            }
            handler.onCancel = { [weak self] in
                self?.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                self?.addCaptureHandler = nil
            }
            self.addCaptureHandler = handler

            NSApp.activate(ignoringOtherApps: true)
            for capture in captures {
                let controller = OverlayWindowController(capture: capture)
                controller.overlayDelegate = handler
                controller.setAutoConfirmMode()  // no toolbars, auto-confirm on selection
                controller.showOverlay()
                handler.overlayControllers.append(controller)
            }
        }
    }

    private func addCapturedImage(_ image: NSImage) {
        guard let view = overlayView else { return }

        view.addCaptureImage(image)

        // Update top bar size label
        if let cg = view.screenshotImage?.backingCGImage,
           let container = window?.contentView {
            for sub in container.subviews {
                if let topBar = sub as? EditorTopBarView {
                    topBar.updateSizeLabel(width: cg.width, height: cg.height)
                    break
                }
            }
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(view)
    }

    private func playCopySound() {
        let enabled = UserDefaults.standard.object(forKey: "playCopySound") as? Bool ?? true
        guard enabled else { return }
        CaptureSound.shared.play()
    }
}

// MARK: - Add Capture Overlay Handler

/// Lightweight delegate that handles the temporary overlay lifecycle during "Add Capture".
/// Captures the selected region and returns it to the editor controller.
@MainActor
private class AddCaptureOverlayHandler: NSObject, OverlayWindowControllerDelegate {

    var overlayControllers: [OverlayWindowController] = []
    var onCapture: ((NSImage) -> Void)?
    var onCancel: (() -> Void)?

    private func dismissOverlays() {
        for controller in overlayControllers {
            controller.dismiss()
        }
        overlayControllers.removeAll()
    }

    func overlayDidCancel(_ controller: OverlayWindowController) {
        dismissOverlays()
        onCancel?()
    }

    func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?, annotationData: CaptureAnnotationData?) {
        let image = capturedImage ?? overlayCrossScreenImage(controller)
        dismissOverlays()
        if let image = image {
            onCapture?(image)
        } else {
            onCancel?()
        }
    }

    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?, source: PinSource?) {
        dismissOverlays()
        onCapture?(image)
    }
    func overlayDidRequestOCR(_ controller: OverlayWindowController, result: OCRScanResult, image: NSImage?) {}
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?) {}
    func overlayDidRequestStartRecording(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
    func overlayDidRequestStopRecording(_ controller: OverlayWindowController) {}
    func overlayDidRequestScrollCapture(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
    func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController) {}
    func overlayDidRequestCancelScrollCapture(_ controller: OverlayWindowController) {}
    func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController) {}
    func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController) {}
    func overlayDidRequestInputMonitoringPermission(_ controller: OverlayWindowController) {}
    func overlayDidBeginSelection(_ controller: OverlayWindowController) {
        // Clear selections on other overlays
        for other in overlayControllers where other !== controller {
            other.clearSelection()
            other.setRemoteSelection(.zero)
        }
    }
    func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {
        for other in overlayControllers where other !== controller {
            let otherOrigin = other.screen.frame.origin
            let localRect = NSRect(x: globalRect.origin.x - otherOrigin.x,
                                   y: globalRect.origin.y - otherOrigin.y,
                                   width: globalRect.width, height: globalRect.height)
            let clipped = localRect.intersection(NSRect(origin: .zero, size: other.screen.frame.size))
            other.setRemoteSelection(clipped.isEmpty ? .zero : clipped, fullRect: localRect)
        }
    }
    func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
    func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect) {}

    func overlayCrossScreenImage(_ controller: OverlayWindowController) -> NSImage? {
        let others = overlayControllers.filter { $0 !== controller && $0.remoteSelectionRect.width >= 1 }
        guard !others.isEmpty else { return nil }
        return controller.crossScreenImage(with: others)
    }

    func overlayDidChangeSnapMode(_ controller: OverlayWindowController) {
        // Notify all other overlays to redraw (for multi-monitor setups during "Add Capture" in editor)
        for other in overlayControllers where other !== controller {
            other.refreshSnapMode()
        }
    }
}
