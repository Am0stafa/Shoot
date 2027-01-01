import Foundation

/// What the J, K and L keys do, and where a run they start begins and ends.
/// The player only carries it out, so every rule can be tested without one.
///
/// L plays, and faster with each press. One J goes back a second, as it always
/// did; pressed again right away it plays backwards, and faster with each
/// press. K stops.
nonisolated struct VideoShuttle: Equatable {
    enum Key { case back, stop, forward }

    /// What the video in the player allows.
    struct Abilities: Equatable {
        var reverse = true
        var fastReverse = true
        /// More than twice as fast. Up to that, every video can.
        var fastForward = true
    }

    enum Action: Equatable {
        /// Below zero plays backwards.
        case play(rate: Float)
        case stop
        case stopAndGoBackOneSecond
    }

    static let fasterRates: [Float] = [2, 4]
    /// A second J within this many seconds means playing backwards.
    static let doublePress: TimeInterval = 0.8

    private var lastBack: TimeInterval?

    /// - Parameters:
    ///   - time: When the key went down, on a clock that only runs forward.
    ///   - isRepeat: The key is being held. That goes on stepping back, but
    ///     never makes playback faster.
    ///   - rate: How fast the video plays now; 0 while it is paused.
    ///   - normalRate: The speed the user plays the preview at.
    /// - Returns: Nil when nothing changes.
    mutating func press(_ key: Key, at time: TimeInterval, isRepeat: Bool = false, rate: Float, normalRate: Float,
                        abilities: Abilities) -> Action? {
        let previousBack = lastBack
        lastBack = nil
        switch key {
        case .stop:
            return .stop
        case .forward:
            guard rate > 0 else { return .play(rate: normalRate) }
            guard !isRepeat, let faster = Self.fasterRates.first(where: { $0 > rate }), faster <= 2 || abilities.fastForward else { return nil }
            return .play(rate: faster)
        case .back:
            if rate < 0 {
                guard !isRepeat, abilities.fastReverse, let faster = Self.fasterRates.first(where: { $0 > -rate }) else { return nil }
                return .play(rate: -faster)
            }
            if !isRepeat {
                if abilities.reverse, let previousBack, time - previousBack <= Self.doublePress { return .play(rate: -1) }
                lastBack = time
            }
            return .stopAndGoBackOneSecond
        }
    }

    // MARK: Where a run begins and ends

    /// Closer to the end than this, there is nothing left to play.
    private static let nothingLeft = 0.05
    /// Absorbs the rounding of the player's clock.
    private static let rounding = 0.0005

    /// What plays: the whole edit, or while looping the selected item. An item
    /// that is over before one could tell what it does loops the edit instead,
    /// and so does one the edit doesn't show.
    static func range(edit: ClosedRange<Double>, looping item: ClosedRange<Double>?) -> ClosedRange<Double> {
        guard let item else { return edit }
        let start = max(edit.lowerBound, item.lowerBound), end = min(edit.upperBound, item.upperBound)
        return end - start >= 0.25 ? start...end : edit
    }

    /// Where a run starts when it is asked for at `time`; nil when there is
    /// nothing to play in its direction.
    static func start(at time: Double, rate: Float, in range: ClosedRange<Double>, loops: Bool) -> Double? {
        if rate < 0 {
            if time > range.upperBound { return range.upperBound }
            // Playing backwards from the start would only be a surprise at the
            // other end, unless it goes round and round anyway.
            if time <= range.lowerBound + nothingLeft { return loops ? range.upperBound : nil }
            return time
        }
        return time >= range.upperBound - nothingLeft || time < range.lowerBound - 0.001 ? range.lowerBound : time
    }

    enum End: Equatable { case stop(at: Double), goOn(from: Double) }

    /// What to do once a run has come to `time`; nil while it isn't over.
    static func end(at time: Double, rate: Float, in range: ClosedRange<Double>, loops: Bool) -> End? {
        if rate < 0 {
            guard time <= range.lowerBound + rounding else { return nil }
            return loops ? .goOn(from: range.upperBound) : .stop(at: range.lowerBound)
        }
        guard time >= range.upperBound - rounding else { return nil }
        return loops ? .goOn(from: range.lowerBound) : .stop(at: range.upperBound)
    }
}
