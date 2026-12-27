import CoreGraphics
import Foundation

/// Where a cover is while it follows what it hides: a page that scrolls, a
/// window that moves.
///
/// Times are seconds of the recording, not of the item on the timeline, so
/// moving the item's edges never shifts the path under it. A key holds until
/// the next one: what a screen recording shows jumps from frame to frame, and
/// a straight line between two places would be wrong in every frame but two.
nonisolated struct VideoCensorPath: Equatable, Sendable {
    struct Key: Equatable, Sendable {
        var time: Double
        /// Normalized, top-left origin, like `VideoCensorSegment.rect`.
        var rect: CGRect
        /// The user put the cover here. Following again stops at such a key.
        var isUser = false
    }

    /// Sorted by time, never empty.
    private(set) var keys: [Key]
    /// Where following had lost its target and the cover waits in the place it
    /// was last sure of. The editor marks these stretches.
    private(set) var lost: [ClosedRange<Double>]
    /// The part of the recording it was followed through; nil when unknown. An
    /// item the user makes longer than this covers on without anyone having
    /// looked.
    private(set) var followed: ClosedRange<Double>?

    /// A cover is everywhere it is within this many seconds of the frame:
    /// about one frame. A frame's time reaches the renderer through several
    /// clocks, and a cover that is a rounding error late shows a whole frame of
    /// what it hides. While something moves this makes the cover longer, by as
    /// far as it moves in a frame.
    static let margin = 0.034
    static let maxKeys = 4_000
    private static let maxLost = 500
    /// Two keys closer than this are one.
    private static let step = 0.000_2

    /// - Returns: nil when no key is usable.
    init?(keys: [Key], lost: [ClosedRange<Double>] = [], followed: ClosedRange<Double>? = nil) {
        var clean: [Key] = []
        for key in keys.sorted(by: { $0.time < $1.time }) {
            guard key.time.isFinite, let rect = Self.inside(key.rect) else { continue }
            let next = Key(time: key.time, rect: rect, isUser: key.isUser)
            guard let last = clean.last else { clean.append(next); continue }
            if next.time - last.time < Self.step * 0.9 {
                // Two places at one time: the user's, else both.
                if next.isUser {
                    clean[clean.count - 1] = Key(time: last.time, rect: rect, isUser: true)
                } else if !last.isUser {
                    clean[clean.count - 1].rect = last.rect.union(rect)
                }
            } else if next.isUser || last.rect != rect {
                clean.append(next)
            }
        }
        guard !clean.isEmpty else { return nil }
        self.keys = Self.coarsened(clean, to: Self.maxKeys)
        self.lost = Self.merged(lost)
        self.followed = followed.flatMap { $0.lowerBound.isFinite && $0.upperBound.isFinite ? $0 : nil }
    }

    /// What to cover in the frame at a moment of the recording.
    func rect(at time: Double) -> CGRect {
        guard time.isFinite else { return bounds }
        let first = index(at: time - Self.margin), last = index(at: time + Self.margin)
        return keys[first...last].dropFirst().reduce(keys[first].rect) { $0.union($1.rect) }
    }

    /// Where the cover itself is then, without the frames around it. This is
    /// the box the user sees and drags.
    func spot(at time: Double) -> CGRect { keys[index(at: time)].rect }

    /// Everywhere the cover ever is.
    var bounds: CGRect { keys.dropFirst().reduce(keys[0].rect) { $0.union($1.rect) } }

    /// The key that holds at `time`; the first one before it starts.
    private func index(at time: Double) -> Int {
        var low = 0, high = keys.count
        while low < high {
            let middle = (low + high) / 2
            if keys[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    /// Whether everything that `other` covers in `span` is covered by this one as well.
    func isOver(_ other: VideoCensorPath, in span: ClosedRange<Double>) -> Bool {
        // What was saved is rounded a little, in time and space.
        func isOver(at time: Double, _ slack: Double = 0) -> Bool {
            spot(at: time - slack).union(spot(at: time + slack)).insetBy(dx: -0.000_01, dy: -0.000_01).contains(other.spot(at: time))
        }
        // Most covers are somewhere else altogether.
        guard isOver(at: (span.lowerBound + span.upperBound) / 2, 0.000_2) else { return false }
        // Both stay where they are from one key to the next.
        let times = ([span.lowerBound, span.upperBound] + (keys + other.keys).map(\.time).filter(span.contains)).sorted()
        return zip(times, times.dropFirst()).allSatisfy { start, end in end - start < 0.000_5 || isOver(at: (start + end) / 2) }
    }

    // MARK: Where it isn't sure

    /// The parts of `span` in which nobody has seen that the cover is right:
    /// following lost its target there or never got there.
    func unsure(in span: ClosedRange<Double>) -> [ClosedRange<Double>] {
        var ranges = lost
        if let followed {
            if span.lowerBound < followed.lowerBound - 0.05 { ranges.append(span.lowerBound...followed.lowerBound) }
            if span.upperBound > followed.upperBound + 0.05 { ranges.append(followed.upperBound...span.upperBound) }
        }
        return Self.merged(ranges.compactMap { range in
            let low = max(range.lowerBound, span.lowerBound), high = min(range.upperBound, span.upperBound)
            return low < high ? low...high : nil
        })
    }

    /// The user has looked: the cover is right everywhere in `span`.
    mutating func confirm(_ span: ClosedRange<Double>) {
        lost.removeAll { $0.overlaps(span) }
        if let followed { self.followed = min(followed.lowerBound, span.lowerBound)...max(followed.upperBound, span.upperBound) }
    }

    // MARK: Correcting it

    /// The user dragged the cover's box to `rect` while the frame at `time`
    /// showed.
    ///
    /// The rest of the path goes along, as far as it hangs together with this
    /// moment: to the next place the user has set, or to where following lost
    /// its target or had just found it again. A new size counts for all of
    /// that. A new place counts from here on: since when the old one was wrong
    /// nobody knows, so until here the cover is in both.
    mutating func move(to rect: CGRect, at time: Double) {
        guard time.isFinite, let target = Self.inside(rect) else { return }
        let old = spot(at: time)
        let isMove = abs(rect.width - old.width) < 0.000_01 && abs(rect.height - old.height) < 0.000_01
        let left = rect.minX - old.minX, top = rect.minY - old.minY, right = rect.maxX - old.maxX, bottom = rect.maxY - old.maxY
        func corrected(_ r: CGRect) -> CGRect {
            // A side at the edge of the picture is where the cover was cut off,
            // not where it ends: moving it inwards would leave a gap.
            let edge: CGFloat = 0.000_001
            let x = r.minX <= edge ? min(0, left) : r.minX + left, y = r.minY <= edge ? min(0, top) : r.minY + top
            let maxX = r.maxX >= 1 - edge ? max(1, 1 + right) : r.maxX + right, maxY = r.maxY >= 1 - edge ? max(1, 1 + bottom) : r.maxY + bottom
            return CGRect(x: x, y: y, width: max(0, maxX - x), height: max(0, maxY - y))
        }

        // A frame is covered everywhere the path is within `margin` of it. The
        // correction starts that much earlier: this frame then shows the cover
        // where the user has put it, and nowhere else.
        let lead = Self.margin + Self.step
        var moment = time - lead
        let stretch = lost.first { $0.lowerBound <= time && time < $0.upperBound }
        let earlier = keys.last { $0.isUser && $0.time < moment - Self.step }?.time
        let later = keys.first { $0.isUser && $0.time > time + Self.step }?.time
        let start = max(earlier ?? -.infinity, stretch?.lowerBound ?? lost.last { $0.upperBound <= time }?.upperBound ?? -.infinity)
        let end = min(later ?? .infinity, (stretch ?? lost.first { $0.lowerBound > time })?.upperBound ?? .infinity)
        if start.isFinite { moment = min(time, max(moment, start + 2 * Self.step)) }

        var next = keys.filter { $0.time <= start || $0.time >= end }
        var own = keys.filter { $0.time > start && $0.time < end && abs($0.time - moment) >= Self.step && abs($0.time - time) >= Self.step }
        // From after the frame of the place before, or from where the stretch starts.
        let first = start + (start == earlier ? lead : Self.step)
        if start.isFinite, first + Self.step <= moment { own.append(Key(time: first, rect: spot(at: first))) }
        // What comes after the end stays as it was.
        if end.isFinite { next.append(Key(time: end, rect: spot(at: end), isUser: end == later)) }
        for key in own {
            // The user has set this one, too, a frame ago.
            guard !key.isUser else { next.append(key); continue }
            let isInDoubt = isMove && (key.time < moment || end == later)
            next.append(Key(time: key.time, rect: isInDoubt ? key.rect.union(corrected(key.rect)) : corrected(key.rect)))
        }
        for at in [moment, time] { next.append(Key(time: at, rect: target, isUser: true)) }
        if let path = VideoCensorPath(keys: next, lost: lost, followed: followed) { self = path }
    }

    /// Puts what following has found in `span` in place of what was there.
    mutating func replace(_ span: ClosedRange<Double>, with path: VideoCensorPath) {
        var next = keys.filter { !span.contains($0.time) }
        // What held at the end of the span goes on after it.
        if span.upperBound < keys[keys.count - 1].time {
            next.append(Key(time: span.upperBound + Self.step, rect: spot(at: span.upperBound)))
        }
        next += path.keys.filter { span.contains($0.time) }
        if !path.keys.contains(where: { abs($0.time - span.lowerBound) < Self.step }) {
            next.append(Key(time: span.lowerBound, rect: path.spot(at: span.lowerBound)))
        }
        var rest: [ClosedRange<Double>] = []
        for stretch in lost {
            if stretch.lowerBound < span.lowerBound { rest.append(stretch.lowerBound...min(stretch.upperBound, span.lowerBound)) }
            if stretch.upperBound > span.upperBound { rest.append(max(stretch.lowerBound, span.upperBound)...stretch.upperBound) }
        }
        let all = followed.map { min($0.lowerBound, span.lowerBound)...max($0.upperBound, span.upperBound) }
        rest += path.lost.compactMap { stretch in
            let low = max(stretch.lowerBound, span.lowerBound), high = min(stretch.upperBound, span.upperBound)
            return low < high ? low...high : nil
        }
        if let joined = VideoCensorPath(keys: next, lost: rest, followed: all) { self = joined }
    }

    /// The same way at another time, for an item that is moved or copied.
    mutating func shift(by seconds: Double) {
        guard seconds.isFinite, seconds != 0 else { return }
        for index in keys.indices { keys[index].time += seconds }
        lost = lost.map { $0.lowerBound + seconds...$0.upperBound + seconds }
        followed = followed.map { $0.lowerBound + seconds...$0.upperBound + seconds }
    }

    // MARK: Keeping it small

    /// Fewer keys that cover at least the same: neighbours become one that is
    /// in both places.
    func coarsened(to count: Int) -> VideoCensorPath {
        VideoCensorPath(keys: Self.coarsened(keys, to: count), lost: lost, followed: followed) ?? self
    }

    private static func coarsened(_ keys: [Key], to count: Int) -> [Key] {
        var keys = keys
        let count = max(2, count)
        while keys.count > count {
            var next: [Key] = []
            next.reserveCapacity(keys.count / 2 + 1)
            var index = 0, spare = keys.count - count
            while index < keys.count {
                if spare > 0, index + 1 < keys.count {
                    next.append(Key(time: keys[index].time, rect: keys[index].rect.union(keys[index + 1].rect),
                                    isUser: keys[index].isUser || keys[index + 1].isUser))
                    index += 2
                    spare -= 1
                } else {
                    next.append(keys[index])
                    index += 1
                }
            }
            keys = next
        }
        return keys
    }

    private static func merged(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for range in ranges.filter({ $0.lowerBound.isFinite && $0.upperBound.isFinite }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound + 0.05 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        if result.count > maxLost { result = [result[0].lowerBound...result[result.count - 1].upperBound] }
        return result
    }

    // MARK: Places

    /// The smallest side of a place, in fractions of the picture.
    static let minSide: CGFloat = 0.002

    /// The part of a rectangle that is on screen. What has moved out of the
    /// picture leaves a sliver at the edge it went through.
    static func inside(_ rect: CGRect) -> CGRect? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        func span(_ low: CGFloat, _ high: CGFloat) -> (CGFloat, CGFloat) {
            let from = min(max(0, low), 1), to = max(min(1, high), 0)
            guard to - from < minSide else { return (from, to) }
            let start = min(from, 1 - minSide)
            return (start, start + minSide)
        }
        let standard = rect.standardized
        let x = span(standard.minX, standard.maxX), y = span(standard.minY, standard.maxY)
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }
}

// MARK: - In a project file

/// Stored as columns of whole numbers, a fraction of the size of one object per
/// key: every edit of the project writes all of it. Times are ten-thousandths
/// of a second, edges millionths of the picture, rounded outwards. A column
/// whose values are all the same is stored as one value: a page that scrolls
/// moves up and down only.
nonisolated extension VideoCensorPath: Codable {
    private enum CodingKeys: String, CodingKey { case times, left, top, right, bottom, user, lost, followed }

    private static let perSecond = 10_000.0, perSide = 1_000_000.0

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let times = c.decode(.times, or: [Int]())
        func column(_ key: CodingKeys) -> [Int]? {
            let values = c.decode(key, or: [Int]())
            if values.count == 1 { return Array(repeating: values[0], count: times.count) }
            return values.count == times.count ? values : nil
        }
        // Columns that don't belong together say nothing about where to cover.
        // Without a path the cover is everywhere it ever was, see
        // `VideoCensorSegment.path`.
        let limit = 1_000_000_000_000
        guard let left = column(.left), let top = column(.top), let right = column(.right), let bottom = column(.bottom),
              zip(left, right).allSatisfy({ -limit < $0 && $0 <= $1 && $1 < limit }),
              zip(top, bottom).allSatisfy({ -limit < $0 && $0 <= $1 && $1 < limit }) else {
            throw DecodingError.dataCorruptedError(forKey: .times, in: c, debugDescription: "not a path")
        }
        let user = Set(c.decode(.user, or: [Int]()))
        let keys = times.indices.map { i in
            Key(time: Double(times[i]) / Self.perSecond,
                rect: CGRect(x: Double(left[i]) / Self.perSide, y: Double(top[i]) / Self.perSide,
                             width: Double(right[i] - left[i]) / Self.perSide, height: Double(bottom[i] - top[i]) / Self.perSide),
                isUser: user.contains(i))
        }
        func range(_ pair: [Int]) -> ClosedRange<Double>? {
            pair.count == 2 && pair[0] <= pair[1] ? Double(pair[0]) / Self.perSecond...Double(pair[1]) / Self.perSecond : nil
        }
        guard let path = VideoCensorPath(keys: keys, lost: c.decode(.lost, or: [[Int]]()).compactMap(range),
                                         followed: range(c.decode(.followed, or: [Int]()))) else {
            throw DecodingError.dataCorruptedError(forKey: .times, in: c, debugDescription: "no keys")
        }
        self = path
    }

    func encode(to encoder: Encoder) throws {
        // The hair keeps a value that was stored before from moving again.
        func down(_ value: CGFloat) -> Int { Int((Double(value) * Self.perSide + 0.01).rounded(.down)) }
        func up(_ value: CGFloat) -> Int { Int((Double(value) * Self.perSide - 0.01).rounded(.up)) }
        func time(_ value: Double) -> Int { Int((min(max(value, -1e9), 1e9) * Self.perSecond).rounded()) }
        func column(_ values: [Int]) -> [Int] { values.dropFirst().allSatisfy { $0 == values[0] } ? [values[0]] : values }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(keys.map { time($0.time) }, forKey: .times)
        try c.encode(column(keys.map { down($0.rect.minX) }), forKey: .left)
        try c.encode(column(keys.map { down($0.rect.minY) }), forKey: .top)
        try c.encode(column(keys.map { up($0.rect.maxX) }), forKey: .right)
        try c.encode(column(keys.map { up($0.rect.maxY) }), forKey: .bottom)
        let user = keys.indices.filter { keys[$0].isUser }
        if !user.isEmpty { try c.encode(user, forKey: .user) }
        if !lost.isEmpty { try c.encode(lost.map { [time($0.lowerBound), time($0.upperBound)] }, forKey: .lost) }
        if let followed { try c.encode([time(followed.lowerBound), time(followed.upperBound)], forKey: .followed) }
    }
}
