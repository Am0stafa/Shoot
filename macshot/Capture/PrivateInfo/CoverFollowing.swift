import CoreGraphics
import Foundation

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
        /// Ends where it can't be seen any more, instead of waiting for it to
        /// come back.
        var whileVisible = false
    }

    struct Outcome: Equatable, Sendable {
        let path: VideoCensorPath
        /// All of `span`, or with `whileVisible` only when it is in sight.
        let span: ClosedRange<Double>
    }

    enum FollowError: LocalizedError {
        case nothingToSee
        var errorDescription: String? { L("There is nothing in this box to follow. Make it a little larger.") }
    }

    /// Something that opens over it for less than this doesn't end it.
    static let patience = 1.0
    /// How much longer than it was seen a cover stays, on both sides. What
    /// scrolls out of sight counts as gone a few pixels early, and what goes with
    /// its window may fade or shrink on the way.
    static let holdWhenHidden = 0.3, holdWhenGone = 0.5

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
        var forwards: Trail?, start: LumaPlane?
        try request.frames.read(from: time, to: max(request.span.upperBound, time) + 0.001, cancellation: cancellation) { pixels, at in
            guard let plane = LumaPlane(pixels) else { throw MovieFrames.ReadError.unreadable }
            guard let trail = forwards else {
                guard let trail = Trail(request.rect, in: plane, at: time, whileVisible: request.whileVisible) else { throw FollowError.nothingToSee }
                forwards = trail
                start = plane
                return true
            }
            progress(min(1, max(0, (at - time) / length)))
            return trail.look(at: plane, at: at)
        }
        guard let forwards, let start, let backwards = Trail(request.rect, in: start, at: time, whileVisible: request.whileVisible, isBackwards: true) else {
            throw FollowError.nothingToSee
        }
        if request.span.lowerBound < time {
            try request.frames.readBackwards(from: time, to: request.span.lowerBound, cancellation: cancellation) { plane, at in
                progress(min(1, ahead + max(0, (time - at) / length)))
                return backwards.look(at: plane, at: at)
            }
        }
        forwards.end(at: request.span.upperBound)
        backwards.end(at: request.span.lowerBound)

        var span = request.span
        if request.whileVisible {
            // The frame before the one it is missing in was on screen until then.
            span = max(request.span.lowerBound, backwards.inSight - backwards.hold)...min(request.span.upperBound, forwards.inSight + forwards.hold)
        }
        let placed = [VideoCensorPath.Key(time: time, rect: request.rect, isUser: true)]
        guard let path = VideoCensorPath(keys: backwards.keys + placed + forwards.keys, lost: backwards.lost + forwards.lost, followed: span) else {
            throw FollowError.nothingToSee
        }
        return Outcome(path: path, span: span)
    }

    /// Where the piece was in one frame after the other, in one direction.
    final class Trail {
        private(set) var keys: [VideoCensorPath.Key] = []
        private(set) var lost: [ClosedRange<Double>] = []
        /// How far it was in sight. Forwards, until the first frame without it;
        /// backwards, from the first frame with it.
        private(set) var inSight: Double
        /// How much further to cover it, to be safe.
        private(set) var hold = 0.0

        private let follower: ScreenFollower
        private let size: CGSize
        private let whileVisible: Bool, isBackwards: Bool
        /// The last frame, and what was covered in it, in pixels.
        private var plane: LumaPlane, time: Double, cover: CGRect
        /// Since when it isn't in sight, and since when nobody knows where it is.
        private var missing: Double?, lostSince: Double?
        private var lastSearch = -Double.infinity

        init?(_ rect: CGRect, in plane: LumaPlane, at time: Double, whileVisible: Bool, isBackwards: Bool = false) {
            size = CGSize(width: plane.width, height: plane.height)
            let box = CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
            guard let follower = ScreenFollower(box, in: plane) else { return nil }
            self.follower = follower
            self.plane = plane
            self.time = time
            self.whileVisible = whileVisible
            self.isBackwards = isBackwards
            inSight = time
            cover = box
        }

        /// - Returns: false when there is nothing more to look for.
        func look(at next: LumaPlane, at time: Double) -> Bool {
            // Going back, a frame showed until the one that was looked at before.
            let since = isBackwards ? self.time : time
            if next.width != plane.width || next.height != plane.height {
                if lostSince == nil { lose(since: since) }
                add(at: time)
                return false
            }
            if let lostSince {
                if !next.equals(plane), isFound(in: next, at: time) {
                    lost.append(min(lostSince, since)...max(lostSince, since))
                    self.lostSince = nil
                    missing = nil
                    cover = follower.rect
                }
            } else if !next.equals(plane, in: follower.area) {
                switch follower.step(in: next) {
                case .here(let rect):
                    missing = nil
                    cover = rect
                case .hidden(let rect):
                    if missing == nil {
                        missing = since
                        hold = CoverFollowing.holdWhenHidden
                    }
                    cover = rect
                case .gone:
                    lose(since: since)
                }
            }
            add(at: time)
            plane = next
            self.time = time
            guard let missing else {
                inSight = time
                return true
            }
            inSight = missing
            return !whileVisible || abs(time - missing) < CoverFollowing.patience
        }

        /// - Parameter limit: The end of what was to be looked at. Where it only
        ///   had to be followed while it is in sight, it isn't lost at the end
        ///   but gone.
        func end(at limit: Double) {
            if let lostSince, !whileVisible { lost.append(min(lostSince, limit)...max(lostSince, limit)) }
            lostSince = nil
            if missing == nil {
                inSight = limit
                hold = 0
            }
        }

        private func isFound(in next: LumaPlane, at time: Double) -> Bool {
            if follower.isBack(in: next) { return true }
            guard abs(time - lastSearch) > 0.1 else { return false }
            // Anywhere: its window may have moved in between.
            lastSearch = time
            return follower.find(in: next) != nil
        }

        /// It waits in its last place, larger: what it hides is most likely
        /// near it.
        private func lose(since: Double) {
            if missing == nil {
                missing = since
                hold = CoverFollowing.holdWhenGone
            }
            lostSince = since
            lastSearch = -.infinity
            let more = max(12, follower.rect.height * 0.35)
            cover = follower.rect.insetBy(dx: -more, dy: -more)
        }

        private func add(at time: Double) {
            let rect = CGRect(x: cover.minX / size.width, y: cover.minY / size.height, width: cover.width / size.width, height: cover.height / size.height)
            if keys.last?.rect == rect {
                // Going back, it has been there since this frame.
                if isBackwards { keys[keys.count - 1].time = time }
            } else {
                keys.append(.init(time: time, rect: rect))
            }
        }
    }
}
