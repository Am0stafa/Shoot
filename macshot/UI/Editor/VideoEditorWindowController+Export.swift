import AVFoundation
import AppKit
import UniformTypeIdentifiers

// Saving, copying and uploading. Every output renders from an immutable copy
// of the project through `VideoEditorExporter`, publishes atomically, and
// runs as a `MediaExportCoordinator` job that outlives the window.
extension VideoEditorWindowController: VideoExportPanelOwner {

    // MARK: Export panel

    @objc func showExportPanel(_ sender: NSView) {
        let panel = VideoExportPanel(settings: exportSettings, owner: self)
        PopoverHelper.show(panel, size: panel.frame.size, relativeTo: sender.bounds, of: sender, preferredEdge: .minY,
                           appearance: panel.appearance)
    }

    func makeCanvasVertical() {
        editorDocument.edit([.render]) { $0.look.frame.aspect = .vertical9x16 }
        editorDocument.rememberLook()
        stage.needsLayout = true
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
        let ext = exportSettings.format.fileExtension
        let base = suggestedName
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
        let format = exportSettings.format
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = suggestedName + "." + format.fileExtension
        panel.directoryURL = SaveDirectoryAccess.recordingDirectoryHint()
        panel.canCreateDirectories = true
        let questions = format.hasPicture ? editorDocument.unfinishedCovers.questions : []
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, !self.isExporting, response == .OK, let url = panel.url,
                  self.hasNothingToLookAt(questions, in: self.editorDocument.project.kept, failure: L("Export failed")) else { return }
            self.export(to: url, directory: nil)
        }
    }

    /// A search for private text can end while a panel is open. Then nobody has seen what it found,
    /// and the message about it would only give way to the one about the export.
    func hasNothingToLookAt(_ questions: [VideoUnfinishedCovers.Work], in shown: ClosedRange<Double>, failure: String) -> Bool {
        do {
            try VideoUnfinishedCovers.check(questions, for: editorDocument.project, showing: shown)
            return true
        } catch {
            showStatus(failure + ": " + error.localizedDescription, isError: true)
            return false
        }
    }

    private func export(to destination: URL, directory: URL?) {
        let directoryLease = SaveDirectoryLease(alreadyAccessing: directory)
        let revision = editorDocument.revision
        let snapshot = editorDocument.source
        // Completions hold only these values and a weak editor: closing the
        // window mid-export must not discard the result.
        let reporter = VideoExportReporter(owner: self)
        do {
            try write(exportSettings, to: destination, copyStatus: L("Saving...")) { [directoryLease] result in
                defer { withExtendedLifetime(directoryLease) {} }
                reporter.finishSave(result, destination: destination, revision: revision, snapshot: snapshot)
            }
        } catch {
            showStatus(L("Export failed") + ": " + error.localizedDescription, isError: true)
        }
    }

    /// Writes the edited video to `destination` and publishes it there in one
    /// step. Everything is read from the editor now: the job itself runs
    /// without it.
    /// - Parameter copyStatus: What it says when the source is copied as is.
    private func write(_ settings: VideoExportSettings, to destination: URL, copyStatus: String,
                       completion: @escaping @MainActor (Result<Void, Error>) -> Void) throws {
        let title = destination.lastPathComponent
        let stuck = L("Got stuck, exporting again...")
        if settings.format == .gif {
            let gif = try exporter.gifJob(settings, outputURL: destination), rendering = L("Processing GIF…")
            startExport(status: gif.status ?? rendering, title: title, frames: gif.ready?.checkPlan.frames, operation: { cancellation, report in
                let request = try await gif.make { report($0) }
                if gif.status != nil { report.restart(status: rendering, frames: request.checkPlan.frames) }
                try await GIFExporter.export(request, cancellation: cancellation, progress: { report($0) }, onRestart: {
                    report.restart(status: stuck, frames: request.checkPlan.frames)
                })
            }, completion: completion)
            return
        }
        let sourceURL = editorDocument.source.mediaURL
        let sourceLease = editorDocument.source.lease
        let job: VideoExportJob? = exporter.copiesSource(settings) ? nil : try exporter.mp4Job(settings, outputURL: destination)
        // A box may still be following what it hides, music may have to learn where
        // someone speaks. The preview starts without, a file waits.
        let status = job.map { $0.waitsFor ?? L("Exporting...") } ?? copyStatus
        startExport(status: status, title: title, frames: job?.frames, operation: { cancellation, report in
            let save = try await MediaExportIO.perform { () throws -> AtomicMediaSave in
                try cancellation.check()
                return try AtomicMediaSave(destinationURL: destination)
            }
            if let job {
                try await job.export(to: save.stagingURL, progress: { report($0) }, onWait: { status in
                    report.restart(status: status, frames: nil)
                }, onStart: { frames in
                    report.restart(status: L("Exporting..."), frames: frames)
                }, onRetry: { frames in
                    report.restart(status: L("Too large, exporting again..."), frames: frames)
                }, onRestart: { frames in
                    report.restart(status: stuck, frames: frames)
                })
            } else {
                try await MediaExportIO.perform {
                    try save.copySource(sourceURL, checkCancellation: { try cancellation.check() }, progress: { report($0) })
                }
            }
            try await MediaExportIO.perform {
                try save.commit(beforePublish: { try cancellation.beginPublication() })
            }
        }, completion: { [sourceLease] result in
            defer { withExtendedLifetime(sourceLease) {} }
            completion(result)
        })
    }

    @objc func revealAction() {
        PopoverHelper.dismiss()
        guard let url = savedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The file that was saved last, while it is still what an export would
    /// write.
    private var currentFile: URL? {
        guard savedRevision == editorDocument.revision, !editorDocument.unfinishedCovers.areMissing(in: editorDocument.project) else { return nil }
        return savedURL
    }

    // MARK: Copy

    @objc func copyAction() {
        PopoverHelper.dismiss()
        guard !isExporting else { return }
        let settings = exportSettings
        let reporter = VideoExportReporter(owner: self)
        if let savedURL = currentFile, savedURL.pathExtension.lowercased() == settings.format.fileExtension {
            VideoExportClipboard.copy(savedURL, type: settings.format.contentType)
            reporter.succeeded(L("Copied to clipboard!"))
            return
        }
        // The render can take minutes and outlive the editor: whatever the
        // user copies meanwhile is newer than this request and stays.
        let clipboard = ClipboardMoment()
        renderTemporary(settings, reporter: reporter) { url, folder in
            guard VideoExportClipboard.copy(url, type: settings.format.contentType, ifUnchangedSince: clipboard) else {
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
        let base = suggestedName
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-share/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(FilenameSanitizer.sanitize(base) + "." + settings.format.fileExtension)
        do {
            try write(settings, to: output, copyStatus: L("Exporting...")) { result in
                reporter.finishTemporary(result, folder: folder) { then(output, folder) }
            }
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
        if let savedURL = currentFile {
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
    /// - Parameter frames: Frames the file gets, nil when nothing counts them.
    func startExport(status: String, title: String, frames: Int?,
                     operation: @escaping @MainActor (MediaExportCancellation, MediaExportReport) async throws -> Void,
                     completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard !isExporting else { completion(.failure(CancellationError())); return }
        isExporting = true
        topBar.copyButton.isEnabled = false
        showStatus(status, persist: true)
        let job = MediaExportCoordinator.shared.start(title: title, status: status, frames: frames, operation: operation,
                                                      completion: { [weak self] result in
            if let self {
                self.isExporting = false
                self.activeExportJob = nil
                self.topBar.copyButton.isEnabled = true
                if case .failure(let error) = result, error is CancellationError { self.showStatus(L("Cancelled")) }
            }
            completion(result)
        })
        activeExportJob = job
        job.observe { [weak self, weak job] in
            guard let self, let job, !job.isFinished else { return }
            self.showStatus([job.statusText, job.timeLeftText].compactMap { $0 }.joined(separator: "  ·  "), persist: true)
        }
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
