import Foundation

/// Finds what is at a place on the timeline without looking at everything on
/// it: an hour-long take can have a thousand items, and the pointer asks with
/// every move. A balanced tree in an array: the middle of a range is its root.
nonisolated struct VideoTimelineIndex {
    private struct Node {
        let position: Int
        let start: Double
        let end: Double
        /// How far this one and all below it reach.
        var reach: Double
    }
    private var nodes: [Node]

    init(_ spans: [(start: Double, end: Double)]) {
        nodes = spans.enumerated().map { Node(position: $0, start: $1.start, end: $1.end, reach: $1.end) }
        nodes.sort { ($0.start, $0.position) < ($1.start, $1.position) }
        _ = spread(0..<nodes.count)
    }

    private mutating func spread(_ range: Range<Int>) -> Double {
        guard !range.isEmpty else { return -.infinity }
        let middle = (range.lowerBound + range.upperBound) / 2
        nodes[middle].reach = max(nodes[middle].end, spread(range.lowerBound..<middle), spread(middle + 1..<range.upperBound))
        return nodes[middle].reach
    }

    /// The spans that touch `range`, in the order they were given in.
    func touching(_ range: ClosedRange<Double>) -> [Int] {
        var found: [Int] = []
        search(0..<nodes.count, for: range, &found)
        return found.sorted()
    }

    private func search(_ part: Range<Int>, for range: ClosedRange<Double>, _ found: inout [Int]) {
        guard !part.isEmpty else { return }
        let middle = (part.lowerBound + part.upperBound) / 2, node = nodes[middle]
        guard node.reach >= range.lowerBound else { return }
        search(part.lowerBound..<middle, for: range, &found)
        guard node.start <= range.upperBound else { return }
        if node.end >= range.lowerBound { found.append(node.position) }
        search(middle + 1..<part.upperBound, for: range, &found)
    }
}
