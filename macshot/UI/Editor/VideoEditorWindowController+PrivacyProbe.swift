#if VIDEO_EDITOR_PROBE
import AppKit
import Vision

/// Commands of `scripts/probe-video-editor.sh` for finding private text.
extension VideoEditorWindowController {
    /// - Returns: nil for a command that isn't one of these.
    func probePrivacy(_ command: String, _ args: [String]) -> String? {
        guard command == "privacy" else { return nil }
        let search = editorDocument.privacySearch, entries = search.results?.entries ?? [], index = args.count > 1 ? Int(args[1]) ?? 0 : 0
        switch args.first {
        case "find":
            // The service that reads text isn't part of the probe.
            search.readText = { picture, _, completion in
                _ = VisionOCR.startTextRecognition(cgImage: picture.image, recognitionLevel: .accurate) { result in
                    completion(result.map { OCRReading(lines: $0, isAccurate: true) })
                }
            }
            findPrivateInformationAction()
        case "rough":
            // As if only the model answered that misses small text.
            search.readText = { _, _, completion in completion(.success(OCRReading(lines: [], isAccurate: false))) }
            search.clear()
            findPrivateInformationAction()
        case "cancel": search.cancel()
        case "clear": search.clear()
        case "hide": search.hide()
        case "remove": search.removeCovers()
        case "style": search.style = args.last.flatMap(VideoCensorSegment.Style.init) ?? .solid; inspector.rebuildInPlace()
        case "choose" where index < entries.count:
            search.choose(args.last == "on", [entries[index].id])
            inspector.refreshLiveValues()
        case "go" where index < entries.count: showFinding(entries[index].finding)
        case "unread": showUnreadPlace()
        case "state": break
        default: return "unknown command"
        }
        // Never what was read.
        let found = (search.results?.entries ?? []).map { entry in
            "\(entry.finding.kind.rawValue)" + entry.finding.covers.map { String(format: " %.2f-%.2f(%d)", $0.span.lowerBound, $0.span.upperBound, $0.path.keys.count) }.joined()
        }
        return "privacy searching=\(search.isSearching) \(Int(search.progress.share * 100))% found=\(found) hidden=\(search.hidden.count) "
            + "unread=\((search.results?.unread ?? []).map { String(format: "%.2f-%.2f", $0.lowerBound, $0.upperBound) }) covers=\(search.covers().count) "
            + "status=\(topBar.statusLabel.stringValue)"
    }
}
#endif
