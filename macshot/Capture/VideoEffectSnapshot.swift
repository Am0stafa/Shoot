import Foundation
import CoreGraphics

/// Shared by editor previews and immutable render instructions.
enum VideoEffectTiming {
    nonisolated static func effectiveFade(_ fade: Double, duration: Double) -> Double {
        guard duration.isFinite, duration > 0, fade.isFinite else { return 0 }
        return min(max(fade, 0), max(0, duration / 2 - 0.001))
    }

    /// How much of an effect shows at `time`. `end` belongs to what comes next:
    /// two texts placed back to back, or one that ends where a cut ends, never
    /// share a frame. Times get here through conversions between clocks, so a
    /// rounding error must not decide whether a frame counts.
    /// - Parameter coversEnd: Whether the frame exactly at `end` still shows the
    ///   effect. Censors do, so none ever uncovers something a frame early.
    nonisolated static func opacity(at time: Double, start: Double, end: Double,
                                    fadeIn: Double, fadeOut: Double, coversEnd: Bool = false) -> CGFloat {
        let slack = 0.000_001
        guard time.isFinite, start.isFinite, end.isFinite, end > start, time >= start - slack,
              coversEnd ? time <= end + slack : time < end - slack else { return 0 }
        let incoming = effectiveFade(fadeIn, duration: end - start)
        let outgoing = effectiveFade(fadeOut, duration: end - start)
        let progress: Double
        if incoming > 0, time - start < incoming {
            progress = (time - start) / incoming
        } else if outgoing > 0, end - time < outgoing {
            progress = (end - time) / outgoing
        } else {
            return 1
        }
        let x = CGFloat(max(0, min(1, progress)))
        return x * x * (3 - 2 * x)
    }
}

/// When a cover covers, in the recording's time (`VideoCoverFrames`).
struct CoverTimes: Sendable {
    let start: Double
    let end: Double
    /// Whether the frame that begins exactly at `end` is covered too. Not when that
    /// is the end of the last covered frame.
    var coversEnd = true

    nonisolated func opacity(at time: Double, fadeIn: Double = 0, fadeOut: Double = 0) -> CGFloat {
        VideoEffectTiming.opacity(at: time, start: start, end: end, fadeIn: fadeIn, fadeOut: fadeOut, coversEnd: coversEnd)
    }
}

/// Copies every field before a request leaves the main actor. No renderer
/// retains a mutable editor segment, even while the user drags its handles.
struct VideoZoomSnapshot: Sendable {
    let id: UUID
    let startTime: Double
    let endTime: Double
    let zoomLevel: CGFloat
    let center: CGPoint
    let fadeIn: Double
    let fadeOut: Double

    @MainActor init(_ segment: VideoZoomSegment) {
        id = segment.id
        startTime = segment.startTime
        endTime = segment.endTime
        zoomLevel = segment.zoomLevel
        center = segment.center
        fadeIn = segment.fadeIn
        fadeOut = segment.fadeOut
    }

    nonisolated func zoomLevel(at time: Double) -> CGFloat {
        let amount = VideoEffectTiming.opacity(at: time, start: startTime, end: endTime,
                                               fadeIn: fadeIn, fadeOut: fadeOut)
        return 1 + (zoomLevel - 1) * amount
    }

    nonisolated func translation(zoom: CGFloat, videoSize: CGSize) -> CGPoint {
        guard zoom > 1.0001 else { return .zero }
        let rawX = videoSize.width * (0.5 - center.x)
        let rawY = videoSize.height * (0.5 - center.y)
        let maxX = (zoom - 1) * videoSize.width / (2 * zoom)
        let maxY = (zoom - 1) * videoSize.height / (2 * zoom)
        return CGPoint(x: min(max(rawX, -maxX), maxX), y: min(max(rawY, -maxY), maxY))
    }
}

struct VideoCensorSnapshot: Sendable {
    let id: UUID
    let startTime: Double
    /// From when to when it covers.
    let covers: CoverTimes
    let endTime: Double
    let rect: CGRect
    let style: VideoCensorSegment.Style
    let fadeIn: Double
    let fadeOut: Double
    let path: VideoCensorPath?
    /// Covers something that was found or that it follows, so it has to be
    /// exactly as large as that. One the user has drawn is as it always was.
    let isExact: Bool

    @MainActor init(_ segment: VideoCensorSegment) {
        self.init(segment, covers: CoverTimes(start: segment.startTime, end: segment.endTime))
    }

    @MainActor init(_ segment: VideoCensorSegment, covers: CoverTimes) {
        id = segment.id
        startTime = segment.startTime
        self.covers = covers
        endTime = segment.endTime
        rect = segment.rect
        style = segment.style
        fadeIn = segment.fadeIn
        fadeOut = segment.fadeOut
        path = segment.path
        isExact = segment.path != nil || segment.finding != nil
    }

    nonisolated func opacity(at time: Double) -> CGFloat {
        covers.opacity(at: time, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    /// Where the cover is at a moment of the recording, normalized with a
    /// top-left origin.
    nonisolated func place(at time: Double) -> CGRect { path?.rect(at: time) ?? rect }

    /// The pixels to cover in a frame of `size` pixels, from its bottom-left
    /// corner. Whole ones, in pairs, for what was found: half a covered pixel
    /// shows half of what is under it, and two neighbours share their color in
    /// a movie.
    nonisolated func pixels(at time: Double, in size: CGSize) -> CGRect {
        let r = place(at: time)
        guard isExact else {
            return CGRect(x: r.minX * size.width, y: (1 - r.maxY) * size.height, width: r.width * size.width, height: r.height * size.height)
        }
        func pairs(_ low: CGFloat, _ high: CGFloat, _ length: CGFloat) -> (CGFloat, CGFloat) {
            // A hair of a pixel is a rounding error of the stored fraction.
            let from = ((low * length + 0.01) / 2).rounded(.down) * 2, to = ((high * length - 0.01) / 2).rounded(.up) * 2
            return (max(0, min(from, length - 2)), min(length, max(to, 2)))
        }
        let x = pairs(r.minX, r.maxX, size.width), y = pairs(r.minY, r.maxY, size.height)
        return CGRect(x: x.0, y: size.height - y.1, width: max(2, x.1 - x.0), height: max(2, y.1 - y.0))
    }

    /// The order to draw them in. A blur mixes what lies around its edge into
    /// the picture, so what must not be seen is painted over before anything
    /// is blurred. Covers without such a reason keep the order they had.
    nonisolated static func ordered(_ censors: [VideoCensorSnapshot]) -> [VideoCensorSnapshot] {
        let sorted = censors.sorted { $0.startTime < $1.startTime }
        return sorted.filter { $0.isExact && $0.style == .solid } + sorted.filter { !($0.isExact && $0.style == .solid) }
    }
}
