#if VIDEO_EDITOR_PROBE
import AppKit

/// Commands of `scripts/probe-video-editor.sh` for captions.
extension VideoEditorWindowController {
    func probeCaptions(_ args: [String]) -> String {
        let doc = editorDocument!, rest = args.dropFirst().joined(separator: " "), list = inspector.captionList
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) } }
        switch args.first {
        case "generate": generateCaptions()
        case "cancel": cancelCaptions()
        case "language": doc.transcription.language = rest.isEmpty ? nil : Locale(identifier: rest)
        case "audio":
            // captions audio all|microphone|system
            guard let audio = CaptionTranscription.Audio(rawValue: rest) else { return "unknown" }
            doc.transcription.audio = audio
        case "add":
            // captions add <start> <end> <text…>: its words share the time evenly.
            let text = args.dropFirst(3).joined(separator: " "), start = CaptionMoment(source: number(1)), end = CaptionMoment(source: number(2))
            let words = CaptionWords.even(CaptionWords.ranges(in: text), from: start, to: end)
            doc.edit([.render, .segments]) { $0.captions.append(VideoCaptionSegment(startTime: number(1), endTime: number(2), text: text, words: words)) }
            inspector.rebuildInPlace()
        case "style":
            guard let preset = VideoCaptionPreset(rawValue: rest) else { return "one of \(VideoCaptionPreset.allCases.map(\.rawValue))" }
            doc.edit([.render]) { $0.look.captions = preset.style }
        case "place":
            // captions place <VideoOverlayPosition> [offset]
            doc.edit([.render]) {
                if let position = args.dropFirst().first.flatMap(VideoOverlayPosition.init(rawValue:)) { $0.look.captions.position = position }
                $0.look.captions.offset = number(2)
            }
        case "import": importSubtitles(from: URL(fileURLWithPath: rest), timedForRecording: false)
        case "write":
            // captions write srt|vtt|text <path>
            guard args.count > 2, let format = SubtitleFormat(rawValue: args[1]) else { return "one of \(SubtitleFormat.allCases.map(\.rawValue))" }
            do { try exporter.subtitles(as: format).write(toFile: args.dropFirst(2).joined(separator: " "), atomically: true, encoding: .utf8) } catch { return "\(error)" }
        case "press":
            // A button of the panel, by what is written on it or its tooltip.
            let buttons = views(NSButton.self, in: inspector).filter { !$0.isHiddenOrHasHiddenAncestor }
            guard let button = buttons.first(where: { $0.title == rest || $0.toolTip == rest }) else { return "one of \(buttons.map { $0.toolTip ?? $0.title })" }
            button.performClick(nil)
        case "type":
            // captions type <placeholder>=<text>: into that field of the panel.
            let parts = rest.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, let field = views(NSTextField.self, in: list).first(where: { $0.placeholderString == parts[0] }) else {
                return "one of \(views(NSTextField.self, in: list).compactMap(\.placeholderString))"
            }
            window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return "no editor" }
            editor.insertText(parts[1], replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        case "list":
            return doc.project.captions.map { String(format: "%.2f-%.2f %@", $0.startTime, $0.endTime, $0.text.replacingOccurrences(of: "\n", with: "/")) }.joined(separator: " | ")
        case "state": break
        default: return "unknown"
        }
        let transcription = doc.transcription
        let progress = transcription.progress.map { "\($0.stage) \(Int($0.share * 100)) % with \($0.captions.count) captions" } ?? "none"
        return "captions \(doc.project.captions.count) running: \(progress) engine: \(transcription.engine.map { "\($0.kind) \($0.locale.identifier) needs a model: \($0.needsModel)" } ?? "unknown") "
            + "status: \(topBar.statusLabel.stringValue)"
    }
}
#endif
