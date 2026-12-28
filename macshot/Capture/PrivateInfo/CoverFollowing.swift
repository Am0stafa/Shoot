import CoreGraphics
import Foundation

/// Not nested in the type below: its text has to be made on the main actor.
enum CoverFollowingError: LocalizedError {
    case nothingToSee

    var errorDescription: String? { L("There is nothing in this box to follow. Make it a little larger.") }
}

/// Follows what a cover hides through a recording, forwards and backwards from
/// the frame in which the user has put it there.
nonisolated enum CoverFollowing {
    struct Request: Sendable {
        let frames: MovieFrames
        /// The cover in the frame at `time`, normalized with a top-left origin.
        let rect: CGRect
        let time: Double
        /// How far to go. Never past a place where one take ends and another
        /// one begins: see `span(_:around:cuts:)`.
        let span: ClosedRange<Double>
        /// Starts when it is first seen in `span`, and ends when it was last
        /// seen there. In between the cover stays, also while it is out of sight.
        var whileVisible = false
    }

    struct Outcome: Equatable, Sendable {
        let path: VideoCensorPath
        /// All of `span`, or with `whileVisible` only from the first to the
        /// last time that it is in sight.
        let span: ClosedRange<Double>
    }

    /// How much longer than it was seen a cover stays, on both sides. What
    /// scrolls out of sight counts as gone a few pixels early, and what goes with
    /// its window may fade or shrink on the way.
    static let holdWhenHidden = 0.3, holdWhenGone = 0.5
    /// Looking through a whole frame takes a while. What comes back between two
    /// searches is found in the next one, and followed back to where it came.
    static let searchEvery = 0.1
    /// How long one page may take to fade into another one. Both are in sight then.
    static let longestFade = 2.0

    /// The part of `span` that belongs to the take `time` is in.
    static func span(_ span: ClosedRange<Double>, around time: Double, cuts: [Double]) -> ClosedRange<Double> {
        let before = cuts.filter { $0 <= time + 0.000_5 }.max() ?? -.infinity, after = cuts.filter { $0 > time + 0.000_5 }.min() ?? .infinity
        let low = max(span.lowerBound, before)
        // Up to the last frame of the take, not the first of the next one.
        return low...max(low, min(span.upperBound, after - 0.002))
    }

    /// - Parameter progress: From 0 to 1, on the queue this runs on.
    static func run(_ request: Request, cancellation: MediaExportCancellation, progress: @Sendable (Double) -> Void) throws -> Outcome {
        let length = max(0.001, request.span.upperBound - request.span.lowerBound), time = request.time
        let ahead = max(0, request.span.upperBound - time) / length
        // Never into another take, whoever asks.
        let low = min(request.span.lowerBound, time), high = max(request.span.upperBound, time) + 0.001
        let read: Trail.Reader = { from, to, body in
            try request.frames.read(from: max(low, from), to: min(high, to), cancellation: cancellation) { pixels, at in
                guard let plane = LumaPlane(pixels) else { throw MovieFrames.ReadError.unreadable }
                return try body(plane, at)
            }
        }
        let readBackwards: Trail.Reader = { try request.frames.readBackwards(from: min(high, $0), to: max(low, $1), cancellation: cancellation, $2) }
        func trail(in plane: LumaPlane, isBackwards: Bool) throws -> Trail {
            let box = CGRect(x: request.rect.minX * CGFloat(plane.width), y: request.rect.minY * CGFloat(plane.height),
                             width: request.rect.width * CGFloat(plane.width), height: request.rect.height * CGFloat(plane.height))
            guard let trail = Trail(whole(box, in: plane.bounds), in: plane, at: time, isBackwards: isBackwards, otherWay: isBackwards ? read : readBackwards) else {
                throw CoverFollowingError.nothingToSee
            }
            return trail
        }

        var forwards: Trail?, start: LumaPlane?
        try read(time, high) { plane, at in
            guard let trail = forwards else {
                forwards = try trail(in: plane, isBackwards: false)
                start = plane
                return true
            }
            progress(min(1, max(0, (at - time) / length)))
            return try trail.look(at: plane, at: at)
        }
        guard let forwards, let start else { throw CoverFollowingError.nothingToSee }
        let backwards = try trail(in: start, isBackwards: true)
        if request.span.lowerBound < time {
            try readBackwards(time, request.span.lowerBound) { plane, at in
                progress(min(1, ahead + max(0, (time - at) / length)))
                return try backwards.look(at: plane, at: at)
            }
        }
        try forwards.finish(at: max(request.span.upperBound, time))
        try backwards.finish(at: min(request.span.lowerBound, time))

        var span = request.span, lost = backwards.lost + forwards.lost
        if request.whileVisible {
            // The frame before the one it is missing in was on screen until then.
            span = max(span.lowerBound, backwards.inSight - backwards.hold)...min(span.upperBound, forwards.inSight + forwards.hold)
        }
        // It never became clear where it is.
        for (trail, edge) in [(forwards, span.upperBound), (backwards, span.lowerBound)] {
            guard let since = request.whileVisible ? trail.doubtSince : trail.unsureSince else { continue }
            lost.append(min(since, edge)...max(since, edge))
        }
        let places = covering(backwards.traces + forwards.traces, in: backwards.places.reversed() + forwards.places)
        var keys = places.map { VideoCensorPath.Key(time: $0.start, rect: $0.rect) }
        if request.whileVisible {
            // Where it waited before and after isn't part of the item.
            keys.removeSubrange(..<(keys.lastIndex { $0.time <= span.lowerBound - 0.1 } ?? 0))
            keys.removeAll { $0.time > span.upperBound + 0.1 }
        }
        let placed = [VideoCensorPath.Key(time: time, rect: request.rect, isUser: true)]
        guard let path = VideoCensorPath(keys: keys + placed, lost: lost, followed: span) else { throw CoverFollowingError.nothingToSee }
        return Outcome(path: path, span: span)
    }

    /// What touches the edge of the frame may go on behind it, and come into sight later:
    /// a line of text at the bottom that is cut off.
    private static func whole(_ box: CGRect, in frame: CGRect) -> CGRect {
        let across = min(box.width, frame.width * 0.1), down = min(box.height, frame.height * 0.03)
        let left = box.minX <= frame.minX + 1 ? across : 0, right = box.maxX >= frame.maxX - 1 ? across : 0
        let top = box.minY <= frame.minY + 1 ? down : 0, bottom = box.maxY >= frame.maxY - 1 ? down : 0
        return CGRect(x: box.minX - left, y: box.minY - top, width: box.width + left + right, height: box.height + top + bottom)
    }

    /// Where the cover is from one moment to another.
    struct Place: Equatable, Sendable {
        enum State {
            /// Some of the piece is in sight.
            case seen
            /// Its page is there and says where it is, but nothing of it is in sight.
            case hidden
            /// Nobody knows where the piece is, and the cover waits for it.
            case waiting
        }

        var start: Double, end: Double
        /// Normalized, top-left origin.
        var rect: CGRect
        var state = State.seen
    }

    /// - Returns: `places`, larger wherever one of `traces` could be seen as well.
    static func covering(_ traces: [Place], in places: [Place]) -> [Place] {
        var places = places
        for trace in traces {
            guard let first = places.firstIndex(where: { $0.end > trace.start }) else { continue }
            let end = places[first...].firstIndex { $0.start >= trace.end } ?? places.endIndex
            places.replaceSubrange(first..<end, with: places[first..<end].flatMap { place -> [Place] in
                let from = max(place.start, trace.start), to = min(place.end, trace.end)
                var before = place, both = place, after = place
                before.end = from
                (both.start, both.end, both.rect) = (from, to, place.rect.union(trace.rect))
                after.start = to
                return [before, both, after].filter { $0.start < $0.end }
            })
        }
        return places
    }

    /// Where the piece was in one frame after the other, in one direction.
    final class Trail {
        /// In the order in which they were looked at: going back, the last one
        /// is the earliest.
        private(set) var places: [Place] = []
        private(set) var lost: [ClosedRange<Double>] = []
        /// Where it can be seen a little longer than it is known, or sooner: what
        /// goes may fade out, and what comes may fade in.
        private(set) var traces: [Place] = []
        /// How far it was in sight. Forwards, until the first frame without it;
        /// backwards, from the first frame with it.
        private(set) var inSight: Double
        /// How much further to cover it, to be safe.
        private(set) var hold = 0.0
        /// Since when nobody knows where it is.
        private(set) var lostSince: Double?

        /// Gives the frames from one moment to another one.
        typealias Reader = (Double, Double, (LumaPlane, Double) throws -> Bool) throws -> Void

        /// What has to be found again, as it was in the first frame.
        private let original: ScreenFollower
        /// Its page has gone. Otherwise the page says where it is, also while
        /// something lies on top of it.
        private var isOriginalLost = false
        /// What is followed now: the original, or something that reads the same
        /// elsewhere. The original is still looked for then.
        private var follower: ScreenFollower
        private let size: CGSize, isBackwards: Bool
        /// Reads in the other direction than this trail goes.
        private let otherWay: Reader?
        /// The last frame, and where what is followed is in it, in pixels.
        private var plane: LumaPlane, time: Double
        private var piece: CGRect
        /// How much more there is of it on every side: the edge of the first frame has cut
        /// that off.
        private let beyond: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)
        /// What is covered in the last frame, in pixels.
        var cover: CGRect { whole(piece) }
        /// Since when it isn't in sight.
        private var missing: Double?
        var isInSight: Bool { missing == nil }
        /// Out of sight, but its page is there and says where it is.
        var isBehind: Bool { missing != nil && lostSince == nil && !follower.isVague }
        var isAsItWas: Bool { follower.isAsItWas(in: plane) }
        /// It wasn't fading when it was last in sight.
        var wasStrong: Bool { follower.wasStrong }
        /// How far from its left side there is something in it that can be followed.
        var firstInk: CGFloat { beyond.left + original.firstInk }
        /// Since when what is followed may be something else.
        private(set) var doubtSince: Double?
        /// Since when nobody knows whether the cover is where it has to be.
        var unsureSince: Double? { lostSince ?? doubtSince ?? (follower.isVague ? missing : nil) }
        /// The last frame it was looked for in.
        private var searched: LumaPlane?, lastSearch = -Double.infinity
        /// It was found, but it may still be fading in.
        private var faint: ScreenFollower.Found?

        /// - Parameters:
        ///   - box: In pixels of the frame. It may reach further than that.
        ///   - otherWay: Without it the trail ends where it gets lost. Otherwise
        ///     it goes on, and looks for it until it is there again.
        init?(_ box: CGRect, in plane: LumaPlane, at time: Double, isBackwards: Bool, otherWay: Reader? = nil) {
            guard let follower = ScreenFollower(box, in: plane) else { return nil }
            original = follower
            self.follower = follower
            size = CGSize(width: plane.width, height: plane.height)
            self.plane = plane
            self.time = time
            self.isBackwards = isBackwards
            self.otherWay = otherWay
            inSight = time
            let seen = box.intersection(plane.bounds)
            piece = seen
            beyond = (seen.minX - box.minX, seen.minY - box.minY, box.maxX - seen.maxX, box.maxY - seen.maxY)
        }

        /// - Parameter hints: How far other things moved between the last frame and this one.
        /// - Returns: false when there is nothing more to look for.
        func look(at next: LumaPlane, at time: Double, hints: [ScreenFollower.Shift] = []) throws -> Bool {
            // Going back, a frame showed until the one that was looked at before.
            let since = isBackwards ? self.time : time
            if !isBackwards { add(from: self.time, to: time) }
            let isSameSize = next.width == plane.width && next.height == plane.height
            if !isSameSize {
                if lostSince == nil { lose(since: since) }
            } else {
                try follow(in: next, at: time, since: since, hints: hints)
            }
            if isSameSize, otherWay != nil {
                if !isSearching {
                    searched = nil
                    lastSearch = -.infinity
                    faint = nil
                } else if let found = search(in: next, at: time) {
                    try take(found, in: next, at: time, since: since)
                }
            }
            if isBackwards { add(from: time, to: self.time) }
            if isSameSize { plane = next }
            self.time = time
            inSight = missing ?? time
            return isSameSize && (otherWay != nil || lostSince == nil)
        }

        /// - Parameter limit: The end of what was to be looked at.
        func finish(at limit: Double) throws {
            // Something may have changed since the last search.
            if otherWay != nil, isSearching, let found = search(in: plane, at: time, isLast: true) { try take(found, in: plane, at: time, since: time) }
            if !isBackwards { add(from: time, to: limit) }
            if missing == nil {
                inSight = limit
                hold = 0
            }
        }

        private func follow(in next: LumaPlane, at time: Double, since: Double, hints: [ScreenFollower.Shift]) throws {
            // Something lies on top of the original, and what is followed is
            // somewhere else. As soon as any of the original looks out, it is the one.
            if follower !== original, !isOriginalLost, !next.equals(plane, in: original.area) {
                switch original.step(in: next, hints: hints) {
                case .here(let rect):
                    leaveTrace(at: since)
                    follower = original
                    (piece, missing, doubtSince) = (rect, nil, nil)
                    return
                case .found(let found): return try take(found, in: next, at: time, since: since)
                case .hidden: break
                case .gone:
                    isOriginalLost = true
                    original.leave()
                }
            }
            guard lostSince == nil, !next.equals(plane, in: follower.area) else { return }
            switch follower.step(in: next, hints: hints) {
            case .here(let rect):
                missing = nil
                piece = rect
            case .found(let found) where follower === original: try take(found, in: next, at: time, since: since)
            case .found(let found):
                follower.resume(found, in: next)
                missing = nil
                piece = found.rect
            case .hidden(let rect):
                if missing == nil {
                    missing = since
                    hold = CoverFollowing.holdWhenHidden
                }
                piece = rect
            case .gone where follower !== original && !isOriginalLost:
                // The original is still under whatever lies on top of it.
                leaveTrace(at: since)
                if missing == nil {
                    missing = since
                    hold = CoverFollowing.holdWhenGone
                }
                follower = original
                piece = original.rect
                doubtSince = nil
            case .gone:
                lose(since: since)
            }
        }

        // MARK: Out of sight

        /// It isn't in sight, or it may be another one. A page that seems to be
        /// there without it can be another page with the same toolbar, so it is
        /// looked for in any case.
        private var isSearching: Bool { missing != nil || follower !== original }

        /// It waits in its last place, larger: what it hides is most likely
        /// near it.
        private func lose(since: Double) {
            leaveTrace(at: since)
            if missing == nil {
                missing = since
                hold = CoverFollowing.holdWhenGone
            }
            follower.leave()
            if follower === original { isOriginalLost = true }
            lostSince = since
            searched = nil
            lastSearch = -.infinity
            let more = max(12, follower.rect.height * 0.35)
            piece = follower.rect.insetBy(dx: -more, dy: -more)
        }

        /// Whether what has to be found again is there.
        private func search(in next: LumaPlane, at time: Double, isLast: Bool = false) -> ScreenFollower.Found? {
            guard let found = lookEverywhere(in: next, at: time, isLast: isLast) ?? faint.flatMap({ original.again($0, in: next) }) else {
                faint = nil
                return nil
            }
            // While it fades in, most of what is around it still belongs to the page
            // that goes. It is taken when it is there, or as strong as it gets. What
            // was before that is seen from there.
            if !isLast, found.strength < 0.85, found.strength > (faint?.strength ?? 0) + 0.02 {
                faint = found
                return nil
            }
            faint = nil
            return found
        }

        private func lookEverywhere(in next: LumaPlane, at time: Double, isLast: Bool) -> ScreenFollower.Found? {
            let isInSight = missing == nil
            // A page most often comes back as it was, and that is quick to see.
            if !isLast, isOriginalLost, searched == nil || !next.equals(plane, in: original.homeArea), let back = original.isBack(in: next),
               !isInSight || back.isAtHome { return back }
            guard isLast || abs(time - lastSearch) > CoverFollowing.searchEvery else { return nil }
            var rows: Range<Int>?
            if let searched {
                rows = next.changedRows(since: searched)
                if rows == nil { return nil }
            }
            searched = next
            lastSearch = time
            if isInSight, original.isAtHome(follower.rect, in: next) {
                // It was the right one all the time.
                original.resume(.init(rect: follower.rect, isAtHome: true), in: next)
                follower = original
                isOriginalLost = false
                doubtSince = nil
                return nil
            }
            return original.find(in: next, rows: rows, betterThan: isInSight ? follower.rect : nil)
        }

        private func take(_ found: ScreenFollower.Found, in next: LumaPlane, at time: Double, since: Double) throws {
            // Under something that lies on top of it it is known where it is. Only
            // its page somewhere else shows that this was wrong.
            let wasKnown = !isOriginalLost && !found.isAtHome
            let edge = doubtSince ?? lostSince ?? missing ?? since
            let other = found.isAtHome ? original : ScreenFollower(found.rect, in: next)
            guard let other else { return }
            if found.isAtHome {
                original.resume(found, in: next)
                isOriginalLost = false
            }
            follower = other
            if lostSince == nil { leaveTrace(at: since) }
            lostSince = nil
            piece = found.rect
            searched = nil
            lastSearch = -.infinity
            guard !found.isHidden else {
                // The page is as it was left, with nothing of the piece in sight.
                if missing == nil { missing = since }
                addLost(edge, since)
                doubtSince = nil
                return
            }
            missing = nil
            let known = try goBack(from: since, to: edge, with: found.rect, in: next, at: time)
            if !wasKnown { addLost(edge, known) }
            doubtSince = found.isAtHome ? nil : wasKnown ? edge : known
        }

        /// It isn't in its last place any more, or only faintly.
        private func leaveTrace(at now: Double) {
            // The last rows of it count as hidden already.
            guard missing.map({ abs(now - $0) <= CoverFollowing.holdWhenHidden }) != false else { return }
            let hold = CoverFollowing.holdWhenGone
            // Going back, it goes when it first came.
            traces.append(isBackwards ? Place(start: now - hold, end: now, rect: normalized(cover)) : Place(start: now, end: now + hold, rect: normalized(cover)))
        }

        private func addLost(_ edge: Double, _ now: Double) {
            if abs(edge - now) > 0.002 { lost.append(min(edge, now)...max(edge, now)) }
        }

        // MARK: Before it was found

        /// What it did before is best seen from the frame in which it was found:
        /// something that is only partly in sight can be followed, but not found.
        /// - Returns: Since when it is known where it was.
        private func goBack(from now: Double, to edge: Double, with found: CGRect, in next: LumaPlane, at time: Double) throws -> Double {
            guard let otherWay, let other = Trail(whole(found), in: next, at: time, isBackwards: !isBackwards) else { return now }
            let was = places.last { $0.state != .waiting && (isBackwards ? $0.start > edge - 0.001 : $0.end < edge + 0.001) }?.rect
            /// Whether this trail has had it in the same place.
            func isThere() -> Bool { was?.insetBy(dx: -0.002, dy: -0.002).contains(normalized(other.cover)) == true }
            var end = isBackwards ? edge + CoverFollowing.longestFade : edge - CoverFollowing.longestFade
            try otherWay(now, end) { plane, at in
                // Further back this trail has seen it itself, unless it was in both
                // places at once: one page fades into the other one.
                if isBackwards ? at > edge - 0.001 : at < edge - 0.001,
                   isThere() || other.missing.map({ abs(at - $0) > CoverFollowing.holdWhenHidden }) == true {
                    end = at
                    return false
                }
                return try other.look(at: plane, at: at)
            }
            try other.finish(at: end)
            // Hidden in another place than where this trail has seen it last: one of the
            // two was another page.
            let limit = other.lostSince ?? (isThere() ? nil : other.missing) ?? end, known = min(max(limit, min(now, edge)), max(now, edge))
            traces += other.traces + inSight(other.chronological).filter { isBackwards ? $0.end > edge : $0.start < edge }
            join(other, from: edge, to: now, knownFrom: known)
            // It may have been away there, too.
            let gap = min(edge, now)...max(edge, now)
            lost += other.lost.filter { $0.overlaps(gap) }.map { $0.clamped(to: gap) }
            return known
        }

        /// Puts what `other` has seen between `edge` and `now` in place of the
        /// cover that waited there.
        private func join(_ other: Trail, from edge: Double, to now: Double, knownFrom limit: Double) {
            let gap = min(edge, now)...max(edge, now), known = min(limit, now)...max(limit, now)
            let mine = chronological, theirs = other.chronological
            let lists = [mine, theirs, inSight(mine), inSight(theirs)]
            let edges = [gap, known].flatMap { [$0.lowerBound, $0.upperBound] } + lists.joined().flatMap { [$0.start, $0.end] }
            let times = Set(edges).filter { gap.contains($0) }.sorted()
            var next = [0, 0, 0, 0], joined: [Place] = []
            for (start, end) in zip(times, times.dropFirst()) {
                let middle = (start + end) / 2
                let at = lists.indices.map { list -> Place? in
                    while next[list] < lists[list].count, lists[list][next[list]].end <= middle { next[list] += 1 }
                    guard next[list] < lists[list].count, lists[list][next[list]].start <= middle else { return nil }
                    return list % 2 == 1 && !known.contains(middle) ? nil : lists[list][next[list]]
                }
                // Wherever it may have been in sight; or where its page says it was.
                guard var place = at[2] ?? at[3] ?? at[1] ?? at[0] else { continue }
                if let theirs = at[3] {
                    place.rect = place.rect.union(theirs.rect)
                    if theirs.state == .seen { place.state = .seen }
                }
                (place.start, place.end) = (start, end)
                joined.append(place)
            }
            // What was before the gap stays.
            let rest = mine.compactMap { place -> Place? in
                var place = place
                if isBackwards { place.start = max(place.start, gap.upperBound) } else { place.end = min(place.end, gap.lowerBound) }
                return place.start < place.end ? place : nil
            }
            places = isBackwards ? rest.reversed() + joined.reversed() : rest + joined
        }

        private var chronological: [Place] { isBackwards ? places.reversed() : places }

        /// Those in which some of it may have been in sight: its last rows count
        /// as hidden already.
        private func inSight(_ places: [Place]) -> [Place] {
            let hold = CoverFollowing.holdWhenHidden
            var last = -Double.infinity, next = Double.infinity, parts: [Place] = []
            let before = places.map { place -> Double in
                if place.state == .seen { last = place.end }
                return last
            }
            for (place, last) in zip(places, before).reversed() {
                switch place.state {
                case .waiting: break
                case .seen:
                    next = place.start
                    parts.append(place)
                case .hidden where last + hold < next - hold:
                    // Only right before it came, and right after it went.
                    var comes = place, goes = place
                    comes.start = max(place.start, next - hold)
                    goes.end = min(place.end, last + hold)
                    parts += [comes, goes].filter { $0.start < $0.end }
                case .hidden: parts.append(place)
                }
            }
            return parts.reversed()
        }

        private func whole(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - beyond.left, y: rect.minY - beyond.top, width: rect.width + beyond.left + beyond.right, height: rect.height + beyond.top + beyond.bottom)
        }

        private func normalized(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX / size.width, y: rect.minY / size.height, width: rect.width / size.width, height: rect.height / size.height)
        }

        private func add(from start: Double, to end: Double) {
            guard start < end else { return }
            let next = Place(start: start, end: end, rect: normalized(cover), state: lostSince != nil ? .waiting : missing != nil ? .hidden : .seen)
            if let last = places.last, last.rect == next.rect, last.state == next.state {
                if isBackwards { places[places.count - 1].start = start } else { places[places.count - 1].end = end }
            } else {
                places.append(next)
            }
        }
    }
}
