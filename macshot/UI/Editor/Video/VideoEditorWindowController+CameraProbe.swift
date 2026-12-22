#if VIDEO_EDITOR_PROBE
import AppKit

/// Webcam commands of scripts/probe-video-editor.sh.
extension VideoEditorWindowController {

    /// `nil` when the command isn't about the webcam.
    func probeCamera(_ command: String, _ args: [String]) -> String? {
        let doc = editorDocument!
        func number(_ i: Int) -> Double { i < args.count ? Double(args[i]) ?? 0 : 0 }
        let value = args.count > 1 ? args[1] : ""
        switch command {
        case "layout":
            // layout <index> <fullScreen|sideBySide|hidden> [start end [transition [leading|trailing [split]]]]
            let index = Int(number(0))
            doc.edit([.render, .segments]) { p in
                while p.cameraLayouts.count <= index { p.cameraLayouts.append(VideoCameraLayoutSegment(startTime: 0, endTime: 1)) }
                let segment = p.cameraLayouts[index]
                segment.layout = VideoCameraLayoutSegment.Layout(rawValue: value) ?? segment.layout
                if args.count > 3 { segment.startTime = number(2); segment.endTime = number(3) }
                if args.count > 4 { segment.transition = number(4) }
                if args.count > 5 { segment.side = VideoCameraLayoutSegment.Side(rawValue: args[5]) ?? segment.side }
                if args.count > 6 { segment.split = number(6) }
            }
        case "camera":
            // camera <setting> <value> [value]
            doc.edit([.render]) { p in
                switch args.first {
                case "show": p.look.camera.show = value == "on"
                case "shape": p.look.camera.shape = VideoCameraStyle.Shape(rawValue: value) ?? .circle
                case "size": p.look.camera.size = number(1)
                case "mirror": p.look.camera.mirror = value == "on"
                case "shrink": p.look.camera.shrinkOnZoom = value == "on"
                case "shadow": p.look.camera.shadow = value == "on"
                case "follows": p.look.camera.followsRecording = value == "on"
                case "position": p.look.camera.position = VideoOverlayPosition(rawValue: value) ?? .bottomRight
                    p.look.camera.spot = nil
                case "spot": p.look.camera.spot = args.count > 2 ? CGPoint(x: number(1), y: number(2)) : nil
                case "zoom": p.look.camera.zoom = number(1)
                case "focus": p.look.camera.focus = CGPoint(x: number(1), y: number(2))
                case "background": p.look.camera.background = VideoCameraStyle.Background(rawValue: value) ?? .original
                case "blur": p.look.camera.blur = number(1)
                case "border": p.look.camera.borderWidth = number(1)
                default: break
                }
            }
        case "camera-mask":
            // Vision doesn't take a drawing for a person: bring the mask.
            // camera-mask <x y width height>… as fractions of the picture,
            // each an ellipse. Before the first background command.
            let ellipses = stride(from: 0, to: args.count - 3, by: 4).map {
                CGRect(x: number($0), y: number($0 + 1), width: number($0 + 2), height: number($0 + 3))
            }
            VideoRenderPlanner.cameraSegmenter = { ProbeSegmenter(ellipses: ellipses) }
        case "camera-warm-up":
            // How long the model takes to load, printed once it is there.
            Task {
                let start = ProcessInfo.processInfo.systemUptime
                do { try await CameraMatte(mode: .exact).warmUp() } catch { print("camera-warm-up failed: \(error)") }
                print("camera-warm-up took \(String(format: "%.2f", ProcessInfo.processInfo.systemUptime - start)) s")
            }
        case "camera-panel":
            // camera-panel <y>: the Camera panel, scrolled down.
            inspector.show(section: .camera)
            inspector.layoutSubtreeIfNeeded()
            guard let scroll = inspector.subviews.lazy.compactMap({ $0 as? NSScrollView }).first else { return "no scroll view" }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: number(0)))
            scroll.reflectScrolledClipView(scroll.contentView)
        case "camera-bubble":
            guard let bubble = stage.cameraBubble.bubble else { return "no bubble" }
            let c = doc.project.look.camera
            return "bubble rect=\(bubble.rect) shown=\(bubble.shown) canvas=\(bubble.canvas) spot=\(String(describing: c.spot)) "
                + "position=\(c.position) size=\(c.size) follows=\(c.followsRecording) focus=\(c.focus)"
        case "camera-drag":
            // camera-drag <body|corner> <dx> <dy> [hold] [option|command]: the
            // button stays down with "hold", to look at a drag half way.
            return probeCameraDrag(from: args.first ?? "body", by: CGSize(width: number(1), height: number(2)),
                                   holds: args.contains("hold"), option: args.contains("option"), command: args.contains("command"))
        case "camera-release":
            guard let event = probeMouseEvent(.leftMouseUp, at: probeCameraPoint, option: false, command: false) else { return "no event" }
            window?.sendEvent(event)
        case "camera-reset":
            guard let p = probeCameraPoint(of: "body") else { return "no bubble" }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = probeMouseEvent(type, at: p, option: false, command: false, clicks: 2) { window?.sendEvent(event) }
            }
        default:
            return nil
        }
        return "ok \(command) \(args.joined(separator: " "))"
    }

    /// Where the last scripted drag went, in the window.
    private var probeCameraPoint: NSPoint {
        get { (objc_getAssociatedObject(self, &ProbeSegmenter.pointKey) as? NSValue)?.pointValue ?? .zero }
        set { objc_setAssociatedObject(self, &ProbeSegmenter.pointKey, NSValue(point: newValue), .OBJC_ASSOCIATION_RETAIN) }
    }

    /// Window coordinates of a part of the bubble.
    private func probeCameraPoint(of part: String) -> NSPoint? {
        guard let bubble = stage.cameraBubble.bubble else { return nil }
        let view = stage.cameraBubble, canvas = view.bounds.insetBy(dx: VideoCameraBubbleView.outset, dy: VideoCameraBubbleView.outset)
        let k = canvas.width / bubble.canvas.width, r = bubble.shown
        let p: CGPoint
        switch part {
        case "topLeft": p = CGPoint(x: r.minX, y: r.minY)
        case "topRight": p = CGPoint(x: r.maxX, y: r.minY)
        case "bottomLeft": p = CGPoint(x: r.minX, y: r.maxY)
        case "bottomRight": p = CGPoint(x: r.maxX, y: r.maxY)
        default: p = CGPoint(x: r.midX, y: r.midY)
        }
        return view.convert(NSPoint(x: canvas.minX + p.x * k, y: canvas.minY + p.y * k), to: nil)
    }

    private func probeMouseEvent(_ type: NSEvent.EventType, at p: NSPoint, option: Bool, command: Bool, clicks: Int = 1) -> NSEvent? {
        var flags: NSEvent.ModifierFlags = []
        if option { flags.insert(.option) }
        if command { flags.insert(.command) }
        return NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
    }

    /// Points on screen, y downwards.
    private func probeCameraDrag(from part: String, by delta: CGSize, holds: Bool, option: Bool, command: Bool) -> String {
        guard let window, let start = probeCameraPoint(of: part) else { return "no bubble" }
        let target = window.contentView?.superview.flatMap { window.contentView?.hitTest($0.convert(start, from: nil)) }
        var events = [probeMouseEvent(.leftMouseDown, at: start, option: option, command: command)]
        for step in 1...12 {
            let f = CGFloat(step) / 12
            probeCameraPoint = NSPoint(x: start.x + delta.width * f, y: start.y - delta.height * f)
            events.append(probeMouseEvent(.leftMouseDragged, at: probeCameraPoint, option: option, command: command))
        }
        if !holds { events.append(probeMouseEvent(.leftMouseUp, at: probeCameraPoint, option: option, command: command)) }
        events.compactMap { $0 }.forEach(window.sendEvent)
        return "camera-drag on \(target.map { String(describing: type(of: $0)) } ?? "nil") undo=\(editorDocument.canUndo)"
    }
}

/// Soft ellipses, for takes whose presenter is a drawing.
nonisolated private final class ProbeSegmenter: CameraSegmenting, @unchecked Sendable {
    nonisolated(unsafe) static var pointKey: UInt8 = 0
    private let ellipses: [CGRect]
    init(ellipses: [CGRect]) { self.ellipses = ellipses }

    func mask(of picture: CVPixelBuffer) throws -> CameraMask {
        let width = 512, height = 384
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let p = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(height))
                let inside = ellipses.map { e -> CGFloat in
                    let dx = (p.x - e.midX) / (e.width / 2), dy = (p.y - e.midY) / (e.height / 2)
                    return min(1, max(0, (1 - (dx * dx + dy * dy).squareRoot()) * 14 + 0.5))
                }.max() ?? 0
                bytes[y * width + x] = UInt8(inside * 255)
            }
        }
        return CameraMask(width: width, height: height, bytes: bytes)
    }
}
#endif
