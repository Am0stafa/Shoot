import CoreGraphics

/// A uniform scale and a move on the canvas (pixels, top-left origin).
nonisolated struct CanvasPlacement: Equatable, Sendable {
    var scale: CGFloat
    var x: CGFloat
    var y: CGFloat

    static let identity = CanvasPlacement(scale: 1, x: 0, y: 0)

    var transform: CGAffineTransform { CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y) }

    func applied(to rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * scale + x, y: rect.minY * scale + y, width: rect.width * scale, height: rect.height * scale)
    }
}

/// Where the recording and the webcam are at one moment, in canvas pixels
/// from the top left. Every value blends linearly, so moving from one look
/// to another never jumps and never uncovers a gap.
nonisolated struct CameraPose: Equatable, Sendable {
    /// What the zoom does to the canvas behind the recording.
    var backdrop: CanvasPlacement
    /// Moves the recording and everything glued to it from its place in the
    /// frame, zoom included.
    var recording: CanvasPlacement
    /// The recording is seen through this rounded rect.
    var window: CGRect
    var windowRadius: CGFloat
    /// The part of the canvas that belongs to the recording: drawings and
    /// the pointer are cut off at its edge, keystrokes are placed in it.
    var area: CGRect
    var areaRadius: CGFloat
    var areaScale: CGFloat
    var camera: CGRect
    /// A person cut out of the room isn't cut off at the edge of `camera`,
    /// which nobody sees, but at this one, and by the recording.
    var reach: CGRect
    /// Corner radius as a fraction of the camera's shorter side.
    var cameraRadius: CGFloat
    var cameraOpacity: CGFloat
    /// 1 shows the camera as framed by the user, 0 its whole picture.
    var framing: CGFloat
    /// How much of the bubble's rim and shadow shows.
    var rim: CGFloat
    /// How much of the canvas the camera has taken from the recording.
    var fullness: CGFloat

    static func blend(_ a: CameraPose, _ b: CameraPose, _ w: CGFloat) -> CameraPose {
        func mix(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * w }
        func mix(_ p: CGRect, _ q: CGRect) -> CGRect {
            CGRect(x: mix(p.minX, q.minX), y: mix(p.minY, q.minY), width: mix(p.width, q.width), height: mix(p.height, q.height))
        }
        func mix(_ p: CanvasPlacement, _ q: CanvasPlacement) -> CanvasPlacement {
            CanvasPlacement(scale: mix(p.scale, q.scale), x: mix(p.x, q.x), y: mix(p.y, q.y))
        }
        return CameraPose(backdrop: mix(a.backdrop, b.backdrop), recording: mix(a.recording, b.recording),
                          window: mix(a.window, b.window), windowRadius: mix(a.windowRadius, b.windowRadius),
                          area: mix(a.area, b.area), areaRadius: mix(a.areaRadius, b.areaRadius),
                          areaScale: mix(a.areaScale, b.areaScale),
                          camera: mix(a.camera, b.camera), reach: mix(a.reach, b.reach),
                          cameraRadius: mix(a.cameraRadius, b.cameraRadius),
                          cameraOpacity: mix(a.cameraOpacity, b.cameraOpacity), framing: mix(a.framing, b.framing),
                          rim: mix(a.rim, b.rim), fullness: mix(a.fullness, b.fullness))
    }
}

/// Geometry of the camera looks. Pure, like `VideoSceneGeometry`.
nonisolated enum CameraStage {
    /// The two pictures of a side by side layout.
    struct Tiles: Equatable, Sendable {
        var recording: CGRect
        var camera: CGRect
        /// Corner radius of both.
        var radius: CGFloat
    }

    /// Space between the two pictures, at most the frame's padding.
    static let gapShare: CGFloat = 0.035
    /// The camera picture is never shown wider or taller than this, so a
    /// talking head keeps its chin and shoulders.
    static let widestTile: CGFloat = 16.0 / 9.0

    /// Recording and camera next to each other with the frame's padding, or
    /// on top of each other in a square or tall canvas. The recording keeps
    /// its proportions; the camera is as tall (or wide) as it.
    static func tiles(layout: VideoSceneLayout, leads: Bool, split rawSplit: CGFloat) -> Tiles {
        let W = layout.canvasSize.width, H = layout.canvasSize.height
        let video = layout.videoRect
        let stacked = H >= W
        let area = area(layout)
        // The widest side counts: one without padding must not push the two together.
        let widest = max(area.minX, W - area.maxX, area.minY, H - area.maxY)
        let gap = min(widest, min(W, H) * gapShare)
        let split = min(max(rawSplit.isFinite ? rawSplit : 0.36, 0.1), 0.9)
        let along = max(2, (stacked ? area.height : area.width) - gap)
        let across = max(2, stacked ? area.width : area.height)
        let cameraLength = along * split
        let free = stacked ? CGSize(width: across, height: along - cameraLength) : CGSize(width: along - cameraLength, height: across)
        let ratio = layout.fill == nil ? video.width / max(video.height, 1) : filledTileRatio(layout, free: free)
        let recordingRatio = max(0.01, stacked ? 1 / ratio : ratio)
        let recordingLength = min(along - cameraLength, across * recordingRatio)
        let recordingBreadth = recordingLength / recordingRatio
        let cameraBreadth = min(across, max(cameraLength / widestTile, min(cameraLength * widestTile, recordingBreadth)))
        let start = (stacked ? area.midY : area.midX) - (recordingLength + gap + cameraLength) / 2

        func rect(at position: CGFloat, length: CGFloat, breadth: CGFloat) -> CGRect {
            let side = (stacked ? area.midX : area.midY) - breadth / 2
            let r = stacked ? CGRect(x: side, y: position, width: breadth, height: length)
                : CGRect(x: position, y: side, width: length, height: breadth)
            // Whole pixels keep the edges crisp.
            let x = r.minX.rounded(), y = r.minY.rounded()
            return CGRect(x: x, y: y, width: max(2, r.maxX.rounded() - x), height: max(2, r.maxY.rounded() - y))
        }
        let recording = rect(at: leads ? start + cameraLength + gap : start, length: recordingLength, breadth: recordingBreadth)
        let camera = rect(at: leads ? start : start + recordingLength + gap, length: cameraLength, breadth: cameraBreadth)
        let shortest = min(recording.width, recording.height, camera.width, camera.height)
        return Tiles(recording: recording, camera: camera, radius: min(layout.cornerRadius, shortest / 2))
    }

    /// The shape of the tile of a recording that fills the canvas: that of the
    /// room there is for it, as far as the recording has something to show beside
    /// or above its window.
    private static func filledTileRatio(_ layout: VideoSceneLayout, free: CGSize) -> CGFloat {
        let window = layout.videoRect.size, reach = layout.reachRect.size
        let a = window.width / max(window.height, 1), b = reach.width / max(reach.height, 1)
        return min(max(free.width / max(free.height, 1), min(a, b)), max(a, b))
    }

    /// The canvas without the frame's padding. A side the recording runs off has none.
    private static func area(_ layout: VideoSceneLayout) -> CGRect {
        let W = layout.canvasSize.width, H = layout.canvasSize.height, video = layout.videoRect
        guard let sides = layout.sides else {
            // A fixed aspect ratio adds space on one axis only; the padding is
            // what both have.
            let margin = max(0, min((W - video.width) / 2, (H - video.height) / 2))
            return CGRect(x: margin, y: margin, width: W - 2 * margin, height: H - 2 * margin)
        }
        let short = min(video.width, video.height)
        let left = short * CGFloat(max(0, sides.left)), top = short * CGFloat(max(0, sides.top))
        return CGRect(x: left, y: top, width: W - left - short * CGFloat(max(0, sides.right)),
                      height: H - top - short * CGFloat(max(0, sides.bottom)))
    }

    /// What a pose depends on besides the look.
    struct Context: Sendable {
        var layout: VideoSceneLayout
        /// The zoom at this moment.
        var zoom: CameraState
        /// The bubble at this moment (top-left pixels) and its corner radius
        /// as a fraction of its shorter side.
        var bubble: CGRect
        var bubbleRadius: CGFloat
        /// The person without a background: no tile to round or line up.
        var isCutOut = false
    }

    static func pose(for state: CameraLayoutPath.State, in context: Context) -> CameraPose {
        let to = pose(of: state.to, beside: state.from, in: context)
        guard !state.isSettled else { return to }
        return .blend(pose(of: state.from, beside: state.to, in: context), to, state.weight)
    }

    /// `beside` is the look on the other side of a move: a hidden camera
    /// fades in and out where that one is.
    static func pose(of look: CameraLook, beside other: CameraLook, in context: Context) -> CameraPose {
        let layout = context.layout
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        let zoom = placement(of: context.zoom, canvas: layout.canvasSize)
        // The edges of a recording that fills the canvas are the canvas's: the
        // recording moves behind them.
        let fills = layout.fill != nil
        var pose = CameraPose(backdrop: fills ? .identity : zoom, recording: zoom,
                              window: fills ? layout.videoRect : zoom.applied(to: layout.videoRect),
                              windowRadius: layout.cornerRadius * zoom.scale, area: canvas, areaRadius: 0, areaScale: 1,
                              camera: context.bubble, reach: context.bubble, cameraRadius: context.bubbleRadius,
                              cameraOpacity: 1, framing: 1, rim: 1, fullness: 0)
        switch look {
        case .bubble:
            break
        case .hidden:
            if other != .hidden {
                let shown = Self.pose(of: other, beside: .hidden, in: context)
                pose.camera = shown.camera
                pose.cameraRadius = shown.cameraRadius
                pose.framing = shown.framing
                pose.rim = shown.rim
                if other != .fullScreen {
                    // Shrinks a little as it leaves; a person stays on the ground.
                    let r = shown.camera
                    pose.camera = CGRect(x: r.minX + r.width * 0.05, y: r.minY + r.height * (context.isCutOut ? 0.1 : 0.05),
                                         width: r.width * 0.9, height: r.height * 0.9)
                }
                pose.reach = other == .bubble ? pose.camera : shown.reach
            }
            pose.cameraOpacity = 0
        case .fullScreen:
            // The zoom pauses: nothing of the recording is left to look at.
            pose.backdrop = .identity
            if !fills { pose.recording = .identity }
            pose.window = layout.videoRect
            pose.windowRadius = layout.cornerRadius
            pose.camera = canvas
            pose.reach = canvas
            pose.cameraRadius = 0
            pose.framing = 0
            pose.rim = 0
            pose.fullness = 1
        case .sideBySide(let leads, let split):
            let tiles = Self.tiles(layout: layout, leads: leads, split: split)
            pose.backdrop = .identity
            pose.recording = recordingPlacement(in: tiles.recording, layout: layout, zoom: context.zoom)
            pose.window = tiles.recording
            pose.windowRadius = tiles.radius
            pose.area = tiles.recording
            pose.areaRadius = tiles.radius
            // A window is narrower than the canvas in a file of another shape, and its
            // tile shows more than the window.
            pose.areaScale = tiles.recording.width / max(fills ? canvas.width : layout.videoRect.width, 1)
            pose.camera = context.isCutOut ? grounded(tiles.camera, above: tiles.recording, canvas: canvas) : tiles.camera
            // Not below the floor they stand on.
            pose.reach = CGRect(x: 0, y: 0, width: canvas.width, height: pose.camera.maxY)
            pose.cameraRadius = context.isCutOut ? 0 : tiles.radius / max(1, min(tiles.camera.width, tiles.camera.height))
            pose.rim = 0
        }
        return pose
    }

    /// Fills `tile` with the part of the recording the zoom looks at.
    /// Where the recording fills the canvas, a tile of another shape shows more of it
    /// beside its window, not less of the window.
    static func recordingPlacement(in tile: CGRect, layout: VideoSceneLayout, zoom: CameraState) -> CanvasPlacement {
        let video = layout.videoRect, reach = layout.reachRect
        let level = max(1, zoom.zoom)
        let across = tile.width / max(video.width, 1), down = tile.height / max(video.height, 1)
        let share = layout.fill == nil ? max(across, down)
            : max(min(across, down), tile.width / max(reach.width, 1), tile.height / max(reach.height, 1))
        let scale = share * level
        // Half of what is visible around the zoom's focus, kept inside the
        // recording: the padding around it stays out of the tile.
        let halfW = min(tile.width / scale, reach.width) / 2, halfH = min(tile.height / scale, reach.height) / 2
        let focus = layout.fill == nil ? CameraState.clampedFocus(zoom.focus, zoom: level) : zoom.focus
        let x = min(max(focus.x * layout.canvasSize.width, reach.minX + halfW), reach.maxX - halfW)
        let y = min(max(focus.y * layout.canvasSize.height, reach.minY + halfH), reach.maxY - halfH)
        return CanvasPlacement(scale: scale, x: tile.midX - x * scale, y: tile.midY - y * scale)
    }

    /// A person cut out of the room stands on the edge below, not in the air.
    private static func grounded(_ tile: CGRect, above recording: CGRect, canvas: CGRect) -> CGRect {
        let floor = tile.maxY <= recording.minY ? recording.minY : canvas.maxY
        return CGRect(x: tile.minX, y: tile.minY, width: tile.width, height: max(tile.height, floor - tile.minY))
    }

    static func placement(of zoom: CameraState, canvas: CGSize) -> CanvasPlacement {
        let t = zoom.transform(canvasSize: canvas)
        return CanvasPlacement(scale: t.a, x: t.tx, y: t.ty)
    }
}
