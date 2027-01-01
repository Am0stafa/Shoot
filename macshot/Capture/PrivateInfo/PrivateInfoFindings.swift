import CoreGraphics
import Foundation

/// Where something was from the first moment it was in sight to the last one,
/// and a little longer.
nonisolated struct Sighting: Equatable, Sendable {
    typealias Place = CoverFollowing.Place

    /// Without gaps, in the order of time.
    private(set) var places: [Place]
    /// When it really was in sight. A cover stays longer than that.
    private(set) var seen: ClosedRange<Double>

    var span: ClosedRange<Double> { places[0].start...places[places.count - 1].end }

    /// - Parameter limits: What there is of the recording, or of the take it is in.
    init?(_ backwards: TextTrail, _ forwards: TextTrail, in limits: ClosedRange<Double>) {
        let before = backwards.sight, after = forwards.sight
        let low = max(limits.lowerBound, before.end), high = min(limits.upperBound, after.end)
        guard low < high else { return nil }
        self.init(CoverFollowing.covering(before.traces + after.traces, in: before.places + after.places), from: low, to: high,
                  seen: max(low, backwards.inSight)...min(high, max(low, forwards.inSight)))
    }

    /// - Parameter places: One after the other. What is before the first and after
    ///   the last of them is covered as well.
    init?(_ places: [Place], from low: Double, to high: Double, seen: ClosedRange<Double>? = nil) {
        self.seen = seen ?? low...high
        self.places = places.filter { $0.end > low && $0.start < high }
        guard !self.places.isEmpty else {
            // All of it is after them.
            guard var last = places.last, last.end <= low else { return nil }
            (last.start, last.end) = (low, high)
            self.places = [last]
            return
        }
        self.places[0].start = low
        self.places[self.places.count - 1].end = high
    }

    /// All of these are the same text, at about the same time. Where one ends and
    /// another one begins, the cover spans both of their places: a window that opens
    /// or a page that is zoomed takes what is on it from one to the other.
    static func joined(_ sightings: [Sighting]) -> Sighting? {
        guard sightings.count > 1, var result = sightings.first else { return sightings.first }
        let edges = Set(sightings.flatMap(\.places).flatMap { [$0.start, $0.end] }).sorted()
        var next = [Int](repeating: 0, count: sightings.count), places: [Place] = []
        for (start, end) in zip(edges, edges.dropFirst()) {
            let middle = (start + end) / 2
            var rect = CGRect.null, isSeen = false
            for (index, sighting) in sightings.enumerated() {
                while next[index] < sighting.places.count, sighting.places[next[index]].end <= middle { next[index] += 1 }
                guard next[index] < sighting.places.count, sighting.places[next[index]].start <= middle else { continue }
                rect = rect.union(sighting.places[next[index]].rect)
                isSeen = isSeen || sighting.places[next[index]].state == .seen
            }
            if rect.isNull {
                // The one before it and the one after it.
                rect = places.last?.rect ?? .null
                for sighting in sightings where sighting.places[0].start == end { rect = rect.union(sighting.places[0].rect) }
            }
            if let last = places.last, last.rect == rect, (last.state == .seen) == isSeen {
                places[places.count - 1].end = end
            } else {
                places.append(Place(start: start, end: end, rect: rect, state: isSeen ? .seen : .hidden))
            }
        }
        result.places = places
        result.seen = sightings.reduce(result.seen) { min($0.lowerBound, $1.seen.lowerBound)...max($0.upperBound, $1.seen.upperBound) }
        return result
    }

    /// The times it was in sight. What lay on it for longer than `most` isn't covered
    /// because of it.
    func split(after most: Double) -> [Sighting] {
        var result: [Sighting] = [], start = span.lowerBound, from = seen.lowerBound, index = 0
        while index < places.count {
            let first = index
            while index < places.count, places[index].state != .seen { index += 1 }
            guard index > first else { index += 1; continue }
            let gone = max(places[first].start, seen.lowerBound), back = min(places[index - 1].end, seen.upperBound), hold = CoverFollowing.holdWhenHidden
            guard back - gone > max(most, 2 * hold), gone > from else { continue }
            if let part = Sighting(places, from: start, to: gone + hold, seen: from...gone) { result.append(part) }
            (start, from) = (back - hold, back)
        }
        if let last = Sighting(places, from: start, to: span.upperBound, seen: from...max(from, seen.upperBound)) { result.append(last) }
        return result
    }

    /// A text that was followed twice has one cover.
    static func merged(_ sightings: [Sighting]) -> [Sighting] {
        var result: [Sighting] = []
        for var sighting in sightings {
            while let index = result.firstIndex(where: { $0.goesAlong(with: sighting) }), let one = joined([result[index], sighting]) {
                result.remove(at: index)
                sighting = one
            }
            result.append(sighting)
        }
        return result
    }

    /// Whether both are in the same place for as long as there are two of them.
    private func goesAlong(with other: Sighting) -> Bool {
        guard max(seen.lowerBound, other.seen.lowerBound) <= min(seen.upperBound, other.seen.upperBound) else { return false }
        func size(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
        var next = 0
        for place in places {
            while next < other.places.count, other.places[next].end <= place.start { next += 1 }
            for there in other.places[next...].prefix(while: { $0.start < place.end })
            where size(there.rect.intersection(place.rect)) <= 0.5 * min(size(there.rect), size(place.rect)) { return false }
        }
        return true
    }

    /// One text that came and went several times.
    /// - Returns: The same sightings, but those that are only interrupted by some
    ///   frames in which it couldn't be made out are one.
    static func bridged(_ sightings: [Sighting], over most: Double = 1) -> [Sighting] {
        var result: [Sighting] = []
        for sighting in sightings.sorted(by: { $0.seen.lowerBound < $1.seen.lowerBound }) {
            // The one that was nearest to where this one begins.
            let candidates = result.indices.filter { index in
                let gap = sighting.seen.lowerBound - result[index].seen.upperBound
                return gap > 0.001 && gap <= most
            }
            func distance(_ index: Int) -> CGFloat {
                let from = result[index].places[result[index].places.count - 1].rect, to = sighting.places[0].rect
                return abs(from.midX - to.midX) + abs(from.midY - to.midY)
            }
            guard let index = candidates.min(by: { distance($0) < distance($1) }) else { result.append(sighting); continue }
            let before = result[index], bridge = before.places[before.places.count - 1].rect.union(sighting.places[0].rect)
            // Not only where neither of them is covered: both stay a while.
            let gap = Sighting([Place(start: before.seen.upperBound, end: sighting.seen.lowerBound, rect: bridge)],
                               from: before.seen.upperBound, to: sighting.seen.lowerBound)
            if let one = joined([before, sighting] + (gap.map { [$0] } ?? [])) { result[index] = one }
        }
        return result
    }

    /// What an item on the timeline takes.
    var cover: CoverFollowing.Outcome? {
        VideoCensorPath(keys: places.map { .init(time: $0.start, rect: $0.rect) }, followed: span).map { .init(path: $0, span: span) }
    }
}

/// Something private that a search has found, wherever it was in the recording.
nonisolated struct PrivateFinding: Identifiable, @unchecked Sendable {
    let id = UUID()
    let kind: SensitiveTextDetector.Kind
    /// One for each time it was in sight, in the order of time.
    private(set) var covers: [CoverFollowing.Outcome]
    /// When it was read, in the order of time.
    let readAt: [Double]
    /// How it looked, for the list of results. It is never stored.
    let picture: CGImage?

    /// A moment in which the text under a cover can be made out.
    func moment(of cover: CoverFollowing.Outcome) -> Double {
        readAt.first(where: cover.span.contains) ?? (cover.span.lowerBound + cover.span.upperBound) / 2
    }

    /// The largest picture, in pixels.
    static let pictureSize = CGSize(width: 256, height: 56)

    /// Every step that can be undone holds the whole project, with every place of every
    /// cover. A page full of addresses that scrolls for a minute would make hundreds of
    /// megabytes of that. With fewer places, each is larger.
    static func limited(_ findings: [PrivateFinding], to most: Int = 12_000) -> [PrivateFinding] {
        let count = findings.lazy.flatMap(\.covers).reduce(0) { $0 + $1.path.keys.count }
        guard count > most else { return findings }
        return findings.map { finding in
            var finding = finding
            finding.covers = finding.covers.map { cover in
                .init(path: cover.path.coarsened(to: max(4, cover.path.keys.count * most / count)), span: cover.span)
            }
            return finding
        }
    }
}
