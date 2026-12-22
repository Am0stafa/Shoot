import AVFoundation
import AppKit

/// Moves, resizes and frames the camera bubble right on the preview. It shows
/// itself while the pointer is over the bubble of a paused frame, and stays
/// away where a camera layout places the camera.
///
/// It lies under `VideoStageOverlay`: the handles of a selected item win.
final class VideoCameraBubbleView: NSView {
    /// Room around the canvas for handles at its edges.
    static let outset: CGFloat = 14
    private static let handleReach: CGFloat = 9
    /// How close the bubble has to come before it catches on a line (points).
    private static let catching: CGFloat = 7

    weak var stage: VideoStageView?
    private let document: VideoEditorDocument
    private let playback: VideoEditorPlayback

    private enum Action {
        /// Where in the bubble it was grabbed, as a fraction of its size.
        case move(grab: CGPoint)
        case resize(VideoCameraBubbleEditing.Corner)
        case pan(from: CGPoint)
    }
    private struct Drag {
        let action: Action
        let start: NSPoint
        var isMoving = false
        /// The bubble when it began to move.
        var rect = CGRect.zero
        var guides = VideoCameraBubbleEditing.Guides()
    }
    private var drag: Drag?
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    /// The bubble on the frame on screen, in canvas pixels from the top left.
    struct Bubble {
        let canvas: CGSize
        /// Where it was put, and where it is drawn: a person without a room
        /// is pulled down to the canvas's lower edge.
        let rect: CGRect
        let shown: CGRect
        /// Height of a bubble of size 1 here and now.
        let unit: CGFloat
        /// The camera picture, for framing.
        let picture: CGSize
    }

    init(document: VideoEditorDocument, playback: VideoEditorPlayback) {
        self.document = document
        self.playback = playback
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var style: VideoCameraStyle { document.project.look.camera }
    private var canvasRect: NSRect { bounds.insetBy(dx: Self.outset, dy: Self.outset) }

    /// The playhead, the look or playback changed. While it plays there is
    /// nothing to take hold of, and nothing to do for every frame.
    func refresh() {
        let plays = stage?.isPlaying == true
        if isHidden != plays {
            isHidden = plays
            // The pointer may have come or gone meanwhile.
            if !plays, let window { updateHover(at: window.mouseLocationOutsideOfEventStream) }
        }
        guard !plays else { return }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Geometry

    /// `nil` when there is no bubble to take hold of.
    var bubble: Bubble? {
        guard let stage, !stage.isPlaying, !stage.isCropping, style.show, playback.currentInsert == nil,
              let scene = playback.displayedScene, let webcam = scene.webcam else { return nil }
        let time = playback.currentSourceTime
        guard playback.planner.cameraHasPicture(at: time), scene.cameraMoment(at: time) == nil else { return nil }
        let canvas = scene.layout.canvasSize
        let zoom = scene.camera.state(at: time).zoom
        func rect(stands: Bool) -> CGRect {
            VideoSceneRenderer.flipped(VideoSceneRenderer.webcamRect(style: style, placement: webcam.placement, layout: scene.layout,
                                                                     zoom: zoom, time: time, pictureAspect: webcam.aspect, stands: stands),
                                       height: canvas.height)
        }
        return Bubble(canvas: canvas, rect: rect(stands: false), shown: rect(stands: true),
                      unit: min(canvas.width, canvas.height) * style.shrink(zoom: zoom), picture: webcam.uprightSize)
    }

    /// Points on screen per canvas pixel.
    private func scale(_ bubble: Bubble) -> CGFloat { canvasRect.width / max(bubble.canvas.width, 1) }

    private func viewRect(_ rect: CGRect, _ bubble: Bubble) -> NSRect {
        let k = scale(bubble), c = canvasRect
        return NSRect(x: c.minX + rect.minX * k, y: c.minY + rect.minY * k, width: rect.width * k, height: rect.height * k)
    }

    private func canvasPoint(_ p: NSPoint, _ bubble: Bubble) -> CGPoint {
        let k = max(scale(bubble), 0.0001), c = canvasRect
        return CGPoint(x: (p.x - c.minX) / k, y: (p.y - c.minY) / k)
    }

    private func corner(at p: NSPoint, _ bubble: Bubble) -> VideoCameraBubbleEditing.Corner? {
        let r = viewRect(bubble.shown, bubble)
        return VideoCameraBubbleEditing.Corner.allCases.first {
            let c = $0.point(of: r)
            return hypot(c.x - p.x, c.y - p.y) < Self.handleReach
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered || drag != nil, let bubble else { return }
        let color = VideoEditorStyle.cameraLayout
        if let guides = drag?.guides {
            let c = canvasRect, k = scale(bubble)
            let lines = NSBezierPath()
            if let x = guides.x {
                lines.move(to: NSPoint(x: c.minX + x * k, y: c.minY)); lines.line(to: NSPoint(x: c.minX + x * k, y: c.maxY))
            }
            if let y = guides.y {
                lines.move(to: NSPoint(x: c.minX, y: c.minY + y * k)); lines.line(to: NSPoint(x: c.maxX, y: c.minY + y * k))
            }
            lines.lineWidth = 1
            color.setStroke()
            lines.stroke()
        }
        let r = viewRect(bubble.shown, bubble)
        let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        color.setStroke()
        border.stroke()
        for corner in VideoCameraBubbleEditing.Corner.allCases {
            let c = corner.point(of: r)
            let knob = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
            NSColor.white.setFill()
            knob.fill()
            knob.lineWidth = 1.5
            color.setStroke()
            knob.stroke()
        }
    }

    override func resetCursorRects() {
        guard let bubble else { return }
        let r = viewRect(bubble.shown, bubble)
        addCursorRect(r, cursor: drag == nil ? .openHand : .closedHand)
        guard #available(macOS 15.0, *) else { return }
        for corner in VideoCameraBubbleEditing.Corner.allCases {
            let c = corner.point(of: r)
            let position: NSCursor.FrameResizePosition = switch corner {
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            addCursorRect(NSRect(x: c.x - Self.handleReach, y: c.y - Self.handleReach, width: 2 * Self.handleReach,
                                 height: 2 * Self.handleReach), cursor: .frameResize(position: position, directions: .all))
        }
    }

    // MARK: Input

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let bubble else { return nil }
        let p = convert(point, from: superview)
        return viewRect(bubble.shown, bubble).contains(p) || corner(at: p, bubble) != nil ? self : nil
    }

    private func updateHover(at windowPoint: NSPoint) {
        let isOver = superview.map { hitTest($0.convert(windowPoint, from: nil)) != nil } ?? false
        guard isOver != isHovered else { return }
        isHovered = isOver
        window?.invalidateCursorRects(for: self)
    }
    override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let bubble else { return }
        stage?.overlay.endTextEditing(commit: true)
        (window?.windowController as? VideoEditorWindowController)?.inspector.showCamera()
        if event.clickCount == 2 {
            reset()
            return
        }
        let at = canvasPoint(p, bubble)
        let action: Action
        if event.modifierFlags.contains(.option) {
            action = .pan(from: style.focus)
        } else if let corner = corner(at: p, bubble) {
            action = .resize(corner)
        } else {
            action = .move(grab: CGPoint(x: (at.x - bubble.rect.minX) / max(bubble.rect.width, 1),
                                         y: (at.y - bubble.rect.minY) / max(bubble.rect.height, 1)))
        }
        drag = Drag(action: action, start: p)
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag, let bubble else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !drag.isMoving {
            guard hypot(p.x - drag.start.x, p.y - drag.start.y) > 2 else { return }
            document.beginGesture()
            drag.isMoving = true
            drag.rect = bubble.rect
        }
        var style = style
        let catching = event.modifierFlags.contains(.command) ? 0 : Self.catching / max(scale(bubble), 0.0001)
        switch drag.action {
        case .move(let grab):
            // A recorded bubble may have a size the slider doesn't reach.
            let height = min(max(bubble.rect.height, VideoCameraStyle.sizeRange.lowerBound * bubble.unit),
                             VideoCameraStyle.sizeRange.upperBound * bubble.unit)
            let size = CGSize(width: bubble.rect.width * height / max(bubble.rect.height, 1), height: height)
            let at = canvasPoint(p, bubble)
            let moved = VideoCameraBubbleEditing.moved(CGRect(origin: .zero, size: size),
                                                       to: CGPoint(x: at.x - grab.x * size.width, y: at.y - grab.y * size.height),
                                                       canvas: bubble.canvas, catching: catching)
            drag.guides = moved.guides
            style.size = Double(height / max(bubble.unit, 1))
            VideoCameraBubbleEditing.place(moved.rect, canvas: bubble.canvas, in: &style)
        case .resize(let corner):
            // The corner, not the pointer beside it, is what is dragged.
            let from = canvasPoint(drag.start, bubble), to = canvasPoint(p, bubble)
            let point = corner.point(of: drag.rect)
            let resized = VideoCameraBubbleEditing.resized(
                drag.rect, corner: corner, to: CGPoint(x: point.x + to.x - from.x, y: point.y + to.y - from.y),
                heights: VideoCameraStyle.sizeRange.lowerBound * bubble.unit...VideoCameraStyle.sizeRange.upperBound * bubble.unit,
                canvas: bubble.canvas, catching: catching)
            drag.guides = resized.guides
            style.size = Double(resized.rect.height / max(bubble.unit, 1))
            VideoCameraBubbleEditing.place(resized.rect, canvas: bubble.canvas, in: &style)
        case .pan(let focus):
            let k = max(scale(bubble), 0.0001)
            let picture = VideoSceneRenderer.pictureRect(of: bubble.picture, in: bubble.shown, style: style)
            style.focus = VideoCameraBubbleEditing.panned(focus, by: CGSize(width: (p.x - drag.start.x) / k, height: (p.y - drag.start.y) / k),
                                                          picture: picture.size, bubble: bubble.shown.size, mirrored: style.mirror)
        }
        self.drag = drag
        document.edit([.render]) { $0.look.camera = style }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        if drag.isMoving {
            document.endGesture()
            document.rememberLook()
        }
        updateHover(at: event.locationInWindow)
        refresh()
    }

    /// Back to where the bubble was while recording, or to where a new one is.
    private func reset() {
        drag = nil
        document.edit([.render]) {
            VideoCameraBubbleEditing.reset(&$0.look.camera, hasRecordedMoves: self.document.cameraPlacement != nil)
        }
        document.rememberLook()
        refresh()
    }
}

extension VideoEditorPlayback {
    /// The scene of the frame on screen.
    var displayedScene: VideoSceneSnapshot? {
        player.currentItem?.videoComposition?.instructions.lazy.compactMap { ($0 as? EffectsCompositionInstruction)?.scene }.first
    }
}
