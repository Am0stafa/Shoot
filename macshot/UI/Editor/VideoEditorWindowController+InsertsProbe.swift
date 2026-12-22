#if VIDEO_EDITOR_PROBE
import AppKit

// Commands of scripts/probe-video-editor.sh for inserts and dropped files.
extension VideoEditorWindowController {
    /// insert <what> [value]: changes the selected insert.
    /// insert blocks: where each one is on the timeline, for `click` and `drag`.
    /// drop timeline|preview <seconds>|<x>,<y> <path>[|<path>…], or
    /// drop over timeline|preview … to leave the files hovering there.
    func probeInserts(_ command: String, _ args: [String]) -> String {
        command == "drop" ? probeDrop(args) : probeInsert(args)
    }

    private func probeInsert(_ args: [String]) -> String {
        if args.first == "blocks", let content = window?.contentView {
            let blocks = timeline.items.compactMap { item -> String? in
                guard case .insert = item.selection else { return nil }
                let rect = timeline.convert(timeline.itemRect(item), to: content)
                return String(format: "%@ x=%.0f y=%.0f w=%.0f h=%.0f", item.title, rect.minX, content.bounds.height - rect.maxY, rect.width, rect.height)
            }
            return "blocks \(blocks)"
        }
        guard case .insert(let id)? = editorDocument.selection,
              let index = editorDocument.project.inserts.firstIndex(where: { $0.id == id }) else { return "no insert selected" }
        let insert = editorDocument.project.inserts[index]
        let text = args.dropFirst().joined(separator: " "), number = Double(text) ?? 0
        func edit(_ change: @escaping (VideoInsertSegment) -> Void) {
            editorDocument.edit([.segments, .render, .timing]) { change($0.inserts[index]) }
        }
        switch args.first {
        case "at": playback.reveal(insert: id, offset: number)
        case "fit": edit { $0.fit = .fit }
        case "fill": edit { $0.fit = .fill }
        case "volume": edit { $0.volume = number }
        case "transition": edit { $0.transition = number }
        case "duration": edit { $0.setLength(number) }
        case "start": edit { $0.trimHead(to: number) }
        case "end": edit { $0.trimTail(to: number) }
        case "title": edit { $0.card.title = text.replacingOccurrences(of: "\\n", with: "\n") }
        case "subtitle": edit { $0.card.subtitle = text }
        case "colors":
            edit { insert in
                insert.card.usesProjectBackground = false
                insert.card.background = VideoRGBA(0.95, 0.93, 0.88)
                insert.card.textColor = VideoRGBA(0.1, 0.1, 0.12)
            }
        case "replace": importReplacement(URL(fileURLWithPath: text), forInsert: id)
        case "lose": editorDocument.projectMediaURL(insert.fileName).map { try? FileManager.default.removeItem(at: $0) }
            edit { _ in }
            inspector.rebuild()
        case "menu":
            let items = menu(for: .insert(id)).items.filter { !$0.isSeparatorItem }
            guard let item = items.first(where: { $0.title == text }) else { return "menu \(items.map(\.title))" }
            _ = item.target?.perform(item.action, with: item)
        case nil: break
        default: return "unknown change"
        }
        let now = editorDocument.project.inserts.map { i in
            String(format: "%@@%.2f+%.2f", VideoTimelineView.title(of: i), i.atTime, i.duration)
        }
        return "inserts \(now) playhead=\(playback.currentInsert.map { String(format: "%.2f inside", $0.offset) } ?? "on the recording") "
            + String(format: "output=%.2f of %.2f", playback.currentOutputTime, VideoRenderPlanner.outputDuration(project: editorDocument.project))
    }

    private func probeDrop(_ args: [String]) -> String {
        let stays = args.first == "over"
        let args = stays ? Array(args.dropFirst()) : args
        guard args.count > 2 else { return "drop where?" }
        let files = args[2...].joined(separator: " ").split(separator: "|").map { URL(fileURLWithPath: String($0)) }
        let target: NSView, place: NSPoint
        if args[0] == "timeline" {
            target = timeline
            place = timeline.convert(NSPoint(x: timeline.x(for: Double(args[1]) ?? 0), y: timeline.laneRect(.edits).midY), to: nil)
        } else {
            target = stage
            let point = args[1].split(separator: ",").compactMap { Double($0) }, canvas = stage.canvasRectInOverlay
            guard point.count == 2 else { return "drop preview <x>,<y>" }
            place = stage.overlay.convert(NSPoint(x: canvas.minX + point[0] * canvas.width, y: canvas.minY + point[1] * canvas.height), to: nil)
        }
        let drag = ProbeDrag(files, at: place)
        let accepted = target.draggingEntered(drag)
        if stays { return "over accepted=\(accepted.rawValue)" }
        let done = target.performDragOperation(drag)
        target.draggingEnded(drag)
        return "dropped \(files.count) files accepted=\(accepted.rawValue) done=\(done)"
    }
}

/// Files under the pointer, as Finder hands them over.
private final class ProbeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingLocation: NSPoint
    init(_ files: [URL], at place: NSPoint) {
        draggingLocation = place
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(files as [NSURL])
    }
    deinit { draggingPasteboard.releaseGlobally() }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#endif
