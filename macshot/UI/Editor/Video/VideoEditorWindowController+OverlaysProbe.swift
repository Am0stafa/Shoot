#if VIDEO_EDITOR_PROBE
import AppKit

/// Commands of scripts/probe-video-editor.sh for drawings, overlays and the
/// files behind them.
extension VideoEditorWindowController {

    /// - Returns: nil for a command that isn't one of these.
    func probeOverlays(_ command: String, _ args: [String]) -> String? {
        let doc = editorDocument!
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        switch command {
        case "trim":
            doc.edit([.timing, .segments, .render]) { $0.trimStart = number(0); $0.trimEnd = number(1) }
        case "drawing":
            // drawing <seconds> <box|spotlight|arrow|loupe> [x y width height]: what Done adds,
            // without the Annotate window, which would take the focus. A loupe magnifies the
            // middle of that place, with its lens in the lower right corner.
            let canvas = VideoAnnotationSegment.canvasSize(forContent: doc.contentSize)
            let place = args.count > 5 ? CGRect(x: number(2), y: number(3), width: number(4), height: number(5)) : CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3)
            if args.count > 1, args[1] == "loupe" {
                addLoupe(over: CGPoint(x: place.midX * canvas.width, y: (1 - place.midY) * canvas.height), canvasSize: canvas, at: number(0))
                break
            }
            let kinds: [String: (tool: AnnotationTool, color: NSColor)] = ["box": (.filledRectangle, .black), "spotlight": (.highlight, .black),
                                                                          "arrow": (.arrow, .systemRed)]
            guard args.count > 1, let kind = kinds[args[1]] else { return "no such drawing" }
            let drawing = Annotation(tool: kind.tool, startPoint: NSPoint(x: place.minX * canvas.width, y: (1 - place.maxY) * canvas.height),
                                     endPoint: NSPoint(x: place.maxX * canvas.width, y: (1 - place.minY) * canvas.height), color: kind.color, strokeWidth: 4)
            appendAnnotationSegment([drawing], canvasSize: canvas, at: number(0))
        case "select-drawing":
            guard doc.project.annotations.indices.contains(Int(number(0))) else { return "nothing to select" }
            doc.select(.annotation(doc.project.annotations[Int(number(0))].id))
        case "overlays":
            return "overlays " + doc.project.overlays.map { overlay in
                String(format: "%@ x=%.4f y=%.4f w=%.4f h=%.4f at %.2f for %.2f keys %@", overlay.displayName, overlay.rect.minX, overlay.rect.minY,
                       overlay.rect.width, overlay.rect.height, overlay.startTime, overlay.duration,
                       overlay.keyframes.map { String(format: "%.2f:%.3f", $0.time, $0.value.offset.x) }.joined(separator: ","))
            }.joined(separator: " | ")
        case "drawings":
            return "drawings " + doc.project.annotations.map { String(format: "%.2f-%.2f whole at %.2f", $0.startTime, $0.endTime, $0.holdTime) }.joined(separator: " | ")
                + String(format: " playhead=%.2f", playback.currentSourceTime)
        case "files":
            let names = doc.projectDirectory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
            return "files \(names.sorted().joined(separator: " ")) status=\(topBar.statusLabel.stringValue)"
        default: return nil
        }
        return "ok \(command) \(args.joined(separator: " "))"
    }

    private func addLoupe(over spot: CGPoint, canvasSize canvas: CGSize, at time: Double) {
        let size: CGFloat = 200, corner = NSPoint(x: canvas.width - size - 10, y: 10)
        let loupe = Annotation(tool: .loupe, startPoint: corner, endPoint: NSPoint(x: corner.x + size, y: corner.y + size), color: .black, strokeWidth: size)
        loupe.loupeMagnification = 2
        loupe.loupeSourceRect = NSRect(x: spot.x - size / 4, y: spot.y - size / 4, width: size / 2, height: size / 2)
        Task {
            guard let frame = try? await exporter.recordingPicture(at: time) else { return print("no picture for the loupe") }
            loupe.sourceImage = NSImage(cgImage: frame, size: canvas)
            loupe.sourceImageBounds = NSRect(origin: .zero, size: canvas)
            loupe.bakedBlurNSImage = loupe.loupePicture(pixelsPerPoint: CGFloat(frame.width) / canvas.width)
            appendAnnotationSegment([loupe], canvasSize: canvas, at: time)
        }
    }
}
#endif
