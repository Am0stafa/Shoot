import AVFoundation

/// The pictures along the timeline's clip. Only what is on screen is loaded,
/// from the middle outwards and as dense as it is drawn there, so an hour-long
/// recording shows the right pictures at any zoom as soon as a short one does.
/// Until they are there, the closest ones already loaded stand in.
@MainActor
final class TimelineThumbnails {
    /// Pictures kept besides the few of the whole recording: some screens full.
    static let limit = 240
    /// Loaded at a time. What the user scrolled to meanwhile comes next.
    private static let batch = 6

    private let generator: AVAssetImageGenerator
    private let lease: TemporaryMediaLease
    private let duration: Double
    private let onChange: () -> Void

    /// In time order. `step` is the distance they were loaded at, `shown` the
    /// moment of the frame that came for `time`.
    private var pictures: [(time: Double, step: Double, shown: Double, image: CGImage)] = []
    private var pending: Set<Double> = []
    /// Moments without a frame close by, as in a stretch where nothing moved:
    /// the frame that shows there is looked up exactly.
    private var still: Set<Double> = []
    /// Moments that gave no picture even then.
    private var unavailable: Set<Double> = []
    /// The times drawn on screen, and the distance between their pictures.
    private var visible: [Double] = []
    private var step = 1.0

    var count: Int { pictures.count }

    /// - Parameter onChange: Another picture is there to draw.
    init(asset: AVAsset, lease: TemporaryMediaLease, duration: Double, onChange: @escaping () -> Void) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        self.lease = lease
        self.duration = duration
        self.onChange = onChange
    }

    func cancel() {
        visible = []
        generator.cancelAllCGImageGeneration()
    }

    /// The loaded picture closest to `time`.
    func picture(at time: Double) -> CGImage? { frame(at: time)?.image }

    /// The same with the moment it was asked for and the one of the frame that
    /// came, which can be a second or two away.
    func frame(at time: Double) -> (image: CGImage, time: Double, shown: Double)? {
        guard !pictures.isEmpty else { return nil }
        var low = 0, high = pictures.count - 1
        while low < high {
            let middle = (low + high) / 2
            if pictures[middle].time < time { low = middle + 1 } else { high = middle }
        }
        if low > 0, abs(pictures[low - 1].time - time) < abs(pictures[low].time - time) { low -= 1 }
        return (pictures[low].image, pictures[low].time, pictures[low].shown)
    }

    /// Loads what is missing of the pictures drawn at `times`, which is
    /// everything on screen. They are `spacing` seconds apart there and
    /// `size` pixels large.
    func load(_ times: [Double], spacing: Double, size: CGSize) {
        visible = times
        step = TimelineThumbnailPlan.step(duration: duration, spacing: spacing)
        guard !pending.isEmpty else {
            generator.maximumSize = size
            loadNext()
            return
        }
        // All of what is being loaded was scrolled away.
        if pending.isDisjoint(with: missing()) { generator.cancelAllCGImageGeneration() }
    }

    private func missing() -> [Double] {
        TimelineThumbnailPlan.missing(for: visible, step: step, duration: duration, loaded: pictures.map(\.time))
            .filter { !unavailable.contains($0) }
    }

    private func loadNext() {
        guard pending.isEmpty else { return }
        let missing = missing()
        guard let next = missing.first else { return }
        let isStill = still.contains(next)
        let moments = missing.filter { still.contains($0) == isStill }.prefix(Self.batch)
        pending = Set(moments)
        let step = step
        // The closest keyframe will do, which is quick to read, unless it is
        // so far off that the picture would mislead.
        let tolerance = isStill ? .zero : CMTime(seconds: min(2, step / 2), preferredTimescale: TimelineThumbnailPlan.timescale)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = moments.map { NSValue(time: TimelineThumbnailPlan.time(of: $0)) }
        generator.generateCGImagesAsynchronously(forTimes: times) { [weak self, lease] requested, image, actual, result, _ in
            withExtendedLifetime(lease) {}
            let shown = actual.isNumeric ? actual.seconds : requested.seconds
            DispatchQueue.main.async { self?.received(image, for: requested.seconds, shown: shown, step: step, failed: result == .failed) }
        }
    }

    private func received(_ image: CGImage?, for time: Double, shown: Double, step: Double, failed: Bool) {
        pending.remove(time)
        if let image {
            pictures.insert((time, step, shown, image), at: pictures.firstIndex { $0.time > time } ?? pictures.count)
            makeRoom()
            onChange()
        } else if failed, !still.insert(time).inserted {
            unavailable.insert(time)
        }
        if pending.isEmpty { loadNext() }
    }

    /// Lets go of the pictures farthest from what is on screen. The ones of
    /// the whole recording stay: they stand in wherever the user goes next.
    private func makeRoom() {
        let coarse = duration / 32
        let fine = pictures.filter { $0.step < coarse }.map(\.time)
        // Never fewer than are on screen, or they would push each other out.
        let extra = fine.count - max(Self.limit, visible.count)
        guard extra > 0, let first = visible.min(), let last = visible.max() else { return }
        let middle = (first + last) / 2
        let farthest = Set(fine.sorted { abs($0 - middle) > abs($1 - middle) }.prefix(extra))
        pictures.removeAll { $0.step < coarse && farthest.contains($0.time) }
    }
}

/// Which moments of a recording the timeline needs pictures of.
nonisolated enum TimelineThumbnailPlan {
    /// Moments are whole ticks of it, so they survive the trip through
    /// `CMTime` unchanged.
    static let timescale: CMTimeScale = 600_000

    /// Seconds between two pictures: the recording's length halved until it
    /// is no more than `spacing`. A little more or less zoom then asks for
    /// the same moments.
    static func step(duration: Double, spacing: Double) -> Double {
        guard duration > 0, spacing > 0, spacing.isFinite else { return max(duration, 1) }
        var step = duration
        while step > spacing, step > 0.02 { step /= 2 }
        return step
    }

    static func time(of moment: Double) -> CMTime {
        CMTime(value: CMTimeValue((moment * Double(timescale)).rounded()), timescale: timescale)
    }

    /// The moment whose picture stands for `time`: the middle of its step.
    static func moment(for time: Double, step: Double, duration: Double) -> Double {
        let last = max(0, (duration / step).rounded() - 1)
        let index = min(last, max(0, (time / step).rounded(.down)))
        return ((index + 0.5) * step * Double(timescale)).rounded() / Double(timescale)
    }

    /// The moments still to load for pictures drawn at `times`, starting with
    /// the one in the middle of them.
    /// - Parameter loaded: Moments with a picture, in order.
    static func missing(for times: [Double], step: Double, duration: Double, loaded: [Double]) -> [Double] {
        guard duration > 0, let first = times.min(), let last = times.max() else { return [] }
        var seen = Set<Double>()
        return times.compactMap { time -> Double? in
            let time = min(max(time, 0), duration)
            let next = loaded.partitionPoint { $0 >= time }
            let near = [next - 1, next].contains { loaded.indices.contains($0) && abs(loaded[$0] - time) <= step / 2 + 0.000_01 }
            let moment = moment(for: time, step: step, duration: duration)
            return near || !seen.insert(moment).inserted ? nil : moment
        }.sorted { abs($0 - (first + last) / 2) < abs($1 - (first + last) / 2) }
    }
}

private nonisolated extension Array {
    /// The first index `condition` holds for; it must hold for all later ones.
    func partitionPoint(where condition: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if condition(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
