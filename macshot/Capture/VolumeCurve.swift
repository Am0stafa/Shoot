import Foundation

/// A volume that changes over time in straight lines: linear between its
/// points, held before the first and after the last. Two points at one time
/// are a jump: the earlier one counts up to that moment, the later one from it.
nonisolated struct VolumeCurve: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        var time: Double
        var value: Double
    }

    /// One straight stretch of a sound's volume.
    struct Ramp: Equatable, Sendable {
        var start: Double
        var end: Double
        var from: Double
        var to: Double
    }

    /// In time order.
    let points: [Point]

    init(_ points: [(Double, Double)]) {
        self.points = points.map { Point(time: $0.0, value: $0.1) }
    }

    init(_ ramps: [Ramp]) {
        points = ramps.flatMap { [Point(time: $0.start, value: $0.from), Point(time: $0.end, value: $0.to)] }
    }

    static func constant(_ value: Double) -> VolumeCurve { VolumeCurve([(0, value)]) }

    /// Rises over the first `fadeIn` seconds of `span` and falls over its last
    /// `fadeOut`. Fades longer than the span are shortened to it; overlapping
    /// ones multiply.
    static func fades(in fadeIn: Double, out fadeOut: Double, over span: ClosedRange<Double>) -> [VolumeCurve] {
        let length = span.upperBound - span.lowerBound
        guard length > 0 else { return [] }
        var curves: [VolumeCurve] = []
        if fadeIn > 0 {
            curves.append(VolumeCurve([(span.lowerBound, 0), (span.lowerBound + min(fadeIn, length), 1)]))
        }
        if fadeOut > 0 {
            curves.append(VolumeCurve([(span.upperBound - min(fadeOut, length), 1), (span.upperBound, 0)]))
        }
        return curves
    }

    /// The value from `time` on.
    func value(after time: Double) -> Double {
        value(at: time, next: firstIndex { $0.time > time })
    }

    /// The value up to `time`.
    func value(before time: Double) -> Double {
        value(at: time, next: firstIndex { $0.time >= time })
    }

    /// Interpolates between the point before `next` and `next` itself.
    private func value(at time: Double, next: Int) -> Double {
        guard next > 0 else { return points.first?.value ?? 1 }
        guard next < points.count else { return points[next - 1].value }
        let a = points[next - 1], b = points[next]
        guard b.time > a.time else { return b.value }
        return a.value + (b.value - a.value) * (time - a.time) / (b.time - a.time)
    }

    /// First point `condition` holds for; it must hold for all later ones too.
    private func firstIndex(where condition: (Point) -> Bool) -> Int {
        var low = 0, high = points.count
        while low < high {
            let middle = (low + high) / 2
            if condition(points[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// Largest deviation from the exact product that `product` allows. Far
    /// below anything audible (0.02 dB).
    private static let tolerance = 0.002

    /// What several volumes multiply to over `range`, as straight stretches
    /// that follow each other without gaps or overlaps. A stretch where more
    /// than one of them moves is a curve, and is cut into short lines.
    static func product(of curves: [VolumeCurve], over range: ClosedRange<Double>) -> [Ramp] {
        guard range.upperBound > range.lowerBound else { return [] }
        var times = Set([range.lowerBound, range.upperBound])
        for curve in curves {
            for point in curve.points where range.contains(point.time) { times.insert(point.time) }
        }
        let boundaries = times.sorted()
        var ramps: [Ramp] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            let ends = curves.map { (from: $0.value(after: start), to: $0.value(before: end)) }
            // Lines multiply to a curve. Over one step of 1/n, a straight line
            // misses it by at most `two` / 4n²: the sum, over every pair, of both
            // changes times the largest value of the others.
            var still = 1.0, one = 0.0, two = 0.0
            for line in ends {
                let change = abs(line.to - line.from), most = max(abs(line.from), abs(line.to))
                two = two * most + one * change
                one = one * most + still * change
                still *= most
            }
            let steps = max(1, min(128, Int((two / (4 * tolerance)).squareRoot().rounded(.up))))
            func value(_ fraction: Double) -> Double {
                ends.reduce(1) { $0 * ($1.from + ($1.to - $1.from) * fraction) }
            }
            for step in 0..<steps {
                let a = Double(step) / Double(steps), b = Double(step + 1) / Double(steps)
                let ramp = Ramp(start: start + (end - start) * a, end: step == steps - 1 ? end : start + (end - start) * b,
                                from: value(a), to: value(b))
                // Constant stretches grow instead of piling up.
                if let last = ramps.last, last.from == last.to, ramp.from == ramp.to, last.to == ramp.from {
                    ramps[ramps.count - 1].end = ramp.end
                } else {
                    ramps.append(ramp)
                }
            }
        }
        return ramps
    }
}
