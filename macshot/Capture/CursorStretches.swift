import CoreGraphics
import Foundation

/// A piece of a movie whose pointer data belongs together: a whole take, or
/// one take of a joined one. Nothing reaches from one stretch into the next.
/// The pointer starts again where the next take had it, and a click's ripple
/// and a key's label end with the picture they were made on.
nonisolated struct CursorStretch: Equatable, Sendable {
    /// Seconds into the movie.
    let start: Double
    /// Where the next stretch starts; infinite for the last one.
    let end: Double
    let cursorHiddenInVideo: Bool
    let overlaysInTelemetry: Bool
    /// Video pixels per screen point.
    let pixelsPerPoint: CGFloat
}

nonisolated extension CursorRecording {
    /// A time this little before a cut is the next take's: it went through
    /// several clocks on its way here. No movie has frames this close.
    static let cutTolerance = 0.001

    /// The takes of a joined recording, or the whole recording as one.
    var stretches: [CursorStretch] {
        let whole = CursorStretch(start: 0, end: .infinity, cursorHiddenInVideo: header.cursorHiddenInVideo,
                                  overlaysInTelemetry: header.overlaysInTelemetry, pixelsPerPoint: pixelsPerPoint)
        var parts: [CursorTelemetry.Part] = []
        for part in (header.parts ?? []).filter({ $0.start.isFinite && $0.start >= 0 }).sorted(by: { $0.start < $1.start }) {
            if let last = parts.last, part.start - last.start <= Self.cutTolerance { continue }
            parts.append(part)
        }
        guard let first = parts.first else { return [whole] }
        if first.start > Self.cutTolerance {
            // Nothing is known about what comes before: it is left as it is.
            parts.insert(CursorTelemetry.Part(start: 0, cursorHiddenInVideo: false, overlaysInTelemetry: false), at: 0)
        }
        return parts.indices.map { index in
            let part = parts[index]
            let scale = part.pixelsPerPoint.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil }
            return CursorStretch(start: part.start, end: index + 1 < parts.count ? parts[index + 1].start : .infinity,
                                 cursorHiddenInVideo: part.cursorHiddenInVideo,
                                 overlaysInTelemetry: part.overlaysInTelemetry, pixelsPerPoint: scale ?? pixelsPerPoint)
        }
    }

    /// What was recorded in one stretch, on the same clock, as a recording of
    /// its own.
    func recorded(in stretch: CursorStretch) -> CursorRecording {
        let from = stretch.start - Self.cutTolerance, to = stretch.end - Self.cutTolerance
        func covers(_ time: Double) -> Bool { time >= from && time < to }
        var header = header
        header.parts = nil
        header.cursorHiddenInVideo = stretch.cursorHiddenInVideo
        header.overlaysInTelemetry = stretch.overlaysInTelemetry
        if stretch.pixelsPerPoint > 0 {
            header.sourcePointSize = CGSize(width: header.pixelSize.width / stretch.pixelsPerPoint,
                                            height: header.pixelSize.height / stretch.pixelsPerPoint)
        }
        var part = CursorRecording(header: header)
        let samples = Self.range(of: times, from: from, to: to)
        part.times = Array(times[samples])
        part.xs = Array(xs[samples])
        part.ys = Array(ys[samples])
        part.clicks = clicks.filter { covers($0.time) }
        part.keys = keys.filter { covers($0.time) }
        let changes = Self.range(of: shapeTimes, from: from, to: to)
        part.shapeTimes = Array(shapeTimes[changes])
        part.shapeIDs = Array(shapeIDs[changes])
        part.shapes = shapes
        part.hasStartAnchor = hasStartAnchor
        return part
    }

    /// Whether the pointer was recorded in a stretch at all.
    func hasPointer(in stretch: CursorStretch) -> Bool {
        !Self.range(of: times, from: stretch.start - Self.cutTolerance, to: stretch.end - Self.cutTolerance).isEmpty
    }

    /// Whether the editor draws the pointer anywhere: it was recorded there,
    /// and the picture doesn't show it already.
    var drawsPointer: Bool { stretches.contains { $0.cursorHiddenInVideo && hasPointer(in: $0) } }
    /// Whether the editor draws clicks and keystrokes anywhere.
    var drawsOverlays: Bool { stretches.contains(where: \.overlaysInTelemetry) }
    /// Whether the picture itself shows the pointer anywhere.
    var showsPointerInPicture: Bool { stretches.contains { !$0.cursorHiddenInVideo } }
    /// Whether the picture itself shows clicks and keystrokes anywhere.
    var showsOverlaysInPicture: Bool { stretches.contains { !$0.overlaysInTelemetry } }

    /// The indices of sorted `times` in `from..<to`.
    private static func range(of times: [Double], from: Double, to: Double) -> Range<Int> {
        func firstIndex(notBefore limit: Double) -> Int {
            var low = 0, high = times.count
            while low < high {
                let middle = (low + high) / 2
                if times[middle] < limit { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = firstIndex(notBefore: from)
        return start..<max(start, firstIndex(notBefore: to))
    }
}

// MARK: - Smoothed motion

nonisolated extension CursorTrack {
    /// One take's motion in a joined recording; no track where its pointer
    /// wasn't recorded.
    struct Stretch: Sendable {
        let start: Double
        let track: CursorTrack?
    }

    /// The motion of the take that `t` falls into: this track itself, unless
    /// the recording was joined.
    func track(at t: Double) -> CursorTrack? {
        guard let first = stretches.first else { return self }
        return (stretches.last { $0.start <= t + CursorRecording.cutTolerance } ?? first).track
    }
}

nonisolated extension CursorMotion {
    /// Smooths every take of a joined recording for itself: the pointer
    /// doesn't glide from where one take ended to where the next one began.
    static func joinedTrack(from recording: CursorRecording, smoothing: Double,
                            isCancelled: () -> Bool) -> CursorTrack? {
        var stretches: [CursorTrack.Stretch] = []
        for stretch in recording.stretches {
            let part = recording.recorded(in: stretch)
            var track: CursorTrack?
            if !part.isEmpty {
                track = buildTrack(from: part, smoothing: smoothing, isCancelled: isCancelled)
                if track == nil { return nil }
            }
            stretches.append(CursorTrack.Stretch(start: stretch.start, track: track))
        }
        var joined = CursorTrack(start: 0, interval: 1 / outputRate, xs: [], ys: [], rawTimes: recording.times,
                                 rawXs: recording.xs, rawYs: recording.ys, burstStarts: [], burstEnds: [])
        joined.stretches = stretches
        return joined
    }
}

// MARK: - What is drawn

nonisolated extension VideoCursorLayer {
    /// What draws the pointer in one take of a joined recording. There is
    /// none where the picture already shows a pointer, or where the take
    /// recorded none.
    struct Stretch {
        let start: Double
        let layer: VideoCursorLayer?
    }

    /// The layer that draws the pointer at `t`: this one, unless the
    /// recording was joined.
    func layer(at t: Double) -> VideoCursorLayer? {
        guard let first = stretches.first else { return self }
        return (stretches.last { $0.start <= t + CursorRecording.cutTolerance } ?? first).layer
    }

    /// Gives every take of a joined recording a layer of its own, with its own
    /// motion, clicks and keys. Call it before the layer is handed out.
    func divide(into recording: CursorRecording) {
        let parts = recording.stretches
        guard parts.count > 1 else { return }
        let drawn = parts.map { $0.cursorHiddenInVideo ? track.track(at: $0.start) : nil }
        // A loop ends where it starts, which can be in another take. Where no
        // pointer is drawn at its start, there is nowhere to glide to.
        var home: CGPoint?
        if let range = loopRange, let index = parts.lastIndex(where: { $0.start <= range.lowerBound + CursorRecording.cutTolerance }) {
            home = drawn[index]?.position(at: range.lowerBound)
        }
        stretches = zip(parts, drawn).map { part, track in
            guard let track, !track.isEmpty else { return Stretch(start: part.start, layer: nil) }
            let own = recording.recorded(in: part)
            let layer = VideoCursorLayer(track: track, shapeTimes: own.shapeTimes, shapeIDs: own.shapeIDs,
                                         sprites: sprites, fallback: fallback, style: style,
                                         pixelsPerPoint: part.pixelsPerPoint,
                                         clicks: own.clicks.filter { $0.button != .other },
                                         keyTimes: own.keys.map(\.time), rippleSprite: rippleSprite,
                                         ringSprite: ringSprite, pulseSprite: pulseSprite,
                                         loopRange: home == nil ? nil : loopRange)
            layer.loopHome = home
            return Stretch(start: part.start, layer: layer)
        }
    }
}

nonisolated extension KeystrokeTimeline {
    /// The labels of a recording. A take of a joined one that has its
    /// keystrokes in the picture already gets none, and a label never stays
    /// over the next take.
    static func labels(of recording: CursorRecording, shortcutsOnly: Bool) -> [Label] {
        let stretches = recording.stretches
        guard stretches.count > 1 else { return labels(from: recording.keys, shortcutsOnly: shortcutsOnly) }
        return stretches.filter(\.overlaysInTelemetry).flatMap { stretch in
            labels(from: recording.recorded(in: stretch).keys, shortcutsOnly: shortcutsOnly).compactMap { label in
                let end = min(label.end, stretch.end)
                return end > label.start ? Label(start: label.start, end: end, text: label.text) : nil
            }
        }
    }
}
