import Foundation

/// Plans a zoom at every marker, so that a take whose moments were marked
/// while recording needs one click. Pure: times are the movie's.
nonisolated enum MarkerZoomPlanner {
    struct Plan: Equatable {
        var start: Double
        var end: Double
        /// The first marker it shows. The camera goes to where the pointer was then.
        var marker: Double
    }

    /// The camera has arrived when the marked moment comes, and stays for a look.
    static let lead = 0.9, hold = 3.0
    /// Over before one could tell what it was for.
    static let shortest = 1.2

    /// `kept`, split where one take of a joined recording ends and the next begins.
    static func unbroken(_ kept: [(Double, Double)], joins: [Double]) -> [(Double, Double)] {
        kept.flatMap { stretch -> [(Double, Double)] in
            let inside = joins.filter { stretch.0 < $0 && $0 < stretch.1 }.sorted()
            return Array(zip([stretch.0] + inside, inside + [stretch.1]))
        }
    }

    /// - Parameters:
    ///   - kept: The stretches of the recording that play on without a cut or
    ///     a join. A zoom stays within one, so it never opens in mid-move.
    ///   - zooms: Those there are already. A marker inside one has its zoom.
    static func plans(at markers: [Double], kept: [(Double, Double)], zooms: [(Double, Double)]) -> [Plan] {
        var plans: [Plan] = []
        for marker in markers.sorted() {
            guard let stretch = kept.first(where: { $0.0 <= marker && marker < $0.1 }),
                  !zooms.contains(where: { $0.0 <= marker && marker < $0.1 }) else { continue }
            let from = zooms.reduce(stretch.0) { $1.1 <= marker ? max($0, $1.1) : $0 }
            let to = zooms.reduce(stretch.1) { $1.0 > marker ? min($0, $1.0) : $0 }
            var start = max(from, marker - lead), end = min(to, marker + hold)
            // Next to an edge it takes the time it lacks from the other side.
            if end - start < shortest { start = max(from, end - shortest) }
            if end - start < shortest { end = min(to, start + shortest) }
            guard end - start >= shortest - 0.000_001 else { continue }
            if let last = plans.last, start < last.end {
                // Moments close together share a zoom that follows the pointer
                // from one to the next, instead of moving out and in again.
                plans[plans.count - 1].end = max(last.end, end)
            } else {
                plans.append(Plan(start: start, end: end, marker: marker))
            }
        }
        return plans
    }
}
