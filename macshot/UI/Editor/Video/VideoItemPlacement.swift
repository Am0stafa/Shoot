import Foundation

/// Where a copy of a timeline item goes. Pure.
nonisolated enum VideoItemPlacement {
    /// Items that meet within this are only touching.
    private static let touching = 0.0001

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
}
