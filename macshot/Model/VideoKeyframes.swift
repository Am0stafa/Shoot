import Foundation
import CoreGraphics

/// The animatable spatial state of a drawing or overlay: a translation in
/// content-normalized units (top-left origin), a uniform scale and a rotation
/// (radians, clockwise on screen) about the item's own pivot, and an opacity
/// multiplier.
nonisolated struct VideoTransformValue: Equatable, Sendable {
    var offset: CGPoint = .zero
    var scale: Double = 1
    var rotation: Double = 0
    var opacity: Double = 1

    static let identity = VideoTransformValue()
}

/// One keyframe. `time` is seconds from the start of the segment it belongs
/// to, on that segment's own clock (source clock for drawings, output clock
/// for overlays). `easing` shapes the motion from this keyframe to the next.
nonisolated struct VideoKeyframe: Codable, Equatable, Sendable {

    enum Easing: String, Codable, CaseIterable, Sendable {
        case linear, easeIn, easeOut, easeInOut, hold
    }

    var id: UUID
    var time: Double
    var value: VideoTransformValue
    var easing: Easing { didSet { if easing != oldValue { easedFrom = 0; easedTo = 1 } } }
    /// The part of `easing` this motion has left, 0…1. A trim that cuts into a
    /// motion keeps the rest of its curve, so what is left still moves as it did.
    private(set) var easedFrom = 0.0, easedTo = 1.0

    init(id: UUID = UUID(), time: Double, value: VideoTransformValue, easing: Easing = .easeInOut) {
        self.id = id
        self.time = time
        self.value = value
        self.easing = easing
    }

    private enum CodingKeys: String, CodingKey {
        case id, time, offset, scale, rotation, opacity, easing, easedFrom, easedTo
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        let t = c.decode(.time, or: 0.0)
        time = t.isFinite ? max(0, t) : 0
        let offset = c.decode(.offset, or: CGPoint.zero)
        let scale = c.decode(.scale, or: 1.0), rotation = c.decode(.rotation, or: 0.0), opacity = c.decode(.opacity, or: 1.0)
        value = VideoTransformValue(
            offset: offset.x.isFinite && offset.y.isFinite ? offset : .zero,
            scale: scale.isFinite ? min(VideoKeyframes.maxScale, max(VideoKeyframes.minScale, scale)) : 1,
            rotation: rotation.isFinite ? rotation : 0,
            opacity: opacity.isFinite ? min(1, max(0, opacity)) : 1)
        easing = c.decode(.easing, or: .easeInOut)
        let from = VideoProjectLimits.unit(c.decode(.easedFrom, or: 0.0)), to = VideoProjectLimits.unit(c.decode(.easedTo, or: 1.0))
        if from < to { (easedFrom, easedTo) = (from, to) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(time, forKey: .time)
        try c.encode(value.offset, forKey: .offset)
        try c.encode(value.scale, forKey: .scale)
        try c.encode(value.rotation, forKey: .rotation)
        try c.encode(value.opacity, forKey: .opacity)
        try c.encode(easing, forKey: .easing)
        if easedFrom > 0 { try c.encode(easedFrom, forKey: .easedFrom) }
        if easedTo < 1 { try c.encode(easedTo, forKey: .easedTo) }
    }

    /// Keeps only the part of the motion between two moments on the way to
    /// the next keyframe, 0…1.
    fileprivate mutating func keepMotion(from: Double = 0, to: Double = 1) {
        let whole = easedTo - easedFrom
        (easedFrom, easedTo) = (easedFrom + whole * from, easedFrom + whole * to)
    }
}

/// Pure keyframe sampling, shared by the renderer (off the main actor), the
/// stage and the inspector so every view of the timeline agrees.
nonisolated enum VideoKeyframes {
    static let minScale: Double = 0.1
    static let maxScale: Double = 10
    /// Keyframes closer than this (seconds) are the same keyframe.
    static let timeTolerance: Double = 1.0 / 120

    /// Value at segment-local `time`. Before the first keyframe the first
    /// value holds; after the last, the last holds. `keyframes` need not be
    /// sorted. Nil when there are none (the item is not animated).
    static func sample(_ keyframes: [VideoKeyframe], at time: Double) -> VideoTransformValue? {
        guard !keyframes.isEmpty else { return nil }
        let sorted = keyframes.sorted { $0.time < $1.time }
        guard time.isFinite, time > sorted[0].time else { return sorted[0].value }
        guard let nextIndex = sorted.firstIndex(where: { $0.time > time }) else { return sorted[sorted.count - 1].value }
        let a = sorted[nextIndex - 1], b = sorted[nextIndex]
        let span = b.time - a.time
        guard span > 0 else { return b.value }
        let p = ease(a.easing, (time - a.time) / span, from: a.easedFrom, to: a.easedTo)
        return interpolate(a.value, b.value, p)
    }

    static func ease(_ easing: VideoKeyframe.Easing, _ x: Double) -> Double {
        let t = min(1, max(0, x))
        switch easing {
        case .linear: return t
        case .easeIn: return t * t * t
        case .easeOut: return 1 - pow(1 - t, 3)
        case .easeInOut: return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        case .hold: return 0
        }
    }

    /// The part of the curve from `from` to `to`, stretched to run from 0 to 1.
    static func ease(_ easing: VideoKeyframe.Easing, _ x: Double, from: Double, to: Double) -> Double {
        let start = ease(easing, from), whole = ease(easing, to) - start
        // Only `hold` stays where it is.
        guard whole > 0 else { return 0 }
        return (ease(easing, from + (to - from) * min(1, max(0, x))) - start) / whole
    }

    static func interpolate(_ a: VideoTransformValue, _ b: VideoTransformValue, _ p: Double) -> VideoTransformValue {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * p }
        return VideoTransformValue(
            offset: CGPoint(x: mix(a.offset.x, b.offset.x), y: mix(a.offset.y, b.offset.y)),
            // Scale interpolates geometrically so zooming 1→4 passes 2 at the midpoint.
            scale: exp(mix(log(max(a.scale, minScale)), log(max(b.scale, minScale)))),
            rotation: mix(a.rotation, b.rotation),
            opacity: mix(a.opacity, b.opacity))
    }

    /// Sets the keyframe at `time` (within `timeTolerance`) to `value`, or
    /// inserts one. Returns the keyframes sorted by time.
    static func setting(_ value: VideoTransformValue, at time: Double, in keyframes: [VideoKeyframe]) -> [VideoKeyframe] {
        var result = keyframes
        if let i = result.firstIndex(where: { abs($0.time - time) <= timeTolerance }) {
            result[i].value = value
        } else {
            let easing = result.last(where: { $0.time < time })?.easing ?? .easeInOut
            result.append(VideoKeyframe(time: max(0, time), value: value, easing: easing))
        }
        return result.sorted { $0.time < $1.time }
    }

    /// The keyframes of the part of an item from `start` to `end`, in seconds
    /// from where it used to begin; from the new beginning in the result. What
    /// is left of the item moves exactly as it did: where a motion is cut, the
    /// keyframe beyond the cut moves onto it, with the value shown there.
    /// Keyframes used to be dropped with what was cut off, and the item stood
    /// still, or jumped, for the rest of the motion.
    static func trimmed(_ keyframes: [VideoKeyframe], from start: Double = 0, to end: Double) -> [VideoKeyframe] {
        var keys = keyframes.sorted { $0.time < $1.time }
        if let beyond = keys.firstIndex(where: { $0.time > end + timeTolerance }) {
            keys.removeSubrange((beyond + 1)...)
            if let last = keys.dropLast().last, last.time >= end - timeTolerance {
                keys.removeLast()
            } else {
                let shown = sample(keys, at: end)
                if beyond > 0 {
                    let previous = keys[beyond - 1].time
                    keys[beyond - 1].keepMotion(to: (end - previous) / (keys[beyond].time - previous))
                }
                keys[beyond].value = shown ?? keys[beyond].value
                keys[beyond].time = end
            }
        }
        if let before = keys.lastIndex(where: { $0.time < start - timeTolerance }) {
            keys.removeSubrange(..<before)
            if keys.count > 1, keys[1].time <= start + timeTolerance {
                keys.removeFirst()
            } else {
                let shown = sample(keys, at: start)
                if keys.count > 1 {
                    keys[0].keepMotion(from: (start - keys[0].time) / (keys[1].time - keys[0].time))
                }
                keys[0].value = shown ?? keys[0].value
                keys[0].time = start
            }
        }
        for i in keys.indices { keys[i].time = max(0, keys[i].time - start) }
        return keys
    }

    /// Keyframes decoded from a segment. One past its end still shapes the
    /// motion before it: exports work on a decoded copy, and must show what the
    /// preview shows.
    static func clamped(_ keyframes: [VideoKeyframe], duration: Double) -> [VideoKeyframe] {
        trimmed(keyframes, to: duration)
    }
}
