import AppKit
import AVFoundation
import UniformTypeIdentifiers

extension VideoEditorExporter {
    /// The frame an export shows where `playback` stands, full size.
    func frameRequest(under playback: VideoEditorPlayback, settings: VideoExportSettings) throws -> VideoFrameGrab.Request {
        let start = playback.compositionTime(forSource: document.project.trimStart)
        let end = playback.compositionTime(forSource: document.project.trimEnd)
        return try frameRequest(at: playback.shownCompositionTime, trim: start...max(start, end), settings: settings)
    }

    /// The frame an export shows at `time`, full size.
    /// - Parameters:
    ///   - time: Seconds on the clock of the preview, which plays the whole
    ///     take. Unlike a time in the recording, it tells the start of a
    ///     freeze from its end.
    ///   - trim: When the kept part starts and ends on that clock.
    func frameRequest(at time: Double, trim: ClosedRange<Double>, settings: VideoExportSettings) throws -> VideoFrameGrab.Request {
        var options = VideoRenderPlanner.Options()
        // No encoder, so no limit but memory.
        options.maxDimension = 8192
        options.exactPointer = true
        options.transparentBackground = settings.format.keepsTransparency && settings.transparentBackground
        let frameDuration = document.frameDuration
        // The playhead can stand in a part the trim leaves out. The export
        // has no such moment, so that is a frame of the whole take.
        let slack = frameDuration.seconds / 2
        let isKept = time > trim.lowerBound - slack && time < trim.upperBound + slack
        let range = isKept ? document.project.trimStart...document.project.trimEnd : 0...document.duration
        let prepared = try prepare(options, includeAudio: false, frameDuration: frameDuration, range: range)
        let canvas = prepared.composition.renderSize, density = max(1, document.pixelsPerPoint)
        return VideoFrameGrab.Request(
            asset: prepared.processed.composition,
            videoTracks: [prepared.processed.videoTrack] + Self.additionalVideoTracks(prepared.processed),
            composition: prepared.composition,
            time: VideoFrameGrab.frameTime(at: isKept ? time - trim.lowerBound : time, frameDuration: frameDuration,
                                           duration: prepared.processed.duration),
            pointSize: CGSize(width: canvas.width / density, height: canvas.height / density),
            isTransparent: options.transparentBackground, sourceLease: document.source.lease)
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
            let request = try exporter.frameRequest(under: playback, settings: exportSettings)
            MediaExportCoordinator.shared.start(title: title, status: L("Exporting..."), operation: { _, _ in
                try await use(try await VideoFrameGrab.image(request), request.pointSize, reporter)
            }, completion: { result in
                if case .failure(let error) = result { reporter.failed(failure + ": " + error.localizedDescription) }
            })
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
        let time = VideoTransportBar.format(playback.outputTime(forSource: playback.currentSourceTime)).replacingOccurrences(of: ":", with: ".")
        let name = editorDocument.source.originalURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = FilenameSanitizer.sanitize(name + " " + time) + ".png"
        panel.directoryURL = SaveDirectoryAccess.directoryHint()
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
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
        let clipboard = NSPasteboard.general.changeCount
        grabFrame(L("Copy Frame"), failure: L("Export failed")) { image, pointSize, reporter in
            let flavors = try await MediaExportIO.perform { try VideoFrameGrab.clipboardFlavors(image, pointSize: pointSize) }
            // Whatever was copied meanwhile is newer.
            guard NSPasteboard.general.changeCount == clipboard else {
                reporter.failed(L("Not copied: the clipboard changed during the export."))
                return
            }
            ImageEncoder.writeImagePasteboard(.general, representations: flavors)
            reporter.succeeded(L("Copied to clipboard!"))
        }
    }

    @objc func openFrameAction() {
        playback.pause()
        grabFrame(L("Open Frame in Image Editor"), failure: L("Export failed")) { image, pointSize, _ in
            DetachedEditorWindowController.open(image: NSImage(cgImage: image, size: pointSize), fromCapture: true)
        }
    }
}
