import CoreGraphics

/// How the webcam is shown. The bubble, or no camera at all, is the
/// project's own look; the others come from `VideoCameraLayoutSegment`s.
nonisolated enum CameraLook: Hashable, Sendable {
    case bubble
    case hidden
    case fullScreen
    /// `leads`: the camera is left of the recording, or above it in a tall
    /// canvas. `split` is the camera's share of the space.
    case sideBySide(leads: Bool, split: CGFloat)

    var isSideBySide: Bool {
        if case .sideBySide = self { return true }
        return false
    }
}

/// Which look the webcam has at a moment, and how far it has moved into it.
///
/// A pure function of source time, like zooms, so scrubbing, playback and
/// every export agree. Moves are timed on the recording *without its cuts*:
/// a layout whose start was cut out moves in right after the seam instead of
/// jumping there, and two layouts that a cut brings together flow into each
/// other.
nonisolated struct CameraLayoutPath: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        var start: Double
        var end: Double
        var look: CameraLook
        /// Seconds of the move into the layout, and out of it.
        var transition: Double
    }

    /// `weight` of the way from one look to the other.
    struct State: Equatable, Sendable {
        var from: CameraLook
        var to: CameraLook
        var weight: CGFloat

        static func settled(_ look: CameraLook) -> State { State(from: look, to: look, weight: 1) }
        var isSettled: Bool { from == to }
        func involves(_ look: CameraLook) -> Bool { from == look || to == look }
    }

    private struct Stretch: Equatable, Sendable {
        /// Seconds of recording that are kept before the layout starts and ends.
        var start: Double
        var end: Double
        var look: CameraLook
        /// Where the move into the layout comes from, and how long it takes.
        var before: CameraLook
        var rampIn: Double
        /// Seconds of the move back to the project's own look.
        var rampOut: Double
        /// The edit ends with this layout: its last frame still shows it.
        var closesEdit: Bool
    }

    /// Layouts closer than this are meant to touch.
    static let touchingGap: Double = 0.05
    /// A layout this close to the start or end of the edit opens or closes it.
    static let edgeSlack: Double = 1.0 / 30

    let rest: CameraLook
    private let stretches: [Stretch]
    private let cuts: [ClosedRange<Double>]

    /// - Parameters:
    ///   - rest: The camera's look outside of layouts.
    ///   - cuts: Source ranges removed from the edit.
    ///   - trim: Source range the edit plays. A layout that opens or closes
    ///     it is there from the first frame, or up to the last.
    ///   - camera: Source range the camera recorded; layouts end with it.
    init(segments: [Segment], rest: CameraLook, cuts rawCuts: [ClosedRange<Double>] = [],
         trim: ClosedRange<Double>, camera: ClosedRange<Double>? = nil) {
        let cuts = Self.merged(rawCuts)
        self.rest = rest
        self.cuts = cuts
        let opening = Self.kept(trim.lowerBound, cuts: cuts), closing = Self.kept(trim.upperBound, cuts: cuts)
        var result: [Stretch] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            guard segment.start.isFinite, segment.end.isFinite, segment.transition.isFinite else { continue }
            // Without camera frames there is nothing to lay out: the camera
            // moves back in time, and one that starts late appears in place.
            let from = max(segment.start, camera?.lowerBound ?? segment.start)
            let to = min(segment.end, camera?.upperBound ?? segment.end)
            guard to > from else { continue }
            var start = Self.kept(from, cuts: cuts)
            var end = Self.kept(to, cuts: cuts)
            var joins = false
            if let last = result.last, start - last.end < Self.touchingGap {
                start = last.end
                joins = true
            }
            if abs(start - opening) < Self.edgeSlack, !joins { start = min(start, opening) }
            if abs(end - closing) < Self.edgeSlack { end = max(end, closing) }
            guard end - start > 0.001 else { continue }
            let before = joins ? result[result.count - 1].look : rest
            let ramp = min(max(0, segment.transition), (end - start) / 2)
            let opensEdit = start <= opening && opening < end
            let closesEdit = start < closing && closing <= end
            let appears = from > segment.start && !joins
            if joins { result[result.count - 1].rampOut = 0 }
            result.append(Stretch(start: start, end: end, look: segment.look, before: before,
                                  rampIn: opensEdit || appears || before == segment.look ? 0 : ramp,
                                  rampOut: closesEdit || rest == segment.look ? 0 : ramp,
                                  closesEdit: closesEdit))
        }
        stretches = result
    }

    var isEmpty: Bool { stretches.isEmpty }

    /// Every look the path ever shows.
    var looks: Set<CameraLook> { Set(stretches.map(\.look)).union([rest]) }

    /// `nil` while the camera has its own look.
    func state(at time: Double) -> State? {
        guard time.isFinite, !stretches.isEmpty else { return nil }
        let t = Self.kept(time, cuts: cuts)
        guard let stretch = stretches.last(where: { $0.start <= t }),
              t < stretch.end || (stretch.closesEdit && t <= stretch.end + 0.001) else { return nil }
        if t - stretch.start < stretch.rampIn {
            return state(from: stretch.before, to: stretch.look, progress: (t - stretch.start) / stretch.rampIn)
        }
        if stretch.end - t < stretch.rampOut {
            return state(from: rest, to: stretch.look, progress: (stretch.end - t) / stretch.rampOut)
        }
        return stretch.look == rest ? nil : .settled(stretch.look)
    }

    /// The look in effect at a source time, also while the camera is still on
    /// its way into it.
    func look(at time: Double) -> CameraLook {
        guard time.isFinite else { return rest }
        // What starts with a layout belongs to it, however the times were rounded.
        let t = Self.kept(time, cuts: cuts) + 0.001
        return stretches.last { $0.start <= t && t < $0.end }?.look ?? rest
    }

    private func state(from: CameraLook, to: CameraLook, progress: Double) -> State? {
        let weight = CameraPathBuilder.smootherstep(progress)
        if weight <= 0 { return from == rest ? nil : .settled(from) }
        if weight >= 1 { return to == rest ? nil : .settled(to) }
        return State(from: from, to: to, weight: CGFloat(weight))
    }

    // MARK: Time without cuts

    private static func merged(_ cuts: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, cut.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, cut.upperBound)
            } else {
                result.append(cut)
            }
        }
        return result
    }

    /// Seconds of recording kept before source `time`.
    private static func kept(_ time: Double, cuts: [ClosedRange<Double>]) -> Double {
        var result = time
        for cut in cuts where cut.lowerBound < time {
            result -= min(time, cut.upperBound) - cut.lowerBound
        }
        return result
    }
}
