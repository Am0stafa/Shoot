import CoreGraphics
import Foundation

/// Follows a text that was read, in one direction, for as long as any of it is
/// in sight.
///
/// Text comes and goes in one way more than what a user puts a box around: it
/// is typed letter by letter, and deleted that way. When all that can be told is
/// that the text isn't there, its first half may still be, or the first quarter.
/// That is followed then, and all of its place stays covered.
nonisolated final class TextTrail {
    typealias Place = CoverFollowing.Place

    /// What was away for longer than this is in sight another time.
    static let patience = 1.0
    /// How long it is waited for while its page is there without it: some of it may
    /// come out from under what lies on it, and never enough to be read.
    private static let longestPatience = 20.0

    private var trail: CoverFollowing.Trail
    /// How much wider the text is than what is followed of it.
    private var more: CGFloat = 0
    /// Where the first letters were when it was read. A box can be too wide: some of a page that
    /// shone through was read with the text.
    private let firstInk: CGFloat
    /// From when on `trail` is the one that knows.
    private var since: Double
    /// What the ones before it have seen.
    private var known: [Place] = [], traces: [Place] = []
    private var plane: LumaPlane, time: Double
    private let isBackwards: Bool
    private(set) var isOver = false
    /// It has come into sight again since. The first frames of that may have been too little
    /// to know it by.
    private(set) var hasBeenAway = false

    /// - Parameter box: In pixels of the frame.
    init?(_ box: CGRect, in plane: LumaPlane, at time: Double, isBackwards: Bool) {
        guard let trail = CoverFollowing.Trail(box, in: plane, at: time, isBackwards: isBackwards) else { return nil }
        self.trail = trail
        self.plane = plane
        self.time = time
        self.isBackwards = isBackwards
        firstInk = trail.firstInk
        since = time
    }

    /// What is covered in the last frame, in pixels.
    var cover: CGRect { wide(trail.cover, by: more) }

    /// - Returns: false once there is nothing left to follow.
    func look(at next: LumaPlane, at time: Double, hints: [ScreenFollower.Shift] = []) throws -> Bool {
        guard !isOver else { return false }
        // What fades goes as a whole. The last frame shows more of the page under it by then.
        let before = trail.cover, wasInSight = trail.isInSight, canLeaveARest = trail.wasStrong
        let goesOn = try trail.look(at: next, at: time, hints: hints)
        if !wasInSight, trail.isInSight { hasBeenAway = true }
        if wasInSight, canLeaveARest, !trail.isInSight, let rest = try rest(of: before, in: next, at: time) {
            // Going back, the last frame was up until the one after it came.
            let edge = isBackwards ? self.time : time
            keep(until: edge)
            more += before.width - rest.cover.width
            trail = rest
            since = edge
        } else {
            isOver = !goesOn || !trail.isInSight && abs(time - trail.inSight) >= (trail.isBehind ? Self.longestPatience : Self.patience)
        }
        plane = next
        self.time = time
        return !isOver
    }

    /// - Parameter limit: The end of what there is to look at.
    func finish(at limit: Double) throws {
        guard !isOver else { return }
        try trail.finish(at: limit)
        time = limit
        isOver = true
    }

    /// How far it was in sight, see `CoverFollowing.Trail`.
    var inSight: Double { trail.inSight }
    var isInSight: Bool { !isOver && trail.isInSight }
    /// What is there now looks just as it did when it was read.
    var isAsItWas: Bool { isInSight && trail.isAsItWas }

    /// Where the text was, in the order of time, and from when or until when it
    /// has to be covered.
    var sight: (places: [Place], traces: [Place], end: Double) {
        let places = known + clipped(trail.places, until: nil)
        return (isBackwards ? places.reversed() : places, traces + trail.traces.map(wide),
                isBackwards ? trail.inSight - trail.hold : trail.inSight + trail.hold)
    }

    /// The first part of what was followed that can still be followed. There have to be some of
    /// its letters in it: an empty place would be in sight for as long as its page is there.
    private func rest(of cover: CGRect, in next: LumaPlane, at time: Double) throws -> CoverFollowing.Trail? {
        var part = cover
        while true {
            part.size.width = (part.width / 2).rounded(.up)
            guard part.width >= max(16, cover.height, firstInk) else { return nil }
            guard let rest = CoverFollowing.Trail(part, in: plane, at: self.time, isBackwards: isBackwards) else { continue }
            if try rest.look(at: next, at: time), rest.isInSight { return rest }
        }
    }

    private func keep(until edge: Double) {
        known += clipped(trail.places, until: edge)
        traces += trail.traces.map(wide)
    }

    /// What `trail` has seen while it was the one that knew.
    private func clipped(_ places: [Place], until edge: Double?) -> [Place] {
        let low = isBackwards ? edge ?? -.infinity : since, high = isBackwards ? since : edge ?? .infinity
        return places.compactMap { place in
            var place = wide(place)
            (place.start, place.end) = (max(place.start, low), min(place.end, high))
            return place.start < place.end ? place : nil
        }
    }

    private func wide(_ place: Place) -> Place {
        var place = place
        place.rect = wide(place.rect, by: more / CGFloat(plane.width))
        return place
    }

    private func wide(_ rect: CGRect, by more: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: rect.minY, width: rect.width + more, height: rect.height)
    }
}
