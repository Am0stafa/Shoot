import Foundation
import CoreGraphics

/// A timeline region that overlays screenshot-style annotations (arrows,
/// shapes, lines, numbers, text, …) on the video. The drawing is made with
/// the screenshot editor over a paused frame; this segment stores it and the
/// time range it is visible for.
///
/// `startTime`/`endTime` are seconds on the source-asset clock, like every
/// other segment. The annotations are stored in `canvasSize` points with the
/// AppKit bottom-left origin the editor draws in; `canvasSize` has the aspect
/// ratio of the upright source video, so a canvas point maps to the content
/// with `contentRect(forCanvas:)`. Drawings follow the content through crop
/// and zoom, exactly like text boxes.
final class VideoAnnotationSegment: Codable {

    /// How each annotation enters or leaves. `draw` traces strokes on (lines,
    /// arrows, freehand, shape outlines); tools with nothing to trace pop.
    /// Exits play the same motion in reverse.
    enum Animation: String, Codable, CaseIterable {
        case none, fade, pop, draw, slide, wipe
    }

    static let minDuration: Double = 0.3
    static let defaultDuration: Double = 3.0
    static let defaultFade: Double = 0.2
    /// Entrance length for new drawings; a draw-on needs longer than a fade.
    static let defaultEntranceDuration: Double = 0.5
    static let defaultStagger: Double = 0.25
    static let maxStagger: Double = 2
    /// Uniform scale range for the direct-manipulation stage transform.
    static let minScale: Double = 0.1
    static let maxScale: Double = 10

    var id: UUID
    var startTime: Double
    var endTime: Double
    /// Size of the editor canvas the annotations were drawn on, in points.
    var canvasSize: CGSize
    /// `AnnotationSerializer`-encoded `[Annotation]` in canvas points.
    var annotationData: Data
    /// Entrance and exit lengths in seconds (per annotation), whatever the
    /// animation. The names predate the animation presets.
    var fadeIn: Double
    var fadeOut: Double
    var entrance: Animation
    var exit: Animation
    /// Delay between consecutive annotations' entrances, in drawing order,
    /// so "1… 2… 3…" build up one at a time. Exits stay together.
    var stagger: Double
    /// Direct-manipulation transform applied to the whole drawing (every
    /// layer, together) on the stage/preview, on top of the geometry baked
    /// into `annotationData` itself. Non-destructive: re-editing the drawing
    /// bakes `offset` into the annotations and resets it to zero (see
    /// `VideoEditorWindowController.editAnnotation`), but `scale`/`rotation`
    /// stay as a segment-level transform. Content-normalized like a rect's
    /// origin (top-left), so it follows crop/zoom the same way.
    var offset: CGPoint
    /// Uniform scale about the drawing's pivot (the center of the union of
    /// its layers' tight content bounds). 1 = no change.
    var scale: Double
    /// Radians, clockwise as seen on screen. 0 = no rotation.
    var rotation: Double
    /// Animated transform over the segment (seconds from `startTime`, source
    /// clock). When present it replaces `offset`/`scale`/`rotation` and its
    /// opacity multiplies the drawing's.
    var keyframes: [VideoKeyframe] = []
    /// When the frame was taken that a loupe in the drawing shows a piece of. It stays
    /// when the drawing moves on the timeline. Nil: at its start.
    var pictureTime: Double?

    init(id: UUID = UUID(), startTime: Double, endTime: Double, canvasSize: CGSize,
         annotationData: Data, fadeIn: Double = defaultFade, fadeOut: Double = defaultFade,
         entrance: Animation = .fade, exit: Animation = .fade, stagger: Double = 0,
         offset: CGPoint = .zero, scale: Double = 1, rotation: Double = 0, pictureTime: Double? = nil) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.canvasSize = canvasSize
        self.annotationData = annotationData
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.entrance = entrance
        self.exit = exit
        self.stagger = Self.clampedStagger(stagger)
        self.offset = offset
        self.scale = Self.clampedScale(scale)
        self.rotation = rotation
        self.pictureTime = pictureTime
    }

    private enum CodingKeys: String, CodingKey {
        case id, startTime, endTime, canvasSize, annotationData, fadeIn, fadeOut, entrance, exit, stagger
        case offset, scale, rotation, keyframes, pictureTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        startTime = c.decode(.startTime, or: 0)
        endTime = c.decode(.endTime, or: 0)
        let size = c.decode(.canvasSize, or: CGSize.zero)
        canvasSize = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
            ? size : CGSize(width: 1920, height: 1080)
        annotationData = c.decode(.annotationData, or: Data())
        fadeIn = c.decode(.fadeIn, or: Self.defaultFade)
        fadeOut = c.decode(.fadeOut, or: Self.defaultFade)
        // Drawings saved before the presets existed keep their plain fades.
        entrance = c.decode(.entrance, or: .fade)
        exit = c.decode(.exit, or: .fade)
        stagger = Self.clampedStagger(c.decode(.stagger, or: 0))
        // Projects saved before the stage transform existed decode as
        // identity — unchanged appearance.
        let decodedOffset = c.decode(.offset, or: CGPoint.zero)
        offset = decodedOffset.x.isFinite && decodedOffset.y.isFinite ? decodedOffset : .zero
        scale = Self.clampedScale(c.decode(.scale, or: 1))
        let decodedRotation = c.decode(.rotation, or: 0.0)
        rotation = decodedRotation.isFinite ? decodedRotation : 0
        keyframes = VideoKeyframes.clamped(c.decode(.keyframes, or: [VideoKeyframe]()), duration: max(0, endTime - startTime))
        pictureTime = c.decodeOptional(.pictureTime)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(endTime, forKey: .endTime)
        try c.encode(canvasSize, forKey: .canvasSize)
        try c.encode(annotationData, forKey: .annotationData)
        try c.encode(fadeIn, forKey: .fadeIn)
        try c.encode(fadeOut, forKey: .fadeOut)
        try c.encode(entrance, forKey: .entrance)
        try c.encode(exit, forKey: .exit)
        try c.encode(stagger, forKey: .stagger)
        try c.encode(offset, forKey: .offset)
        try c.encode(scale, forKey: .scale)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(keyframes, forKey: .keyframes)
        try c.encodeIfPresent(pictureTime, forKey: .pictureTime)
    }

    /// The static transform as a keyframe value.
    var staticTransform: VideoTransformValue {
        VideoTransformValue(offset: offset, scale: scale, rotation: rotation, opacity: 1)
    }

    /// Transform at source time `t`: keyframed when animated, else static.
    func transform(at t: Double) -> VideoTransformValue {
        VideoKeyframes.sample(keyframes, at: t - startTime) ?? staticTransform
    }

    /// The box around a part of the drawing where the stage has put it at source time
    /// `t`. Normalized, like `pivot`, about which it is turned and enlarged.
    func place(of part: CGRect, about pivot: CGPoint, at t: Double) -> CGRect {
        let value = transform(at: t)
        // Turned in points: normalized, the canvas is as high as it is wide.
        let points = CGAffineTransform(scaleX: canvasSize.width, y: canvasSize.height)
        let from = pivot.applying(points), to = CGPoint(x: pivot.x + value.offset.x, y: pivot.y + value.offset.y).applying(points)
        let move = CGAffineTransform(translationX: -from.x, y: -from.y)
            .concatenating(CGAffineTransform(rotationAngle: value.rotation))
            .concatenating(CGAffineTransform(scaleX: value.scale, y: value.scale))
            .concatenating(CGAffineTransform(translationX: to.x, y: to.y))
        return part.applying(points.concatenating(move).concatenating(points.inverted()))
    }

    static func clampedStagger(_ s: Double) -> Double { s.isFinite ? min(maxStagger, max(0, s)) : 0 }
    static func clampedScale(_ s: Double) -> Double { s.isFinite ? min(maxScale, max(minScale, s)) : 1 }

    /// Converts a content-normalized offset (top-left, y-down — same
    /// convention as `contentRect(forCanvas:)`'s output) into a canvas-point
    /// delta (bottom-left, y-up) for `canvasSize` — the inverse of that
    /// mapping's translation part. Used by `editAnnotation` to bake `offset`
    /// into the annotations (via `Annotation.move(dx:dy:)`) before reopening
    /// the drawing editor, which only ever shows the annotations themselves.
    static func canvasDelta(forContentOffset offset: CGPoint, canvasSize: CGSize) -> CGPoint {
        CGPoint(x: offset.x * canvasSize.width, y: -offset.y * canvasSize.height)
    }

    /// Whether the stage transform differs from identity — drives whether
    /// "Reset Transform" is worth showing as enabled.
    var hasTransform: Bool { offset != .zero || abs(scale - 1) > 0.0001 || rotation != 0 }

    var duration: Double { max(0, endTime - startTime) }

    /// Decoded drawing. Fresh instances on every call; callers own them.
    var annotations: [Annotation] { AnnotationSerializer.decode(annotationData) ?? [] }

    /// `annotations` as a drawing stores them. It has no image of its own, so a
    /// loupe brings along what its lens shows.
    static func data(for annotations: [Annotation]) -> Data? { AnnotationSerializer.encode(annotations, loupePictures: true) }

    func opacity(at t: Double) -> CGFloat {
        VideoEffectTiming.opacity(at: t, start: startTime, end: endTime, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    /// How long before its end it begins to leave.
    private var leaving: Double { exit == .none ? 0 : VideoEffectTiming.effectiveFade(fadeOut, duration: duration) }

    /// Source time at which every annotation has finished entering, or, when
    /// they take longer than that to come one by one, just before all leave. A
    /// freeze placed here holds the video while the whole drawing is shown.
    var holdTime: Double {
        let count = max(1, annotations.count)
        let entering = entrance == .none ? 0 : VideoEffectTiming.effectiveFade(fadeIn, duration: duration)
        return max(startTime, min(endTime - max(leaving, 0.001), startTime + stagger * Double(count - 1) + entering))
    }

    /// Whether all of it is on screen at source time `t`.
    func isWhole(at t: Double) -> Bool {
        t >= (entrance == .none ? startTime : holdTime) - 0.001 && t <= endTime - leaving
    }

    /// Canvas rect (points, bottom-left origin) → normalized content rect
    /// (top-left origin), the space `VideoSceneLayout` works in.
    func contentRect(forCanvas r: CGRect) -> CGRect {
        let w = max(canvasSize.width, 1), h = max(canvasSize.height, 1)
        return CGRect(x: r.minX / w, y: 1 - r.maxY / h, width: r.width / w, height: r.height / h)
    }

    /// Editor canvas for a source of `contentSize` pixels: Retina-sized
    /// recordings get point-sized canvases so default stroke widths and
    /// font sizes look the same as on a screenshot of the same screen.
    static func canvasSize(forContent contentSize: CGSize) -> CGSize {
        let scale: CGFloat = contentSize.height > 1440 ? 2 : 1
        return CGSize(width: max(1, (contentSize.width / scale).rounded()),
                      height: max(1, (contentSize.height / scale).rounded()))
    }

    /// Short timeline label, e.g. "Arrow" or "Arrow +2".
    var summary: String {
        let list = annotations
        guard let first = list.first else { return L("Annotation") }
        let name = Self.title(of: first.tool)
        return list.count > 1 ? "\(name) +\(list.count - 1)" : name
    }

    /// A tool's name as its shortcut setting shows it.
    private static func title(of tool: AnnotationTool) -> String {
        switch tool {
        case .pencil: return L("Pencil")
        case .line: return L("Line")
        case .arrow: return L("Arrow")
        case .rectangle, .filledRectangle: return L("Rectangle")
        case .ellipse: return L("Ellipse")
        case .marker: return L("Marker")
        case .text: return L("Text")
        case .number: return L("Number")
        case .stamp: return L("Stamp")
        case .pixelate: return L("Censor")
        case .blur: return L("Blur")
        case .measure: return L("Measure")
        case .loupe: return L("Loupe")
        case .highlight: return L("Highlight")
        case .moveArea: return L("Move Area")
        case .select, .translateOverlay, .crop, .colorSampler: return L("Annotation")
        }
    }
}
