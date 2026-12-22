import Foundation

/// Where timeline items may go: copies, items moved frame by frame, and the
/// cut between two moments. Pure.
nonisolated enum VideoItemPlacement {
    /// Items that meet within this are only touching.
    private static let touching = 0.0001

    // MARK: Copies

    /// On a lane whose items may not overlap: right after the original, or at
    /// the start of the next gap that is long enough.
    /// - Returns: Nil when there is no such gap before the recording ends.
    static func nextGap(after end: Double, length: Double, taken: [(Double, Double)], duration: Double) -> (Double, Double)? {
        var start = end
        for (from, to) in taken.sorted(by: { $0.0 < $1.0 }) where to > start + touching {
            if from - start >= length - touching { return (start, min(start + length, from)) }
            start = max(start, to)
        }
        return duration - start >= length - touching ? (start, min(start + length, duration)) : nil
    }

    /// Where items may overlap: right after the original. When the recording
    /// is over before the copy would be, it ends with the recording.
    static func after(_ end: Double, length: Double, duration: Double) -> (Double, Double) {
        let start = max(0, min(end, duration - length))
        return (start, min(start + length, duration))
    }

    // MARK: Moving

    /// How far an item can move towards `delta` until it meets one of `others`
    /// or an end of the recording.
    static func room(for delta: Double, from range: (Double, Double), others: [(Double, Double)], in limits: ClosedRange<Double>) -> Double {
        if delta > 0 {
            let end = others.map(\.0).filter { $0 >= range.1 - touching }.reduce(limits.upperBound, min)
            return min(delta, max(0, end - range.1))
        }
        let start = others.map(\.1).filter { $0 <= range.0 + touching }.reduce(limits.lowerBound, max)
        return max(delta, min(0, start - range.0))
    }

    // MARK: Cutting

    /// The cut between two moments, in either order, within the trim. Cuts it
    /// touches become part of it: two that overlap couldn't be told apart.
    /// - Returns: Nil when there is nothing to cut.
    static func cut(from a: Double, to b: Double, over cuts: [(Double, Double)], in trim: ClosedRange<Double>,
                    shortest: Double) -> (Double, Double)? {
        var start = max(trim.lowerBound, min(a, b)), end = min(trim.upperBound, max(a, b))
        guard end - start >= shortest - touching else { return nil }
        // One that is swallowed can reach the next.
        while let cut = cuts.first(where: { $0.0 <= end && $0.1 >= start && ($0.0 < start || $0.1 > end) }) {
            start = min(start, cut.0)
            end = max(end, cut.1)
        }
        return (start, end)
    }
}
