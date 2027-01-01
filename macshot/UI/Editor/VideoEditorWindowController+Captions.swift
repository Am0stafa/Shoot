import AppKit
import UniformTypeIdentifiers

/// Captions: from speech, from and to files, and going to one.
extension VideoEditorWindowController {

    // MARK: Transcribing

    /// Makes captions of what is said, and shows them as they come.
    func generateCaptions() {
        captionTask?.cancel()
        showStatus(L("Transcribing…"), persist: true)
        // It outlives the window until the recognizer has stopped.
        let document: VideoEditorDocument = editorDocument
        captionTask = Task { [weak self] in
            do {
                let count = try await document.transcription.generate()
                guard let self, !Task.isCancelled else { return }
                guard count > 0 else { return self.showStatus(L("No speech was recognized"), isError: true) }
                self.showStatus(String(format: L("Added %d captions"), count))
            } catch {
                // A cancelled recognition can fail with Speech's own error.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.showStatus(error.localizedDescription, isError: true)
            }
        }
    }

    /// Stops making captions and leaves everything as it was.
    func cancelCaptions() {
        captionTask?.cancel()
        captionTask = nil
        showStatus("")
    }

    // MARK: Import

    /// Lets the user pick a subtitle file, whose captions replace the ones
    /// there are.
    func importSubtitles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [SubtitleFormat.srt, .vtt].compactMap(\.contentType)
        panel.message = L("Choose a SubRip (.srt) or WebVTT (.vtt) file.")
        // Once the edit changes the timing, a file can be meant for either.
        let choice = Self.changesTiming(editorDocument.project) ? SubtitleClockChoice() : nil
        panel.accessoryView = choice
        panel.isAccessoryViewDisclosed = choice != nil
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.importSubtitles(from: url, timedForRecording: choice?.isRecording ?? true)
        }
    }

    /// - Parameter timedForRecording: The file's times count in the recording as
    ///   it was made, not in the edited video.
    func importSubtitles(from url: URL, timedForRecording: Bool) {
        captionTask?.cancel()
        captionTask = Task { [weak self] in
            do {
                let cues = try await Task.detached(priority: .userInitiated) { try CaptionImport.read(url) }.value
                guard !Task.isCancelled else { return }
                self?.useCues(cues, timedForRecording: timedForRecording)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showStatus(error.localizedDescription, isError: true)
            }
        }
    }

    private func useCues(_ cues: [CaptionCue], timedForRecording: Bool) {
        let imported = Self.captions(from: cues, timedForRecording: timedForRecording, in: editorDocument.project)
        guard !imported.captions.isEmpty else {
            showStatus(L("None of these subtitles is within this video."), isError: true)
            return
        }
        editorDocument.meanwhile {
            editorDocument.edit([.render, .segments]) { $0.captions = imported.captions; $0.look.captions.show = true }
        }
        // The list of them is at the top.
        inspector.rebuildFromTop()
        var message = String(format: L("Added %d captions"), imported.captions.count)
        if imported.hidden > 0 {
            message += " · " + String(format: L("Left out %d that this edit never shows"), imported.hidden)
        }
        showStatus(message)
    }

    /// A file's cues as captions of the recording, and how many of them the
    /// video never shows.
    static func captions(from cues: [CaptionCue], timedForRecording: Bool,
                         in project: VideoProject) -> (captions: [VideoCaptionSegment], hidden: Int) {
        let captions = CaptionImport.captions(from: cues)
        guard timedForRecording else {
            return VideoOutputClock.recorded(captions, in: VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd))
        }
        let within = captions.filter { $0.startTime < project.sourceDuration - 0.05 }.map { caption -> VideoCaptionSegment in
            var caption = caption
            caption.endTime = min(caption.endTime, project.sourceDuration)
            return caption
        }
        return (within, captions.count - within.count)
    }

    /// Whether moments of the finished video lie elsewhere in the recording. A
    /// trimmed end alone leaves every moment where it is.
    static func changesTiming(_ project: VideoProject) -> Bool {
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        return pieces.count != 1 || pieces[0].kind != .normal || pieces[0].srcStart > 0.001
    }

    // MARK: Export

    func exportSubtitles(as format: SubtitleFormat) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType ?? .plainText]
        panel.nameFieldStringValue = suggestedName + "." + format.fileExtension
        panel.directoryURL = SaveDirectoryAccess.recordingDirectoryHint()
        let text = exporter.subtitles(as: format)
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

    // MARK: Picking one

    /// The moment of the recording in the picture, as captions count them.
    var captionMoment: CaptionMoment {
        CaptionClock(entries: editorDocument.sounds.clock.timeMap).moment(at: playback.currentCompositionTime, .start)
    }

    /// Goes to a caption: to where it is all there, or, when the edit leaves it
    /// out, to where it was.
    func show(_ caption: VideoCaptionSegment) {
        let clock = editorDocument.sounds.clock
        guard let time = CaptionClock(entries: clock.timeMap).visibleTime(of: caption, within: clock.edit) else {
            return seekAndReveal(caption.startTime)
        }
        playback.seek(toComposition: time)
        timeline.followPlayhead(time: playback.currentSourceTime)
    }
}

extension SubtitleFormat {
    var contentType: UTType? { self == .text ? .plainText : UTType(filenameExtension: fileExtension) }

    /// What it is called in the menu.
    var title: String {
        switch self {
        case .srt: return L("SubRip (.srt)…")
        case .vtt: return L("WebVTT (.vtt)…")
        case .text: return L("Plain text (.txt)…")
        }
    }
}

/// Which video a subtitle file's times belong to.
private final class SubtitleClockChoice: NSView {
    private let popup = NSPopUpButton()

    var isRecording: Bool { popup.indexOfSelectedItem == 1 }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 48))
        let label = NSTextField(labelWithString: L("Timed for"))
        popup.addItems(withTitles: [L("Edited video"), L("Original recording")])
        popup.setAccessibilityLabel(label.stringValue)
        let row = NSStackView(views: [label, popup])
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: centerXAnchor), row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
