import Foundation

/// While an insert plays, the source time stands still at its moment, so a
/// source time alone can't say how far into it the playhead is.
extension VideoTimelineMapping {
    /// A place inside an insert. It survives a rebuild of the timeline, where
    /// composition times change.
    struct InsertMoment: Equatable, Sendable {
        let id: UUID
        /// Seconds after its start.
        let offset: Double
    }

    /// Rounding between the composition's clock and seconds.
    private nonisolated static let slack = 0.000_001

    nonisolated var hasInserts: Bool { entries.contains { $0.insertID != nil } }

    /// Composition times an insert plays over.
    nonisolated func range(ofInsert id: UUID) -> ClosedRange<Double>? {
        let parts = entries.filter { $0.insertID == id }
        guard let first = parts.first, let last = parts.last else { return nil }
        return first.compStart...last.compEnd
    }

    nonisolated func insertMoment(at time: Double) -> InsertMoment? {
        guard let id = entries.first(where: {
            $0.insertID != nil && time >= $0.compStart - Self.slack && time < $0.compEnd - Self.slack
        })?.insertID, let range = range(ofInsert: id) else { return nil }
        return InsertMoment(id: id, offset: max(0, time - range.lowerBound))
    }

    /// Whether going from one composition time to another enters, leaves or
    /// crosses an insert.
    nonisolated func touchesInsert(between a: Double, and b: Double) -> Bool {
        entries.contains { $0.insertID != nil && $0.compStart <= max(a, b) + Self.slack && $0.compEnd > min(a, b) + Self.slack }
    }

    /// Where the recording itself reaches `sourceTime`: behind the inserts
    /// that play at that very moment.
    nonisolated func compositionTime(afterInsertsAt sourceTime: Double) -> Double {
        var time = compositionTime(at: sourceTime)
        for entry in entries where entry.insertID != nil && abs(entry.compStart - time) < Self.slack
            && entry.sourceStart <= sourceTime + Self.slack {
            time = entry.compEnd
        }
        return time
    }

    /// Composition times the trimmed edit plays, with the inserts on its
    /// edges. The preview's composition also holds the footage around them.
    nonisolated func editRange(trimStart: Double, trimEnd: Double) -> ClosedRange<Double> {
        let start = compositionTime(at: trimStart)
        // Only inserts within the trim are on the timeline at all.
        let end = max(compositionTime(at: trimEnd), entries.last { $0.insertID != nil }?.compEnd ?? 0)
        return start...max(start, end)
    }
}
