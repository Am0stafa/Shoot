import AVFoundation
import AppKit
import UniformTypeIdentifiers

// Saving, copying and uploading. Every output renders from an immutable copy
// of the project through `VideoEditorExporter`, publishes atomically, and
// runs as a `MediaExportCoordinator` job that outlives the window.
extension VideoEditorWindowController {

    // MARK: Export panel

    @objc func showExportPanel(_ sender: NSView) {
        let panel = VideoExportPanel(settings: exportSettings, controller: self)
        PopoverHelper.show(panel, size: panel.fittingSize, relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func exportSettingsChanged(_ settings: VideoExportSettings) {
        let previousFormat = exportSettings.format
        exportSettings = settings
        // Record GIF preselects GIF for its window only: changing quality or
        // scale there must not make GIF everyone's default export format.
        var remembered = settings
        if settings.format == previousFormat { remembered.format = VideoExportSettings.load().format }
        remembered.save()
        savedURL = nil
    }

    /// Estimated file size and output size text for the export panel.
    func exportSummary(_ settings: VideoExportSettings) -> String {
        var parts: [String] = []
        if let size = exporter.outputSize(settings) { parts.append("\(Int(size.width))×\(Int(size.height))") }
        parts.append(VideoTransportBar.format(VideoRenderPlanner.outputDuration(project: editorDocument.project)))
        if let bytes = exporter.estimatedBytes(settings) {
            parts.append("~" + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Save

    @objc func saveAction() { PopoverHelper.dismiss(); saveVideo() }
    @objc func saveAsAction() { PopoverHelper.dismiss(); saveVideoAs() }

    /// Saves to the recordings folder, or asks where when it isn't set.
    func saveVideo() {
        guard !isExporting else { return }
        guard let directory = SaveDirectoryAccess.resolveRecordingDirectoryIfAccessible() else {
            saveVideoAs()
            return
        }
        let ext = exportSettings.format == .gif ? "gif" : "mp4"
        let base = editorDocument.source.originalURL.deletingPathExtension().lastPathComponent
        var destination = directory.appendingPathComponent(base + "." + ext)
        // Never replace an unrelated file silently: pick a free name.
        var n = 2
        while FileManager.default.fileExists(atPath: destination.path), destination != savedURL {
            destination = directory.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        export(to: destination, directory: directory)
    }

    func saveVideoAs() {
        guard !isExporting, let window else { return }
        let panel = NSSavePanel()
        let gif = exportSettings.format == .gif
        panel.allowedContentTypes = gif ? [.gif] : [.mpeg4Movie]
        panel.nameFieldStringValue = editorDocument.source.originalURL.deletingPathExtension().lastPathComponent + (gif ? ".gif" : ".mp4")
        panel.directoryURL = SaveDirectoryAccess.recordingDirectoryHint()
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, !self.isExporting, response == .OK, let url = panel.url else { return }
            self.export(to: url, directory: nil)
        }
    }

    private func export(to destination: URL, directory: URL?) {
        let directoryLease = SaveDirectoryLease(alreadyAccessing: directory)
        let settings = exportSettings
        let revision = editorDocument.revision
        let snapshot = editorDocument.source
        let sourceURL = editorDocument.source.mediaURL
        let sourceLease = editorDocument.source.lease
        // Completions hold only these values and a weak editor: closing the
        // window mid-export must not discard the result.
        let reporter = VideoExportReporter(owner: self)
        do {
            if settings.format == .gif {
                let request = try exporter.gifRequest(settings, outputURL: destination)
                startExport(status: L("Processing GIF…"), title: destination.lastPathComponent, operation: { cancellation, progress in
                    try await GIFExporter.export(request, cancellation: cancellation, progress: progress)
                }, completion: { [directoryLease] result in
                    defer { withExtendedLifetime(directoryLease) {} }
                    reporter.finishSave(result, destination: destination, revision: revision, snapshot: snapshot)
                })
                return
            }
            let job: VideoExportJob? = exporter.needsRender(settings)
                ? try exporter.mp4Job(settings, outputURL: destination) : nil
            startExport(status: job == nil ? L("Saving...") : L("Exporting..."), title: destination.lastPathComponent,
                operation: { cancellation, progress in
                    let save = try await MediaExportIO.perform { () throws -> AtomicMediaSave in
                        try cancellation.check()
                        return try AtomicMediaSave(destinationURL: destination)
                    }
                    if let job {
                        try await job.export(to: save.stagingURL) { progress($0) }
                    } else {
                        try await MediaExportIO.perform {
                            try save.copySource(sourceURL, checkCancellation: { try cancellation.check() }, progress: progress)
                        }
                    }
                    try await MediaExportIO.perform {
                        try save.commit(beforePublish: { try cancellation.beginPublication() })
                    }
                }, completion: { [directoryLease, sourceLease] result in
                    defer { withExtendedLifetime(directoryLease) {}; withExtendedLifetime(sourceLease) {} }
                    reporter.finishSave(result, destination: destination, revision: revision, snapshot: snapshot)
                })
        } catch {
            showStatus(L("Export failed") + ": " + error.localizedDescription, isError: true)
        }
    }

    @objc func revealAction() {
        PopoverHelper.dismiss()
        guard let url = savedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Copy

    @objc func copyAction() {
        PopoverHelper.dismiss()
        guard !isExporting else { return }
        let settings = exportSettings
        let reporter = VideoExportReporter(owner: self)
        if let savedURL, savedRevision == editorDocument.revision,
           savedURL.pathExtension.lowercased() == (settings.format == .gif ? "gif" : "mp4") {
            VideoExportClipboard.copy(savedURL, isGIF: settings.format == .gif)
            reporter.succeeded(L("Copied to clipboard!"))
            return
        }
        // The render can take minutes and outlive the editor: whatever the
        // user copies meanwhile is newer than this request and stays.
        let clipboard = NSPasteboard.general.changeCount
        renderTemporary(settings, reporter: reporter) { url, folder in
            guard VideoExportClipboard.copy(url, isGIF: settings.format == .gif, ifUnchangedSince: clipboard) else {
                try? FileManager.default.removeItem(at: folder)
                reporter.failed(L("Not copied: the clipboard changed during the export."))
                return
            }
            reporter.succeeded(L("Copied to clipboard!"))
        }
    }

    /// Renders the edited video to a temporary file that outlives the editor.
    /// `then` receives the file and its private folder, even after the editor
    /// has closed; a failure removes the folder and is reported.
    private func renderTemporary(_ settings: VideoExportSettings, reporter: VideoExportReporter,
                                 then: @escaping @MainActor (_ file: URL, _ folder: URL) -> Void) {
        let ext = settings.format == .gif ? "gif" : "mp4"
        let base = editorDocument.source.originalURL.deletingPathExtension().lastPathComponent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-share/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(FilenameSanitizer.sanitize(base) + "." + ext)
        let sourceURL = editorDocument.source.mediaURL
        let sourceLease = editorDocument.source.lease
        do {
            if settings.format == .gif {
                let request = try exporter.gifRequest(settings, outputURL: output)
                startExport(status: L("Processing GIF…"), title: output.lastPathComponent, operation: { cancellation, progress in
                    try await GIFExporter.export(request, cancellation: cancellation, progress: progress)
                }, completion: { result in
                    reporter.finishTemporary(result, folder: folder) { then(output, folder) }
                })
                return
            }
            let job: VideoExportJob? = exporter.needsRender(settings) ? try exporter.mp4Job(settings, outputURL: output) : nil
            startExport(status: L("Exporting..."), title: output.lastPathComponent, operation: { cancellation, progress in
                if let job {
                    try await job.export(to: output) { progress($0) }
                    try cancellation.beginPublication()
                } else {
                    // The atomic commit begins publication itself.
                    try await MediaExportIO.perform {
                        let save = try AtomicMediaSave(destinationURL: output)
                        try save.copySource(sourceURL, checkCancellation: { try cancellation.check() }, progress: progress)
                        try save.commit(overwritingExisting: false, beforePublish: cancellation.beginPublication)
                    }
                }
            }, completion: { [sourceLease] result in
                defer { withExtendedLifetime(sourceLease) {} }
                reporter.finishTemporary(result, folder: folder) { then(output, folder) }
            })
        } catch {
            try? FileManager.default.removeItem(at: folder)
            showStatus(L("Export failed") + ": " + error.localizedDescription, isError: true)
        }
    }

    // MARK: Upload

    #if !OFFLINE
    @objc func uploadAction() {
        PopoverHelper.dismiss()
        guard !isExporting else { return }
        let provider = UserDefaults.standard.string(forKey: "uploadProvider") ?? "imgbb"
        if provider == "gdrive" && !GoogleDriveUploader.shared.isSignedIn {
            showStatus(L("Sign in to Google Drive in Settings"), isError: true); return
        }
        if provider == "s3" && !S3Uploader.shared.isConfigured {
            showStatus(L("Configure S3 in Settings"), isError: true); return
        }
        if provider != "gdrive" && provider != "s3" {
            showStatus(L("Video upload requires Google Drive or S3"), isError: true); return
        }
        let label = provider == "s3" ? "S3" : "Drive"
        // Held by the render and upload jobs, not the editor: the upload
        // starts, shows its progress and reports its link or error even
        // after the editor closes.
        let reporter = VideoExportReporter(owner: self)
        let uploadReporter = VideoUploadReporter(reporter: reporter, destination: label)
        let progress: @MainActor @Sendable (Double) -> Void = { fraction in uploadReporter.progress(fraction) }
        let upload: @MainActor (URL, URL?) -> Void = { url, temporaryFolder in
            let finish: (Result<String, Error>) -> Void = { result in
                // The uploader keeps its own copy of the body for retries.
                if let temporaryFolder { try? FileManager.default.removeItem(at: temporaryFolder) }
                uploadReporter.finish(result)
            }
            if provider == "s3" {
                S3Uploader.shared.uploadVideo(url: url, progress: progress, completion: finish)
            } else {
                GoogleDriveUploader.shared.uploadVideo(url: url, progress: progress, completion: finish)
            }
        }
        if let savedURL, savedRevision == editorDocument.revision {
            upload(savedURL, nil)
            return
        }
        showStatus(String(format: L("Uploading to %@... %d%%"), label, 0), persist: true)
        renderTemporary(exportSettings, reporter: reporter) { url, folder in upload(url, folder) }
    }
    #endif

    // MARK: Job lifecycle

    /// One app-owned lifecycle for every export. The progress window stays
    /// usable after the editor closes.
    func startExport(status: String, title: String,
                     operation: @escaping @MainActor (MediaExportCancellation, @escaping @Sendable (Double) -> Void) async throws -> Void,
                     completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard !isExporting else { completion(.failure(CancellationError())); return }
        isExporting = true
        topBar.exportButton.isEnabled = false
        topBar.copyButton.isEnabled = false
        let token = UUID()
        activeExportToken = token
        showStatus(status, persist: true)
        let job = MediaExportCoordinator.shared.start(title: title, status: status, operation: { [weak self] cancellation, report in
            let progress: @Sendable (Double) -> Void = { [weak self] fraction in
                guard fraction.isFinite else { return }
                report(fraction)
                let percent = Int(max(0, min(1, fraction)) * 100)
                DispatchQueue.main.async {
                    guard let self, self.activeExportToken == token, self.activeExportJob?.isCancelling != true else { return }
                    self.showStatus(status + " \(percent)%", persist: true)
                }
            }
            try await operation(cancellation, progress)
        }, completion: { [weak self] result in
            if let self {
                self.isExporting = false
                self.activeExportJob = nil
                self.activeExportToken = nil
                self.topBar.exportButton.isEnabled = true
                self.topBar.copyButton.isEnabled = true
                if case .failure(let error) = result, error is CancellationError { self.showStatus(L("Cancelled")) }
            }
            completion(result)
        })
        activeExportJob = job
        // Above the editor: its Cancel is the only way to stop the export.
        MediaExportProgressController.show(for: job, above: window)
    }
}

// MARK: - Results

extension VideoEditorWindowController: VideoExportOwner {
    var showsExportStatus: Bool { window?.isVisible == true }

    func showExportStatus(_ message: String, isError: Bool, persist: Bool) {
        showStatus(message, isError: isError, persist: persist)
    }

    func exportDidSave(to url: URL, revision: UInt64) {
        guard editorDocument?.revision == revision else { return }
        savedURL = url
        savedRevision = revision
    }
}

// MARK: - Export panel

/// Popover with output settings and the export actions.
final class VideoExportPanel: NSView {
    private var settings: VideoExportSettings
    private weak var controller: VideoEditorWindowController?
    private let summary = VideoEditorStyle.label("", size: 11.5, color: VideoEditorStyle.textSecondary)
    private let stack = NSStackView()
    private var qualityRow: NSView?
    private var fpsRow: NSView?
    private let resolutionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var resolutions: [VideoExportResolution] = []

    init(settings: VideoExportSettings, controller: VideoEditorWindowController) {
        self.settings = settings
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        appearance = NSAppearance(named: .darkAqua)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: 320),
        ])
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        stack.addArrangedSubview(VideoEditorStyle.label(L("Export"), size: 14, weight: .semibold))
        let format = InspectorSegmentRow(title: L("Format"), labels: ["MP4", "GIF"], selected: settings.format == .gif ? 1 : 0) { [weak self] i in
            self?.settings.format = i == 1 ? .gif : .mp4
            // Each format has its own sizes and remembered choice.
            self?.fillResolutions()
            self?.changed()
        }
        stack.addArrangedSubview(format)

        let resolutionTitle = VideoEditorStyle.label(L("Resolution"), size: 12)
        resolutionPopup.translatesAutoresizingMaskIntoConstraints = false
        resolutionPopup.controlSize = .small
        resolutionPopup.target = self
        resolutionPopup.action = #selector(resolutionChanged)
        let resolution = NSStackView(views: [resolutionTitle, resolutionPopup])
        resolution.orientation = .vertical
        resolution.alignment = .leading
        resolution.spacing = 6
        stack.addArrangedSubview(resolution)
        fillResolutions()

        let qualities: [VideoQuality] = [.high, .medium, .low]
        let quality = InspectorSegmentRow(title: L("Quality"), labels: [L("High"), L("Medium"), L("Low")],
                                          selected: qualities.firstIndex(of: settings.quality) ?? 0) { [weak self] i in
            self?.settings.quality = qualities[i]
            self?.changed()
        }
        qualityRow = quality
        stack.addArrangedSubview(quality)
        let rates = [10, 15, 20, 25, 30]
        let fps = InspectorSegmentRow(title: L("Frame rate"), labels: rates.map { "\($0)" },
                                      selected: rates.firstIndex(of: settings.gifFPS) ?? 1) { [weak self] i in
            self?.settings.gifFPS = rates[i]
            self?.changed()
        }
        fpsRow = fps
        stack.addArrangedSubview(fps)
        stack.addArrangedSubview(summary)

        guard let controller else { return }
        let save = VideoPillButton(title: L("Save"), symbol: "square.and.arrow.down", target: controller,
                                   action: #selector(VideoEditorWindowController.saveAction))
        save.fill = VideoEditorStyle.accent
        save.textColor = .white
        let saveAs = VideoPillButton(title: L("Save As…"), symbol: nil, target: controller,
                                     action: #selector(VideoEditorWindowController.saveAsAction))
        let copy = VideoPillButton(title: L("Copy"), symbol: "doc.on.doc", target: controller,
                                   action: #selector(VideoEditorWindowController.copyAction))
        let primary = NSStackView(views: [copy, saveAs, save])
        primary.spacing = 8
        primary.distribution = .fillEqually
        stack.addArrangedSubview(primary)
        primary.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        var secondary: [NSView] = []
        #if !OFFLINE
        secondary.append(VideoPillButton(title: L("Upload"), symbol: "icloud.and.arrow.up", target: controller,
                                         action: #selector(VideoEditorWindowController.uploadAction)))
        #endif
        if controller.savedURL != nil {
            secondary.append(VideoPillButton(title: L("Show in Finder"), symbol: "folder", target: controller,
                                             action: #selector(VideoEditorWindowController.revealAction)))
        }
        if !secondary.isEmpty {
            let row = NSStackView(views: secondary)
            row.spacing = 8
            row.distribution = .fillEqually
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        for view in [format, resolution, quality, fps] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        resolutionPopup.widthAnchor.constraint(equalTo: resolution.widthAnchor).isActive = true
        updateVisibility()
    }

    /// Lists the sizes this canvas offers for the current format, each titled
    /// with the exact size an export writes, and selects the remembered
    /// choice. Showing it never rewrites the remembered intent: a 2560 choice
    /// shown as Original on a small take still means 2560 on a large one.
    private func fillResolutions() {
        resolutionPopup.removeAllItems()
        resolutions = []
        guard let exporter = controller?.exporter else { return }
        for (choice, size) in exporter.resolutionChoices(for: settings.format) {
            // Added through the menu: addItem(withTitle:) drops equal titles.
            resolutionPopup.menu?.addItem(NSMenuItem(title: VideoExportResolutionMenu.title(for: choice.resolution, size: size),
                                                     action: nil, keyEquivalent: ""))
            resolutions.append(choice.resolution)
        }
        let selected = exporter.resolutionChoice(for: settings).resolution
        resolutionPopup.selectItem(at: resolutions.firstIndex(of: selected) ?? 0)
    }

    /// The pop-up sends its action even when the selected row is picked
    /// again; that keeps the intent the row stands for (such as GIF's
    /// on-screen size shown as the 1280 row).
    @objc private func resolutionChanged() {
        let i = resolutionPopup.indexOfSelectedItem
        guard resolutions.indices.contains(i), let exporter = controller?.exporter else { return }
        let intent = exporter.resolution(afterPicking: resolutions[i], in: settings)
        guard intent != settings.resolution else { return }
        settings.resolution = intent
        changed()
    }

    private func changed() {
        controller?.exportSettingsChanged(settings)
        updateVisibility()
    }

    private func updateVisibility() {
        qualityRow?.isHidden = settings.format == .gif
        fpsRow?.isHidden = settings.format != .gif
        summary.stringValue = controller?.exportSummary(settings) ?? ""
    }
}

// MARK: - GIF viewer

/// GIF files cannot be edited by AVFoundation; they open in a small viewer
/// with copy and reveal actions.
final class GIFPreviewController: NSObject, NSWindowDelegate {
    private static var open: [GIFPreviewController] = []
    private var window: NSWindow?
    private let url: URL
    private let lease: TemporaryMediaLease

    private init(url: URL, lease: TemporaryMediaLease) {
        self.url = url
        self.lease = lease
    }

    static func show(prepared: PreparedVideoSource, owner: AnyObject) -> Bool {
        guard let image = NSImage(contentsOf: prepared.snapshot.mediaURL) else { return false }
        let controller = GIFPreviewController(url: prepared.snapshot.originalURL, lease: prepared.snapshot.lease)
        let size = image.size
        let scale = min(1, 900 / max(size.width, 1), 700 / max(size.height, 1))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(360, size.width * scale), height: max(240, size.height * scale)),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = prepared.snapshot.originalURL.lastPathComponent
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        let view = NSImageView(image: image)
        view.animates = true
        view.imageScaling = .scaleProportionallyUpOrDown
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window = window
        open.append(controller)
        _ = owner
        return true
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
        (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
    }
}
