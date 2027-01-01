import AppKit

/// The stage while the recording fills the canvas. What lies on the recording
/// is worked on where the window has it at the playhead; texts and added
/// pictures keep their place in the picture.
extension VideoStageView {
    /// The scene that the handles of a selection work on.
    func layout(for selection: VideoSelection?) -> VideoSceneLayout? {
        guard let layout = layoutForDisplay, layout.fill != nil else { return layoutForDisplay }
        switch selection {
        case .text?, .overlay?: return layout
        // A drawing on the webcam is on the picture as well.
        case .annotation? where playback.options.keepsCameraLayouts: return layout
        default: return shownLayout
        }
    }

    /// The scene as it shows at the playhead.
    var shownLayout: VideoSceneLayout? {
        guard let layout = layoutForDisplay, let path = playback.planner.shownPath(options: playback.options) else { return layoutForDisplay }
        return layout.showing(from: path.origin(at: playback.currentSourceTime))
    }

    // MARK: Zooms

    /// Where the window stays while a zoom is worked on: over the place it
    /// looks at, also when the playhead is somewhere else, and where it was as
    /// long as the zoom's frame is dragged. The frame decides where the window
    /// goes, so it would run away from the mouse.
    var heldWindow: CGPoint? {
        guard case .zoom(let id)? = document.selection, let zoom = document.project.zooms.first(where: { $0.id == id }),
              let path = playback.planner.shownPath(options: .init()), !path.isFixed else { return nil }
        if overlay.isDragging { return playback.options.heldWindow ?? path.origin(at: playback.currentSourceTime) }
        guard !zoom.followsCursor else { return nil }
        let size = path.window.contentSize
        return path.window.origin(around: CGPoint(x: zoom.center.x * size.width, y: zoom.center.y * size.height), atRest: true)
    }

    /// Where a zoom that follows the pointer looks at the playhead, when the
    /// window follows it too: at the same place. Normalized.
    func followedCenter(of zoom: VideoZoomSegment) -> CGPoint? {
        guard zoom.followsCursor, let path = playback.planner.shownPath(options: .init()), !path.isFixed else { return nil }
        let middle = path.middle(at: playback.currentSourceTime), size = path.window.contentSize
        return CGPoint(x: middle.x / size.width, y: middle.y / size.height)
    }

    // MARK: Dragging the picture

    /// A drag that moves the recording behind a window that stays where it is
    /// put.
    struct PictureDrag {
        let start: NSPoint
        let origin: CGPoint
        var hasMoved = false
    }

    /// Whether the picture can be dragged: nothing else decides where it is.
    private var movableWindow: VideoFillWindow? {
        guard !isCropping, !isPlaying, let path = playback.planner.shownPath(options: playback.options), path.isFixed,
              path.window.movesHorizontally || path.window.movesVertically else { return nil }
        return path.window
    }

    func beginPictureDrag(with event: NSEvent) {
        pictureDrag = movableWindow.map {
            PictureDrag(start: event.locationInWindow, origin: $0.origin(at: document.project.look.frame.windowPosition))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag = pictureDrag, let window = document.fillWindow else { return super.mouseDragged(with: event) }
        if !drag.hasMoved {
            drag.hasMoved = true
            pictureDrag = drag
            document.beginGesture()
        }
        // The recording stays under the mouse.
        let scale = window.size.width / max(1, canvasRectInOverlay.width)
        let origin = CGPoint(x: drag.origin.x - (event.locationInWindow.x - drag.start.x) * scale,
                             y: drag.origin.y + (event.locationInWindow.y - drag.start.y) * scale)
        document.edit([.render]) {
            $0.look.frame.windowPosition = window.position(of: origin, keeping: $0.look.frame.windowPosition)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag = pictureDrag else { return super.mouseUp(with: event) }
        pictureDrag = nil
        guard drag.hasMoved else { return }
        document.endGesture()
        document.rememberLook()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard movableWindow != nil else { return }
        addCursorRect(convert(canvasRectInOverlay, from: overlay), cursor: .openHand)
    }
}
