#if VIDEO_EDITOR_PROBE
import AppKit
import AVFoundation

/// Commands of `scripts/probe-video-editor.sh` for a recording that fills the
/// canvas.
extension VideoEditorWindowController {
    /// The choice beside the canvas's shape.
    private var probeFillPopup: VideoFillPopup? {
        func find(in view: NSView) -> VideoFillPopup? { (view as? VideoFillPopup) ?? view.subviews.lazy.compactMap(find).first }
        return window?.contentView.flatMap(find)
    }

    /// - Returns: nil for a command that isn't one of these.
    func probeFill(_ command: String, _ args: [String]) -> String? {
        let doc = editorDocument!
        func number(_ i: Int) -> Double? { i < args.count ? Double(args[i]) : nil }
        switch command {
        case "fill":
            // fill on | off | follow | still [x y]: the choice, and where the window stays.
            switch args.first {
            case "on", "off":
                guard let popup = probeFillPopup, !popup.isHidden else { return "no choice" }
                popup.selectItem(at: args[0] == "on" ? 1 : 0)
                popup.sendAction(popup.action, to: popup.target)
            case "follow": doc.edit([.render]) { $0.look.frame.followsPointer = true }
            case "still":
                doc.edit([.render]) { project in
                    project.look.frame.followsPointer = false
                    if let x = number(1) { project.look.frame.windowPosition = CGPoint(x: x, y: number(2) ?? 0.5) }
                }
            default: break
            }
            refreshChrome()
            let popup = probeFillPopup
            return "fill \(doc.fillState) popup=\(popup?.isHidden == false ? popup?.titleOfSelectedItem ?? "none" : "hidden")"
        case "fill-path":
            // fill-path [from to step]: the window's left and top edge, and the fastest it
            // moves between two frames, in shares of its width.
            guard let path = playback.planner.shownPath(options: playback.options) else { return "fill-path none" }
            let from = number(0) ?? 0, to = min(number(1) ?? doc.duration, doc.duration), step = max(1.0 / 60, number(2) ?? 1)
            let places = stride(from: from, through: to, by: step).map { t -> String in
                let origin = path.origin(at: t), pointer = doc.cursorTrackForExport(of: doc.project)?.position(at: t)
                let away = pointer.map { ($0.x * path.window.contentSize.width - origin.x) / path.window.size.width }
                return String(format: "%.2f:%.0f,%.0f(%@)", t, origin.x, origin.y, away.map { String(format: "%.2f", $0) } ?? "-")
            }
            var fastest = (step: 0.0, at: 0.0)
            for frame in Int(from * 60)..<max(Int(from * 60) + 1, Int(to * 60)) {
                let a = path.origin(at: Double(frame) / 60), b = path.origin(at: Double(frame + 1) / 60)
                let way = Double(hypot(a.x - b.x, a.y - b.y) / path.window.size.width)
                if way > fastest.step { fastest = (way, Double(frame) / 60) }
            }
            return String(format: "fill-path window=%.0fx%.0f magnification=%.2f fixed=%@ fastest=%.4f at %.2f ", path.window.size.width,
                          path.window.size.height, path.window.magnification, path.isFixed ? "yes" : "no", fastest.step, fastest.at)
                + places.joined(separator: " ")
        case "frame-picture":
            // frame-picture <name> [movie t]: the frame under the playhead as it is saved, or one
            // of an exported movie, with all of its pixels.
            guard let name = args.first else { return "no name" }
            let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? NSTemporaryDirectory()).appendingPathComponent(name + ".png")
            func write(_ image: CGImage) {
                let size = CGSize(width: image.width, height: image.height)
                try? VideoFrameGrab.png(image, pointSize: size)?.write(to: url)
                print("frame-picture \(image.width)x\(image.height) \(url.path)")
            }
            if let time = number(2) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: args[1])))
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                guard let image = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil) else { return "no frame" }
                write(image)
            } else {
                guard let request = try? exporter.frameRequest(under: playback, settings: exportSettings) else { return "no frame" }
                Task { if let image = try? await VideoFrameGrab.image(request) { write(image) } }
            }
            return "ok frame-picture \(name)"
        default: return nil
        }
    }
}
#endif
