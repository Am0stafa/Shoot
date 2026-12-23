import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Render inputs

/// Camera layouts of an edit: when they apply, and the frame's artwork for
/// pictures that leave their usual place. Immutable; built on the main actor.
nonisolated final class CameraLayouts: @unchecked Sendable {
    /// Shadow and border of one picture as the frame draws them, so a moved
    /// recording looks exactly like the one in its frame.
    struct Tile: @unchecked Sendable {
        /// Where the artwork was drawn (canvas pixels, top-left origin).
        let rect: CGRect
        /// Its corner radius there.
        let radius: CGFloat
        /// The shadow on white, to be multiplied with whatever is behind; on
        /// nothing for a canvas without a background.
        let shade: CIImage?
        let border: CIImage?

        /// Where the shadow goes under a picture at `rect`. On its way a
        /// picture can be rounder than the tile: the shadow's corners stay
        /// under its own.
        func tucked(under rect: CGRect, radius: CGFloat) -> CGRect {
            let scale = min(rect.width / max(self.rect.width, 1), rect.height / max(self.rect.height, 1))
            let corner = max(0, radius - self.radius * scale) * (1 - CGFloat(0.5).squareRoot())
            return rect.insetBy(dx: corner, dy: corner)
        }
    }
    struct Tiles: @unchecked Sendable {
        let recording: Tile
        let camera: Tile
    }

    let path: CameraLayoutPath
    /// The frame's background without the recording's shadow; `nil` is black,
    /// or nothing for a canvas without a background.
    let backdrop: CIImage?
    /// The recording in its usual place.
    let framed: Tile
    let sideBySide: [CameraLook: Tiles]

    /// For a file with transparency: nothing shows where the background would be.
    let isTransparent: Bool

    init(path: CameraLayoutPath, backdrop: CIImage?, framed: Tile, sideBySide: [CameraLook: Tiles], isTransparent: Bool = false) {
        self.path = path
        self.backdrop = backdrop
        self.framed = framed
        self.sideBySide = sideBySide
        self.isTransparent = isTransparent
    }
}

/// The layout the camera is in, or moving through, on one frame.
nonisolated struct CameraMoment: Sendable {
    let state: CameraLayoutPath.State
    let pose: CameraPose

    /// The recording leaves its frame. Otherwise only the camera moves, and
    /// the zoom behind it eases out.
    var movesRecording: Bool { state.from.isSideBySide || state.to.isSideBySide }

    /// Places everything that is glued to the recording.
    var camera: CameraState {
        CameraState(zoom: pose.recording.scale, focus: CGPoint(x: 0.5, y: 0.5), placement: pose.recording.transform)
    }

    /// Places what keeps its place in the picture while the recording fills it:
    /// all of it fits into the recording's part of the canvas.
    func still(on layout: VideoSceneLayout) -> CameraState {
        let picture = layout.videoRect, area = pose.window
        let scale = min(area.width / max(picture.width, 1), area.height / max(picture.height, 1))
        let place = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: area.midX - picture.midX * scale,
                                      ty: area.midY - picture.midY * scale)
        return CameraState(zoom: scale, focus: CGPoint(x: 0.5, y: 0.5), placement: place)
    }
}

nonisolated extension VideoSceneSnapshot {
    /// `nil` while the camera has its own look.
    /// - Parameters:
    ///   - frame: See `CameraPath.state`.
    ///   - zoomed: false for where everything would be without a zoom.
    func cameraMoment(at time: Double, of frame: Double? = nil, zoomed: Bool = true) -> CameraMoment? {
        guard let webcam, let state = cameraLayouts?.path.state(at: time) else { return nil }
        let zoom = zoomed ? camera.state(at: time, of: frame) : camera.unzoomed(at: time, of: frame)
        let bubble = VideoSceneRenderer.webcamRect(style: webcam.style, placement: webcam.placement, layout: layout,
                                                   zoom: zoom.zoom, time: time, pictureAspect: webcam.aspect)
        let context = CameraStage.Context(layout: layout, zoom: zoom,
                                          bubble: VideoSceneRenderer.flipped(bubble, height: layout.canvasSize.height),
                                          bubbleRadius: webcam.style.cornerShare, isCutOut: webcam.style.background == .remove)
        return CameraMoment(state: state, pose: CameraStage.pose(for: state, in: context))
    }

    /// Whether a text, overlay or drawing that starts at a source time lies on
    /// the webcam. Where it fills the picture nothing else can be meant: a
    /// name under the speaker would be hidden behind them. It keeps its place
    /// on the canvas until it ends. A drawing that hides something is on the
    /// webcam only while it fills the picture, and on the recording all the time.
    func liesOnWebcam(startingAt time: Double) -> Bool { cameraLayouts?.path.look(at: time) == .fullScreen }

    /// Where the recording is at `time`: the zoom, or a camera layout.
    func recordingCamera(at time: Double, of frame: Double? = nil, laidOut: Bool) -> CameraState {
        (laidOut ? cameraMoment(at: time, of: frame)?.camera : nil) ?? camera.state(at: time, of: frame)
    }
}

nonisolated extension VideoWebcamLayer {
    var aspect: CGFloat { uprightSize.height > 0 ? uprightSize.width / uprightSize.height : 16.0 / 9.0 }
}

nonisolated extension VideoCameraStyle {
    /// Corner radius of the bubble as a fraction of its shorter side.
    var cornerShare: CGFloat {
        if background == .remove { return 0 }
        return shape == .circle ? 0.5 : 0.16
    }

    /// How much smaller the bubble gets out of the way of a zoom.
    func shrink(zoom: CGFloat) -> CGFloat {
        shrinkOnZoom && zoom > 1.001 ? 1 - 0.35 * min(1, (zoom - 1) / 0.8) : 1
    }

    /// Near the canvas's lower edge a person without a room stands on it
    /// instead of ending in mid-air (Core Image coordinates). Farther up the
    /// distance grows back to what was asked for, so nothing jumps.
    func standing(_ rect: CGRect, short: CGFloat) -> CGRect {
        guard background == .remove else { return rect }
        let reach = short * 0.24
        var result = rect
        if rect.minY < reach { result.origin.y = max(min(rect.minY, 0), rect.minY * 2 - reach) }
        return result
    }
}

// MARK: - Drawing

nonisolated extension VideoSceneRenderer {
    /// Top-left canvas rect ↔ Core Image (bottom-left) rect.
    static func flipped(_ rect: CGRect, height H: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: H - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Recording

    /// The recording's half of a layout. `image` is the finished scene, or,
    /// when the recording leaves its frame, only what is glued to it.
    /// - Parameter content: The upright source frame, censored.
    static func drawLaidOutRecording(_ image: CIImage, content: CIImage, moment: CameraMoment, scene: VideoSceneSnapshot,
                                     time: Double) -> CIImage {
        guard let layouts = scene.cameraLayouts else { return image }
        let layout = scene.layout
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        let pose = moment.pose
        // An opaque camera hides the recording by itself. Behind a person
        // without a room it has to make way for the background.
        let isCutOut = scene.webcam?.style.background == .remove
        let empty = CIImage(color: layouts.isTransparent ? .clear : .black).cropped(to: canvas)
        let stage = isCutOut ? layouts.backdrop ?? empty : empty
        if pose.fullness >= 1 { return stage }
        var result = image
        if moment.movesRecording {
            // A recording that fills the canvas has an edge of its own in a file of
            // another shape.
            let area = flipped(layout.fill == nil ? pose.area : pose.window, height: canvas.height).intersection(canvas)
            result = rounded(image, to: area, radius: pose.areaRadius)
                .composited(over: movedRecording(content, moment: moment, layouts: layouts, scene: scene, time: time))
        }
        if isCutOut, pose.fullness > 0 {
            // A background that isn't there can't cover the recording.
            result = layouts.isTransparent ? withOpacity(result, 1 - pose.fullness)
                : withOpacity(stage, pose.fullness).composited(over: result)
        }
        return result.cropped(to: canvas)
    }

    /// The recording at its place in a layout, over the background and the
    /// shadows, with the zoom's motion blur while it moves.
    private static func movedRecording(_ content: CIImage, moment: CameraMoment, layouts: CameraLayouts,
                                       scene: VideoSceneSnapshot, time: Double) -> CIImage {
        let layout = scene.layout
        // The same for every sample: what lies under the recording is soft.
        let ground = ground(moment: moment, layouts: layouts, scene: scene)
        func still() -> CIImage {
            // The frame draws the shape that casts its shadow under the
            // recording. It shows in the smooth edge of the corners.
            let caster = layouts.framed.shade.map { _ in
                rounded(CIImage(color: .black), to: flipped(moment.pose.window, height: layout.canvasSize.height),
                        radius: moment.pose.windowRadius).composited(over: ground)
            }
            return windowedRecording(content, moment: moment, layouts: layouts, layout: layout).composited(over: caster ?? ground)
        }
        let shutter = maxShutter * Double(scene.cameraMotionBlur)
        guard shutter > 0, let earlier = scene.cameraMoment(at: time - shutter, of: time) else { return still() }
        // How far a corner of the picture, and what it shows, have moved.
        let window = moment.pose.window, before = earlier.pose.window
        let shown = moment.pose.recording.transform.inverted().concatenating(earlier.pose.recording.transform)
        let displacement = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)].map { c -> CGFloat in
            let a = CGPoint(x: window.minX + window.width * c.x, y: window.minY + window.height * c.y)
            let b = CGPoint(x: before.minX + before.width * c.x, y: before.minY + before.height * c.y)
            let q = a.applying(shown)
            return max(hypot(a.x - b.x, a.y - b.y), hypot(a.x - q.x, a.y - q.y))
        }.max() ?? 0
        guard displacement > 1.5 else { return still() }
        let samples = min(10, max(3, Int(displacement / 3)))
        var accumulated = CIImage.empty()
        for k in 0..<samples {
            let t = time - shutter * (1 - Double(k) / Double(samples - 1))
            let sample = scaled(windowedRecording(content, moment: scene.cameraMoment(at: t, of: time) ?? moment, layouts: layouts, layout: layout),
                                1 / CGFloat(samples))
            accumulated = k == 0 ? sample
                : sample.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: accumulated])
        }
        return accumulated.composited(over: ground)
    }

    /// The background with the shadows of both pictures. They lie under the
    /// pictures: neighbours don't darken each other.
    private static func ground(moment: CameraMoment, layouts: CameraLayouts, scene: VideoSceneSnapshot) -> CIImage {
        let canvas = CGRect(origin: .zero, size: scene.layout.canvasSize)
        let pose = moment.pose, state = moment.state
        var result = CIImage(color: layouts.isTransparent ? .clear : .black).cropped(to: canvas)
        if let backdrop = layouts.backdrop {
            result = pose.backdrop == .identity ? backdrop
                : backdrop.transformed(by: coreImageTransform(pose.backdrop.transform, height: canvas.height)).cropped(to: canvas)
        }
        func shaded(_ base: CIImage, _ a: CameraLayouts.Tile?, _ b: CameraLayouts.Tile?, at rect: CGRect, radius: CGFloat) -> CIImage {
            func shade(_ tile: CameraLayouts.Tile?) -> CIImage? {
                tile.flatMap { artwork($0.shade, of: $0, at: $0.tucked(under: rect, radius: radius), clamped: true, canvas: canvas) }
            }
            guard !layouts.isTransparent else {
                // Nothing to multiply with: the shadow itself, part of each
                // picture's on the way from one to the other.
                let shades = state.isSettled ? [shade(b)] : [shade(a).map { scaled($0, 1 - state.weight) }, shade(b).map { scaled($0, state.weight) }]
                return shades.compactMap { $0 }.reduce(CIImage?.none) { sum, next in
                    sum.map { next.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? next
                }?.composited(over: base) ?? base
            }
            let white = CIImage(color: .white).cropped(to: canvas)
            let first = state.isSettled ? nil : shade(a), second = shade(b)
            guard first != nil || second != nil else { return base }
            let shade = state.isSettled ? second ?? white
                : withOpacity(second ?? white, state.weight).composited(over: first ?? white)
            return shade.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: base])
        }
        let from = layouts.sideBySide[state.from], to = layouts.sideBySide[state.to]
        result = shaded(result, from?.recording ?? layouts.framed, to?.recording ?? layouts.framed, at: pose.window,
                        radius: pose.windowRadius)
        if scene.webcam?.style.background != .remove {
            result = shaded(result, from?.camera, to?.camera, at: pose.camera,
                            radius: min(pose.camera.width, pose.camera.height) * pose.cameraRadius)
        }
        return result
    }

    /// The recording as seen through its window, with the frame's border, on
    /// nothing.
    private static func windowedRecording(_ content: CIImage, moment: CameraMoment, layouts: CameraLayouts,
                                          layout: VideoSceneLayout) -> CIImage {
        let canvas = CGRect(origin: .zero, size: layout.canvasSize)
        let pose = moment.pose, state = moment.state
        // Straight from the frame's pixels: one resampling, however it moves.
        let crop = layout.reach
        let cw = layout.contentSize.width, ch = layout.contentSize.height
        let source = CGRect(x: crop.minX * cw, y: (1 - crop.maxY) * ch, width: crop.width * cw, height: crop.height * ch)
        let place = mapping(source, to: flipped(layout.reachRect, height: canvas.height))
            .concatenating(coreImageTransform(pose.recording.transform, height: canvas.height))
        // As in the frame: enlarging blends an image's border with what lies
        // outside it, a dark line where the recording touches the canvas's edge.
        var picture = layout.fillsEdges ? content.clampedToExtent().transformed(by: place).cropped(to: source.applying(place))
            : content.cropped(to: source).transformed(by: place)
        let from = layouts.sideBySide[state.from]?.recording ?? layouts.framed, to = layouts.sideBySide[state.to]?.recording ?? layouts.framed
        picture = bordered(picture, from, opacity: state.isSettled ? 0 : 1 - state.weight, at: pose.window, canvas: canvas)
        picture = bordered(picture, to, opacity: state.weight, at: pose.window, canvas: canvas)
        return rounded(picture, to: flipped(pose.window, height: canvas.height), radius: pose.windowRadius).cropped(to: canvas)
    }

    private static func bordered(_ image: CIImage, _ tile: CameraLayouts.Tile?, opacity: CGFloat, at rect: CGRect,
                                 canvas: CGRect) -> CIImage {
        guard opacity > 0.001, let tile,
              let border = artwork(tile.border, of: tile, at: rect, clamped: false, canvas: canvas) else { return image }
        return withOpacity(border, opacity).composited(over: image)
    }

    /// The frame's artwork for one picture, moved to where the picture is.
    private static func artwork(_ image: CIImage?, of tile: CameraLayouts.Tile, at rect: CGRect, clamped: Bool,
                                canvas: CGRect) -> CIImage? {
        guard let image else { return nil }
        let H = canvas.height
        let map = mapping(flipped(tile.rect, height: H), to: flipped(rect, height: H))
        return (clamped ? image.clampedToExtent() : image).transformed(by: map).cropped(to: canvas)
    }

    /// Stretches one rect onto another.
    private static func mapping(_ a: CGRect, to b: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: -a.minX, y: -a.minY)
            .concatenating(CGAffineTransform(scaleX: b.width / max(a.width, 0.001), y: b.height / max(a.height, 0.001)))
            .concatenating(CGAffineTransform(translationX: b.minX, y: b.minY))
    }

    static func rounded(_ image: CIImage, to rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0.5 else { return image.cropped(to: rect) }
        let mask = CIFilter.roundedRectangleGenerator()
        mask.extent = rect
        mask.radius = Float(radius)
        mask.color = CIColor.white
        let blend = CIFilter.blendWithAlphaMask()
        blend.inputImage = image.cropped(to: rect)
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask.outputImage
        return blend.outputImage ?? image.cropped(to: rect)
    }

    // MARK: Camera picture

    /// The camera as its bubble.
    static func drawWebcam(_ frame: CIImage, on image: CIImage, layer: VideoWebcamLayer, layout: VideoSceneLayout,
                           camera: CameraState, time: Double) -> CIImage {
        let style = layer.style
        let rect = webcamRect(style: style, placement: layer.placement, layout: layout, zoom: camera.zoom, time: time,
                              pictureAspect: layer.aspect)
        return drawCamera(frame, on: image, style: style, rect: rect,
                          radius: min(rect.width, rect.height) * style.cornerShare, canvas: layout.canvasSize)
    }

    /// The camera at its place in a layout.
    /// - Parameter covers: What hides something on a camera that fills the canvas.
    ///   It stays on that part of its picture while the camera comes and goes.
    static func drawLaidOutCamera(_ frame: CIImage, on image: CIImage, layer: VideoWebcamLayer, moment: CameraMoment,
                                  scene: VideoSceneSnapshot, covers: CIImage? = nil) -> CIImage {
        let pose = moment.pose, state = moment.state
        let canvas = CGRect(origin: .zero, size: scene.layout.canvasSize)
        guard pose.cameraOpacity > 0.001 else { return image }
        let rect = flipped(pose.camera, height: canvas.height), radius = min(rect.width, rect.height) * pose.cameraRadius
        let reach = layer.style.background == .remove && pose.reach != pose.camera
            ? Reach(area: flipped(pose.reach, height: canvas.height), recording: flipped(pose.window, height: canvas.height),
                    radius: pose.windowRadius) : nil
        let result = drawCamera(frame, on: image, style: layer.style, rect: rect, radius: radius, canvas: canvas.size,
                                framing: pose.framing, rim: pose.rim, border: 1 - pose.fullness, opacity: pose.cameraOpacity,
                                fillsEdges: true, reach: reach, covers: covers)
        guard layer.style.background != .remove, let tiles = scene.cameraLayouts?.sideBySide else { return result }
        // The frame's border, cut to corners that are rounder on the way.
        var border = bordered(CIImage.empty(), tiles[state.from]?.camera, opacity: state.isSettled ? 0 : 1 - state.weight,
                              at: pose.camera, canvas: canvas)
        border = bordered(border, tiles[state.to]?.camera, opacity: state.weight, at: pose.camera, canvas: canvas)
        return border.extent.isEmpty ? result : rounded(border, to: rect, radius: radius).composited(over: result)
    }

    /// How far a person cut out of the room shows beyond the camera's rect. Its
    /// edge can't be seen: a shoulder that ended there would look sawn off.
    private struct Reach {
        var area: CGRect
        /// The recording's window, which the person is behind.
        var recording: CGRect
        var radius: CGFloat
    }

    /// The person as far as they reach: in front of everything in `rect`,
    /// behind the recording elsewhere.
    private static func person(_ image: CIImage, within reach: Reach, from rect: CGRect, picture: CGRect) -> CIImage {
        let hidden = rounded(CIImage(color: .white), to: reach.recording, radius: reach.radius)
            .applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: CIImage(color: .white).cropped(to: rect)])
        return image.cropped(to: rect.union(reach.area.intersection(picture)))
            .applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: hidden])
    }

    /// Draws the camera picture into `rect` (Core Image coordinates) with its
    /// shadow and border. The one place that does: a layout that has just
    /// begun looks exactly like the bubble it leaves.
    private static func drawCamera(_ frame: CIImage, on image: CIImage, style: VideoCameraStyle, rect: CGRect, radius: CGFloat,
                                   canvas: CGSize, framing: CGFloat = 1, rim: CGFloat = 1, border: CGFloat = 1,
                                   opacity: CGFloat = 1, fillsEdges: Bool = false, reach: Reach? = nil, covers: CIImage? = nil) -> CIImage {
        guard rect.width > 1, rect.height > 1 else { return image }
        guard opacity >= 0.999 else {
            let group = drawCamera(frame, on: CIImage.empty(), style: style, rect: rect, radius: radius, canvas: canvas,
                                   framing: framing, rim: rim, border: border, fillsEdges: fillsEdges, reach: reach, covers: covers)
            return withOpacity(group.cropped(to: CGRect(origin: .zero, size: canvas)), opacity).composited(over: image)
        }
        let short = min(canvas.width, canvas.height)

        // Aspect-fill the camera image into the bubble.
        var cam = frame
        let fe = cam.extent
        guard fe.width > 0, fe.height > 0 else { return image }
        // Scaled up, a picture's outermost pixels fade out: a line along the
        // canvas when it fills it.
        if fillsEdges { cam = cam.clampedToExtent() }
        if style.mirror {
            cam = cam.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: fe.maxX + fe.minX, ty: 0))
        }
        let picture = pictureRect(of: fe.size, in: rect, style: style, framing: framing)
        let fill = picture.width / fe.width
        cam = cam.transformed(by: CGAffineTransform(translationX: -fe.minX, y: -fe.minY)
            .concatenating(CGAffineTransform(scaleX: fill, y: fill))
            .concatenating(CGAffineTransform(translationX: picture.minX, y: picture.minY)))
        if let covers {
            let whole = pictureRect(of: fe.size, in: CGRect(origin: .zero, size: canvas), style: style, framing: 0)
            cam = covers.transformed(by: mapping(whole, to: picture)).composited(over: cam)
        }
        let bubble = reach.map { person(cam, within: $0, from: rect, picture: picture) } ?? rounded(cam, to: rect, radius: radius)
        var output = image
        if style.shadow, rim > 0.001 {
            let isCutOut = style.background == .remove
            let shape = isCutOut ? tinted(bubble, .black, opacity: 0.45 * rim)
                : rounded(CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45 * rim)), to: rect, radius: radius)
            let blurred = shape.transformed(by: CGAffineTransform(translationX: 0, y: -short * 0.006))
                .applyingGaussianBlur(sigma: Double(short) * 0.012)
            output = blurred.composited(over: output)
        }
        guard style.background != .remove else { return bubble.composited(over: output) }
        // Thin light rim keeps the bubble readable on dark content.
        let width = CGFloat(style.borderWidth) * short / 1080 * border
        let edge = style.borderWidth > 0 ? width : max(1, short * 0.002)
        let ring = CIFilter.roundedRectangleGenerator()
        ring.extent = rect.insetBy(dx: -edge, dy: -edge)
        ring.radius = Float(radius + edge)
        ring.color = style.borderWidth > 0
            ? CIColor(red: style.borderColor.r, green: style.borderColor.g, blue: style.borderColor.b, alpha: style.borderColor.a)
            : CIColor(red: 1, green: 1, blue: 1, alpha: 0.35 * rim)
        if edge > 0.01, style.borderWidth > 0 || rim > 0.001, let ringImage = ring.outputImage {
            output = ringImage.composited(over: output)
        }
        return bubble.composited(over: output)
    }

    /// Where the whole camera picture lies so that `rect` shows the framed
    /// part of it (Core Image coordinates). Never leaves a gap in `rect`, and
    /// zooming in leaves the focus where it is.
    static func pictureRect(of size: CGSize, in rect: CGRect, style: VideoCameraStyle, framing: CGFloat = 1) -> CGRect {
        let zoom = 1 + (CGFloat(style.zoom) - 1) * framing
        let fill = max(rect.width / size.width, rect.height / size.height) * zoom
        let tw = size.width * fill, th = size.height * fill
        // The focus counts on the unmirrored picture, from its top left.
        let fx = style.mirror ? 1 - style.focus.x : style.focus.x, fy = 1 - style.focus.y
        let x = fx == 0.5 ? rect.midX - tw / 2 : rect.minX - (tw - rect.width) * fx
        let y = fy == 0.5 ? rect.midY - th / 2 : rect.minY - (th - rect.height) * fy
        return CGRect(x: x, y: y, width: tw, height: th)
    }

    // MARK: Keystrokes

    /// A keystroke label inside the recording's part of the canvas, at the
    /// recording's size, and gone once the camera covers it.
    static func placeKeystroke(_ label: CIImage, opacity: CGFloat, position: VideoOverlayPosition, on image: CIImage,
                               pose: CameraPose, canvas: CGSize) -> CIImage {
        let area = pose.area, scale = pose.areaScale
        let margin = min(area.width, area.height) * 0.05
        let w = label.extent.width * scale, h = label.extent.height * scale
        let x = area.minX + margin + (area.width - w - 2 * margin) * position.anchor.x
        let yTop = area.minY + margin + (area.height - h - 2 * margin) * position.anchor.y
        let placed = label.transformed(by: CGAffineTransform(translationX: -label.extent.minX, y: -label.extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: x, y: canvas.height - yTop - h)))
        return withOpacity(placed, opacity * (1 - pose.fullness)).composited(over: image)
    }
}
