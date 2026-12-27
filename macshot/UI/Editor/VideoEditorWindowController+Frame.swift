import AppKit
import AVFoundation
import UniformTypeIdentifiers

extension VideoEditorExporter {
    /// The playhead can stand in a part the trim leaves out. The export has no
    /// such moment, so that is a frame of the whole take.
    private func isKept(_ time: Double, in trim: ClosedRange<Double>) -> Bool {
        let slack = document.frameDuration.seconds / 2
        return time > trim.lowerBound - slack && time < trim.upperBound + slack
    }

    /// The part of the recording that the frame where `playback` stands is taken from.
    func shown(under playback: VideoEditorPlayback) -> ClosedRange<Double> {
        isKept(playback.currentCompositionTime, in: playback.editRange) ? document.project.kept : 0...document.duration
    }

    /// The frame an export shows where `playback` stands, full size, once its
    /// covers are finished.
    func frameJob(under playback: VideoEditorPlayback, settings: VideoExportSettings) throws -> VideoAfterCovers<VideoFrameGrab.Request> {
        try frameJob(at: playback.currentCompositionTime, trim: playback.editRange, settings: settings)
    }

    /// The frame of an edit that has nothing to wait for.
    func frameRequest(under playback: VideoEditorPlayback, settings: VideoExportSettings) throws -> VideoFrameGrab.Request {
        try frameJob(under: playback, settings: settings).now()
    }
    func frameRequest(at time: Double, trim: ClosedRange<Double>, settings: VideoExportSettings) throws -> VideoFrameGrab.Request {
        try frameJob(at: time, trim: trim, settings: settings).now()
    }

    /// The frame an export shows at `time`, full size.
    /// - Parameters:
    ///   - time: Seconds on the clock of the preview, which plays the whole
    ///     take. Unlike a time in the recording, it tells the start of a
    ///     freeze from its end.
    ///   - trim: When the edit starts and ends on that clock.
    func frameJob(at time: Double, trim: ClosedRange<Double>, settings: VideoExportSettings) throws -> VideoAfterCovers<VideoFrameGrab.Request> {
        var options = VideoRenderPlanner.Options()
        // No encoder, so no limit but memory.
        options.maxDimension = 8192
        options.exactPointer = true
        options.transparentBackground = settings.format.keepsTransparency && settings.transparentBackground
        let frameDuration = document.frameDuration
        let isKept = self.isKept(time, in: trim), density = max(1, document.pixelsPerPoint), duration = document.duration
        return try VideoAfterCovers(document, showing: isKept ? nil : 0...duration) { project in
            let range = isKept ? project.trimStart...project.trimEnd : 0...duration
            let prepared = try self.prepare(options, project: project, includeAudio: false, frameDuration: frameDuration, range: range)
            let canvas = prepared.composition.renderSize
            return VideoFrameGrab.Request(
                asset: prepared.processed.composition,
                videoTracks: [prepared.processed.videoTrack] + Self.additionalVideoTracks(prepared.processed),
                composition: prepared.composition,
                time: VideoFrameGrab.frameTime(at: isKept ? time - trim.lowerBound : time, frameDuration: frameDuration,
                                               duration: prepared.processed.duration),
                pointSize: CGSize(width: canvas.width / density, height: canvas.height / density),
                isTransparent: options.transparentBackground, sourceLease: self.document.source.lease)
        }
    }
}

// What a drawing is drawn over where the webcam fills the picture.
extension VideoEditorExporter {
    /// The webcam at `time` of the recording, over the whole picture, with
    /// nothing on it but what hides something. A drawing that starts there lies on it
    /// (`VideoSceneSnapshot.liesOnWebcam`), in the recording's place on the
    /// canvas, so that place is what this shows.
    func webcamPicture(at time: Double, reopening drawing: UUID? = nil) async throws -> CGImage {
        // The same canvas and webcam on the recording's own clock, in a layout
        // that is never on its way.
        let project = VideoProject(sourceDuration: document.duration, look: document.project.look)
        project.crop = document.project.crop
        project.look.keystrokes.show = false
        project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: document.duration, layout: .fullScreen, transition: 0)]
        var options = VideoRenderPlanner.Options()
        options.exactPointer = true
        return try await picture(of: project, options: options, at: time, reopening: drawing)
    }
}

// One frame as a picture: save it, copy it, or annotate it.
extension VideoEditorWindowController {
    @objc func showFrameMenu(_ sender: NSView) {
        // The frame in view now, not the one playing when an item is picked.
        playback.pause()
        let menu = NSMenu()
        for (title, symbol, action) in [
            (L("Save Frame…"), "square.and.arrow.down", #selector(saveFrameAction)),
            (L("Copy Frame"), "doc.on.doc", #selector(copyFrameAction)),
            (L("Open Frame in Image Editor"), "pencil.and.outline", #selector(openFrameAction)),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = VideoEditorStyle.symbol(symbol, size: 12)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// Renders the frame under the playhead and hands it to `use`. That is a
    /// job of the app's: it ends even if the editor closes or the app is
    /// asked to quit meanwhile.
    /// - Parameter failure: What the message about an error starts with.
    private func grabFrame(_ title: String, failure: String,
                           use: @escaping @MainActor (CGImage, CGSize, VideoExportReporter) async throws -> Void) {
        let reporter = VideoExportReporter(owner: self)
        do {
            let frame = try exporter.frameJob(under: playback, settings: exportSettings)
            let job = MediaExportCoordinator.shared.start(title: title, status: frame.status ?? L("Exporting..."), operation: { _, report in
                let request = try await frame.make { report($0) }
                try await use(try await VideoFrameGrab.image(request), request.pointSize, reporter)
            }, completion: { result in
                guard case .failure(let error) = result, !(error is CancellationError) else { return }
                reporter.failed(failure + ": " + error.localizedDescription)
            })
            // Its Cancel is the only way to stop waiting.
            if frame.status != nil { MediaExportProgressController.show(for: job, above: window) }
        } catch {
            reporter.failed(failure + ": " + error.localizedDescription)
        }
    }

    @objc func saveFrameAction() {
        guard let window else { return }
        playback.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        // Finder shows a colon as a slash.
        let time = VideoTransportBar.format(playback.currentOutputTime).replacingOccurrences(of: ":", with: ".")
        let name = suggestedName
        panel.nameFieldStringValue = FilenameSanitizer.sanitize(name + " " + time) + ".png"
        panel.directoryURL = SaveDirectoryAccess.directoryHint()
        panel.canCreateDirectories = true
        let questions = editorDocument.unfinishedCovers.questions
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard self.hasNothingToLookAt(questions, in: self.exporter.shown(under: self.playback), failure: L("Save failed")) else { return }
            self.grabFrame(url.lastPathComponent, failure: L("Save failed")) { image, pointSize, reporter in
                try await MediaExportIO.perform {
                    guard let data = VideoFrameGrab.png(image, pointSize: pointSize) else { throw CocoaError(.fileWriteUnknown) }
                    let save = try AtomicMediaSave(destinationURL: url)
                    try data.write(to: save.stagingURL)
                    try save.commit()
                }
                reporter.succeeded(String(format: L("Saved to %@"), url.lastPathComponent), revealing: url)
            }
        }
    }

    @objc func copyFrameAction() {
        playback.pause()
        let clipboard = ClipboardMoment()
        grabFrame(L("Copy Frame"), failure: L("Export failed")) { image, pointSize, reporter in
            let flavors = try await MediaExportIO.perform { try VideoFrameGrab.clipboardFlavors(image, pointSize: pointSize) }
            // Whatever was copied meanwhile is newer.
            guard clipboard.isCurrent else {
                reporter.failed(L("Not copied: the clipboard changed during the export."))
                return
            }
            ImageEncoder.writeImagePasteboard(.general, representations: flavors)
            reporter.succeeded(L("Copied to clipboard!"))
        }
    }

    @objc func openFrameAction() {
        playback.pause()
        // As it is now, like the frame: a cover that goes while this is made is still in it.
        let isFaintlyCovered = editorDocument?.project.hasFaintCovers ?? true
        grabFrame(L("Open Frame in Image Editor"), failure: L("Export failed")) { image, pointSize, _ in
            DetachedEditorWindowController.open(image: NSImage(cgImage: image, size: pointSize), fromCapture: true,
                                                isFaintlyCovered: isFaintlyCovered)
        }
    }
}
