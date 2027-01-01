import Accelerate
import CoreGraphics
import Foundation

/// Finds a piece of the screen again in the next frame, to the pixel.
///
/// A screen recording is not a film of the world: what moves in it is moved as
/// it is, by whole pixels, and by any distance between two frames. So the piece
/// is compared with the frame itself, not tracked as an object. It is cut into
/// small blocks that vote on every place it could be, each by the shape of what
/// is in it: text keeps its shape while it fades, is highlighted or selected,
/// and the blocks that a pointer or the edge of a window hides don't outvote
/// the others. What lies around the piece votes too. It still knows where the
/// page is when all but the last row of the piece has scrolled out of sight.
///
/// The rows of a list look alike but for a letter or two, and a list often
/// scrolls by whole rows. The next row is then where the piece was, and nearly
/// passes for it. Two things tell them apart. A letter that is another one in
/// the middle of a line that is otherwise the same speaks against a place. And
/// what is at the piece's place now is looked up in the frame before: a page
/// that moved explains every letter of it.
///
/// The first frame may show two things at once: a window fades in, and the page
/// under it shines through. Whatever gets much stronger while the rest of the
/// piece goes was never a part of it.
nonisolated final class ScreenFollower {

    struct Shift: Hashable, Sendable {
        var x: Int
        var y: Int
        static let zero = Shift(x: 0, y: 0)
    }

    enum Step: Equatable {
        /// Some of the piece is in sight. Where all of it is, in pixels of the
        /// frame from its top-left corner.
        case here(CGRect)
        /// The page it is on is still there, but nothing of the piece: it has
        /// scrolled under something, or something has opened over it. The last
        /// rows of a line of text have so little in them that they count as
        /// nothing, so this can come a few pixels before the end of it.
        case hidden(CGRect)
        /// In sight again, and nothing says how its page got there. It may have been
        /// away meanwhile (`isVague`).
        case found(Found)
        case gone
    }

    private struct Block {
        let x: Int, y: Int, width: Int, height: Int
        /// Where its values start; they have a mean of 0 and a length of 1. Before
        /// that the length was `strength`.
        let values: Int, strength: Float
        /// 0 for the piece itself, 1 to 4 for what is above, below, left and right.
        let part: Int
        /// How strong whatever was there was in the first frame.
        var atFirst: Float
        /// It has moved along with the piece.
        var isPage = false
    }
    private struct Row { let x: Int, y: Int, width: Int, values: Int }

    /// What the piece looked like in one frame. Offsets are from its corner.
    private struct Look {
        var blocks: [Block] = []
        var rows: [Row] = []
        var values: [Float] = []
        var own = 0, around = 0
    }

    private struct Votes {
        /// Blocks that are there, and those that could be: they are inside the
        /// frame. The piece itself first, then its four sides.
        var there = SIMD8<Int32>(), possible = SIMD8<Int32>()
        /// Blocks of the piece that are there and haven't shone through it at first,
        /// those of them that leave no doubt, and those as strong as ever.
        var seen = 0, clear = 0, strongAsEver = 0
        /// Blocks of everything that leave no doubt.
        var exact = 0
        var weight: Float = 0, all: Float = 0
        var ownTotal = 0
        /// How strong everything in the piece's place is, and how strong it was at first.
        var ownNow: Float = 0, ownAtFirst: Float = 0
        /// Lines of text that are there exactly.
        var lines = 0
        /// Those of them with something else in their middle.
        var changedLines = 0
        /// The same for the lines of the piece itself.
        var ownChangedLines = 0
        /// How strong the blocks are that are there, and how strong they were.
        var strong: Float = 0, full: Float = 0

        /// Of what is there, compared with what it was.
        var strength: Float { full > 0 ? strong / full : 1 }

        /// For comparing places, 1 at most. Blocks that would be outside of the
        /// frame count a little against a place, or a corner of the frame would
        /// win with the two blocks that fit.
        var rank: Float { all > 0 ? (weight - 6 * Float(changedLines)) / all : 0 }

        /// What is there is there as it was, and not half of another page already.
        var isClear: Bool { exact * 10 >= Int(there.wrappedSum()) * 8 && strength > 0.85 }

        /// Every single block is there as it was.
        var isExact: Bool { exact >= 8 && exact == Int(possible.wrappedSum()) }

        /// Whether this is the place, whatever is to be seen of the piece.
        var isSure: Bool {
            if there[0] >= 3, there[0] * 20 >= possible[0] * 9 { return true }
            // Few blocks, but each to the letter: the rest is under something.
            if exact >= 10, changedLines == 0 { return true }
            var around: Int32 = 0, fits: Int32 = 0
            for part in 1...4 {
                // One side is enough: the others can be under a title bar.
                if there[part] >= 5, there[part] * 10 >= possible[part] * 7 { return true }
                around += possible[part]
                fits += there[part]
            }
            return fits >= 8 && fits * 20 >= around * 9
        }

        /// What was around it in an earlier frame still is.
        var isAmongTheSame: Bool {
            var around: Int32 = 0, fits: Int32 = 0
            for part in 1...4 {
                around += possible[part]
                fits += there[part]
            }
            return fits >= 5 && fits * 20 >= around * 9 && changedLines * 4 <= max(4, lines)
        }

        /// About half of the piece is there, and nothing in it is different.
        var isMostly: Bool { there[0] >= 3 && there[0] * 20 >= possible[0] * 9 && ownChangedLines == 0 }

        /// Nearly all of the piece is there and nothing in it is different.
        var showsAll: Bool { there[0] >= 3 && there[0] * 10 >= possible[0] * 8 && ownChangedLines == 0 }
        var isWhole: Bool { showsAll && !isAnotherLine }

        /// What is around it is what was around the piece, but for one side: a
        /// toolbar stays when the page scrolls. Left and right of it is often the
        /// rest of its line, which another page can show as well, so what is above
        /// or below has to be there. Those rows also give another row of a list
        /// away, by a letter here and there.
        var isAtHome: Bool {
            func fits(_ part: Int) -> Bool? { possible[part] >= 5 ? there[part] * 10 >= possible[part] * 7 : nil }
            let sides = (1...4).compactMap(fits), rows = (1...2).compactMap(fits)
            return !sides.isEmpty && sides.filter { $0 }.count >= max(1, sides.count - 1) && (rows.isEmpty || rows.contains(true))
                && changedLines * 4 <= max(4, lines)
        }

        /// For comparing places: the piece itself before anything that only
        /// resembles it, however much of its surroundings there is.
        var standing: Float { isWhole ? rank + 1 : rank }

        /// A letter here and there, in line after line: these are other lines.
        var isAnotherLine: Bool { changedLines >= 3 && changedLines * 2 >= lines }

        /// The page around it is there. Only what is above and below counts: left and
        /// right of it is often the desktop, which stays whatever the window shows.
        var showsPage: Bool {
            let rows = (1...2).filter { possible[$0] >= 5 }
            return rows.isEmpty || rows.contains { there[$0] >= 5 && there[$0] * 20 >= possible[$0] * 9 }
        }

        /// Something of the piece is in sight. By chance, one block in fifty of
        /// any text looks like one of the piece.
        var showsPiece: Bool {
            ownTotal < 3 || clear >= 2 && clear * 25 >= Int(possible[0]) || seen > 0 && seen * 10 >= Int(possible[0]) * 3
        }
    }

    /// The piece in the last frame, in pixels.
    private(set) var rect: CGRect
    /// How far it last moved between two frames.
    private(set) var motion = Shift.zero
    /// Whether nothing of it was in sight in the last frame.
    private(set) var isHidden = false
    /// Whether little was left of its page since it went out of sight. Something
    /// large may lie on top of it, or there is another page under the same title bar.
    private(set) var isVague = false
    private var first: Look
    /// The piece itself as it was last, when it no longer looks as it did.
    private var latest: Look?
    private var previous: LumaPlane
    /// The frame it was first seen in, and where.
    private let start: (plane: LumaPlane, rect: CGRect)
    /// What was around it there, in enough blocks to tell the rows of a list
    /// apart.
    private lazy var home = Self.look(at: start.rect, margin: margin, in: start.plane, buffer: buffer, aroundLimit: 120)
    /// Whether nothing else in that frame read the same.
    private lazy var isOnly = !places(in: start.plane).contains { x, y in
        (abs(x - Int(start.rect.minX)) > 2 || abs(y - Int(start.rect.minY)) > 2) && vote(first, x, y, in: start.plane).showsAll
    }
    /// For what is left of it when something lies on it.
    private lazy var strips = StripComparison(start.rect, in: start.plane)
    /// How strong it has been with all of it in sight, compared with the first frame. More
    /// than 1 when it was still fading in then.
    private var level: Float = 1
    /// What is this much stronger than that was only shining through at first. A line that
    /// is no longer selected, or no longer in the shade, stays below.
    private static let rise: Float = 1.8
    /// How far from its left side there is something in it that can be followed.
    var firstInk: CGFloat {
        let ends = first.blocks.filter { $0.part == 0 }.map { $0.x + $0.width }.sorted()
        return ends.count < 3 ? 0 : CGFloat(ends[2])
    }
    /// Whether what was in sight of it last was no weaker than it should be. If not it was
    /// fading, and what is in its place next is something else.
    private(set) var wasStrong = true
    private static let asEver: ClosedRange<Float> = 0.55...1.35
    /// Short pieces of its own rows, for looking through whole frames.
    private let seek: Look
    /// The last frame in which its page was there without a doubt, and where it
    /// was. The very last one can be half of another page already.
    private var clear: (plane: LumaPlane, rect: CGRect, isHidden: Bool)
    /// How its place looked then, once the page has gone.
    private var left: (look: Look, rect: CGRect, isHidden: Bool)?
    private var originX: Int, originY: Int
    private let margin: (x: Int, y: Int)
    private let buffer: UnsafeMutablePointer<Float>
    private static let bufferSize = 1 << 16

    /// What it looks at in a frame in which nothing has moved.
    var area: CGRect { rect.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y)) }

    /// - Parameter plane: Must not change while it is followed.
    /// - Returns: nil when there is nothing in or around `rect` to know it by.
    init?(_ rect: CGRect, in plane: LumaPlane) {
        let piece = rect.integral.intersection(plane.bounds)
        guard !piece.isNull, piece.width >= 2, piece.height >= 2 else { return nil }
        self.rect = piece
        start = (plane, piece)
        clear = (plane, piece, false)
        originX = Int(piece.minX)
        originY = Int(piece.minY)
        margin = (min(400, max(140, Int(piece.height * 8))), min(200, max(40, Int(piece.height * 3))))
        previous = plane
        buffer = .allocate(capacity: Self.bufferSize)
        buffer.initialize(repeating: 0, count: Self.bufferSize)
        first = Self.look(at: piece, margin: margin, in: plane, buffer: buffer)
        seek = Self.seek(first, height: Int(piece.height))
        guard first.own >= 3 || first.around >= 8 else { return nil }
    }

    deinit { buffer.deallocate() }

    // MARK: Following

    private typealias Place = (x: Int, y: Int, votes: Votes)

    /// The best of what the piece looked like at first and last.
    private func votes(_ x: Int, _ y: Int, in plane: LumaPlane) -> Votes {
        let votes = vote(first, x, y, in: plane)
        guard let latest else { return votes }
        let other = vote(latest, x, y, in: plane)
        return other.rank > votes.rank ? other : votes
    }

    /// Looks for the piece in the next frame.
    /// - Parameters:
    ///   - plane: Must not change while the piece is followed.
    ///   - hints: How far other things moved between the same frames.
    func step(in plane: LumaPlane, hints: [Shift] = []) -> Step {
        defer { previous = plane }
        let from = (x: originX, y: originY), step = whereItIs(in: plane, hints: hints)
        switch step {
        case .here, .found: return step
        case .hidden, .gone:
            // A strip of it is too little to be found. But it goes along with its page.
            for hint in hints where hint != .zero && strips.isAnyThere(at: from.x + hint.x, from.y + hint.y, in: plane, level: level) {
                return finish((from.x + hint.x, from.y + hint.y, votes(from.x + hint.x, from.y + hint.y, in: plane)), in: plane)
            }
            return step
        }
    }

    private func whereItIs(in plane: LumaPlane, hints: [Shift]) -> Step {
        let same = votes(originX, originY, in: plane)
        if same.isExact { return finish((originX, originY, same), in: plane) }

        let likely = Set(([motion] + hints).filter { $0 != .zero })
        switch whatMoved(to: plane, likely: likely) {
        case .nothing:
            if same.isSure { return stay((originX, originY, same), in: plane) }
            // Neither it nor anything around it, although nothing moved: one page
            // has faded into another, or something empty lies on top of them all.
            return gone(in: plane)
        case .page(let shift):
            // If that was the page the piece is on, it is there now, whatever
            // is in its old place. If not, something moved over it, and what is
            // left of the page is where it was.
            let there = votes(originX + shift.x, originY + shift.y, in: plane)
            if there.isSure, !there.isAnotherLine { return finish((originX + shift.x, originY + shift.y, there), in: plane) }
            if same.isSure, same.changedLines == 0 { return stay((originX, originY, same), in: plane) }
        case .unclear:
            if same.isSure, same.rank >= 0.6, same.changedLines == 0 { return finish(refined(same, in: plane), in: plane) }
        }

        var best: Place = (originX, originY, same), second: Place?
        func consider(_ x: Int, _ y: Int, _ look: Look) {
            let place: Place = (x, y, vote(look, x, y, in: plane))
            let isOther = abs(best.x - x) > 2 || abs(best.y - y) > 2
            if place.votes.standing > best.votes.standing {
                if isOther { second = best }
                best = place
            } else if isOther, place.votes.standing > second?.votes.standing ?? 0 {
                second = place
            }
        }
        /// Whether it is as good as that, and no place further away can be better.
        func isFound(_ rank: Float) -> Bool { best.votes.isWhole && best.votes.rank >= rank }
        for look in [first] + (latest.map { [$0] } ?? []) {
            for hint in likely { consider(originX + hint.x, originY + hint.y, look) }
            if isFound(0.985) { break }
            for hint in likely {
                for (x, y) in peaks(look, xs: originX + hint.x - 3...originX + hint.x + 3, ys: originY + hint.y - 6...originY + hint.y + 6, in: plane, count: 2) {
                    consider(x, y, look)
                }
            }
            // It goes on as it did. A page between two pixels is never exact.
            if isFound(0.75) { break }
            // A page scrolls up and down, or sideways, by any distance.
            for (x, y) in peaks(look, xs: originX...originX, ys: -Int(rect.height)...plane.height, in: plane, count: 16) { consider(x, y, look) }
            if isFound(0.9) { break }
            for (x, y) in peaks(look, xs: -Int(rect.width)...plane.width, ys: originY...originY, in: plane, count: 6) { consider(x, y, look) }
            if isFound(0.8) { break }
            // A window goes anywhere, but not far from one frame to the next.
            for center in Set([Shift.zero, motion]) {
                for (x, y) in peaks(look, xs: originX + center.x - 96...originX + center.x + 96, ys: originY + center.y - 96...originY + center.y + 96,
                                    in: plane, count: 6, rows: 4) { consider(x, y, look) }
            }
            if isFound(0.6) { break }
        }
        let isSame = abs(best.x - originX) <= 2 && abs(best.y - originY) <= 2
        if best.votes.isSure, !best.votes.isAnotherLine {
            if isSame { return stay(best, orAt: second, in: plane) }
            // What still looks out where it was hasn't moved. This is another one.
            if max(abs(best.x - originX), abs(best.y - originY)) > 3, same.changedLines == 0, case .here(let rect) = gone(in: plane) { return .here(rect) }
            // Nothing but its looks speaks for another place, so they have to be
            // its own, and what is around it has to be what was there in the last
            // frame or in the first.
            if best.votes.isMostly {
                let before = Self.look(at: rect, margin: margin, in: previous, buffer: buffer, aroundLimit: 60)
                if vote(before, best.x, best.y, in: plane).isAmongTheSame { return finish(best, orAt: second, in: plane) }
                if isAtHome(best.x, best.y, in: plane) {
                    if isVague { return .found(.init(rect: CGRect(x: CGFloat(best.x), y: CGFloat(best.y), width: rect.width, height: rect.height), isAtHome: true)) }
                    return finish(best, orAt: second, in: plane)
                }
            }
        }
        // Only the last rows of it are left, and they go on as before.
        if likely.contains(Shift(x: best.x - originX, y: best.y - originY)), best.votes.changedLines == 0,
           best.votes.exact >= 5 || best.votes.there.wrappedSum() >= 10 { return finish(best, in: plane) }
        // A corner of the page still looks out from under what lies on it.
        if same.exact >= 5, same.changedLines == 0 { return stay((originX, originY, same), in: plane) }
        return gone(in: plane)
    }

    /// Nobody knows where its page is. But it hasn't gone for as long as any of it is
    /// where it was.
    private func gone(in plane: LumaPlane) -> Step {
        guard strips.isAnyThere(at: originX, originY, in: plane, level: level) else { return .gone }
        (isHidden, isVague) = (false, false)
        return .here(rect)
    }

    /// Whether anything of the piece is in sight there.
    private func shows(_ place: Place, in plane: LumaPlane) -> Bool {
        place.votes.showsPiece || strips.isAnyThere(at: place.x, place.y, in: plane, level: level)
    }

    /// The same place, or the one next to it: a page can creep on by less than
    /// a pixel in a frame.
    private func refined(_ votes: Votes, in plane: LumaPlane) -> Place {
        var best: Place = (originX, originY, votes)
        guard votes.rank < 0.9 else { return best }
        for (x, y) in peaks(first, xs: originX - 2...originX + 2, ys: originY - 2...originY + 2, in: plane, count: 1) {
            let near = self.votes(x, y, in: plane)
            if near.isSure, near.rank > best.votes.rank { best = (x, y, near) }
        }
        return best
    }

    /// Nothing says that its page has moved. What is still there may only be the
    /// desktop, or another page around the same place.
    private func stay(_ place: Place, orAt second: Place? = nil, in plane: LumaPlane) -> Step {
        let place = risen(place, in: plane), isInSight = shows(place, in: plane)
        guard isInSight || place.votes.showsPage else { return .gone }
        if !isInSight, !isVague {
            let before = Self.look(at: clear.rect, margin: margin, in: clear.plane, buffer: buffer, aroundLimit: 60)
            isVague = !vote(before, place.x, place.y, in: plane).isAmongTheSame
        }
        return finish(place, orAt: second, in: plane)
    }

    private func finish(_ place: Place, orAt second: Place? = nil, in plane: LumaPlane) -> Step {
        accept(place, in: plane)
        if place.votes.isClear, !isVague { clear = (plane, rect, isHidden) }
        guard !isHidden else { return .hidden(rect) }
        // Two places that are as good: it is in both.
        if place.votes.rank < 0.97, let second, second.votes.isWhole, second.votes.rank > place.votes.rank - 0.02 {
            return .here(rect.union(CGRect(x: CGFloat(second.x), y: CGFloat(second.y), width: rect.width, height: rect.height)))
        }
        return .here(rect)
    }

    /// Whether what is in its place looks just as it did in the first frame, to the letter.
    func isAsItWas(in plane: LumaPlane) -> Bool {
        LookComparison().isSame(start.plane, start.rect, plane, movedBy: Shift(x: originX - Int(start.rect.minX), y: originY - Int(start.rect.minY)))
    }

    // MARK: Finding it again

    struct Found: Equatable {
        let rect: CGRect
        /// The page around it is the one it was on. Otherwise it can be another
        /// one that reads the same.
        let isAtHome: Bool
        /// The page is as it was left, and nothing of the piece was in sight
        /// then.
        var isHidden = false
        /// How strong it is, compared with the first frame. Less than 1 while it
        /// fades in, or as long as something half transparent lies on it.
        var strength: Float = 1
    }

    /// Where `isBack` looks.
    var homeArea: CGRect { left.map { area.union($0.rect.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y))) } ?? area }

    /// The page goes away. To know it again, however little of the piece is to
    /// be seen on it.
    func leave() {
        left = (Self.look(at: clear.rect, margin: margin, in: clear.plane, buffer: buffer, aroundLimit: 60), clear.rect, clear.isHidden)
    }

    /// Whether the piece is where it was last, or the page is as it was left.
    func isBack(in plane: LumaPlane) -> Found? {
        let votes = vote(first, originX, originY, in: plane)
        if votes.isWhole, let found = found(originX, originY, votes, in: plane) { return found }
        guard let left else { return nil }
        let same = vote(left.look, Int(left.rect.minX), Int(left.rect.minY), in: plane)
        guard same.exact >= 12, same.exact * 10 >= Int(same.possible.wrappedSum()) * 9, same.changedLines == 0 else { return nil }
        return Found(rect: left.rect, isAtHome: true, isHidden: left.isHidden, strength: same.strength)
    }

    /// What was found in the frame before, in this one.
    func again(_ before: Found, in plane: LumaPlane) -> Found? {
        let x = Int(before.rect.minX), y = Int(before.rect.minY), votes = vote(first, x, y, in: plane)
        return votes.isWhole ? found(x, y, votes, in: plane) : nil
    }

    /// One that was there several times counts only on its own page.
    private func found(_ x: Int, _ y: Int, _ votes: Votes, in plane: LumaPlane) -> Found? {
        let isAtHome = isAtHome(x, y, in: plane)
        guard isAtHome || isOnly else { return nil }
        return Found(rect: CGRect(x: CGFloat(x), y: CGFloat(y), width: rect.width, height: rect.height), isAtHome: isAtHome, strength: votes.strength)
    }

    /// Looks for all of the piece in the whole frame, as it first looked.
    /// - Parameters:
    ///   - rows: Where the frame is another one than when it was last searched.
    ///   - current: What is followed now. Only something better counts.
    func find(in plane: LumaPlane, rows: Range<Int>? = nil, betterThan current: CGRect? = nil) -> Found? {
        guard first.own >= 6 else { return nil }
        var best: (found: Found, rank: Float)?
        for (x, y) in places(in: plane, rows: rows) {
            if let current, abs(CGFloat(x) - current.minX) <= 2, abs(CGFloat(y) - current.minY) <= 2 { continue }
            let votes = vote(first, x, y, in: plane)
            guard votes.isWhole, votes.there[0] >= 6, votes.rank > best?.rank ?? 0, let found = found(x, y, votes, in: plane) else { continue }
            best = (found, votes.rank)
        }
        guard let best else { return nil }
        if let current, vote(first, Int(current.minX), Int(current.minY), in: plane).rank + 0.05 > best.rank { return nil }
        return best.found
    }

    /// Goes on from where it was found again.
    func resume(_ found: Found, in plane: LumaPlane) {
        let x = Int(found.rect.minX), y = Int(found.rect.minY)
        if x != originX || y != originY { accept((x, y, vote(first, x, y, in: plane)), in: plane) }
        isHidden = found.isHidden
        isVague = false
        clear = (plane, rect, isHidden)
        previous = plane
    }

    /// Whether what is at `rect` is on the page it was on in the first frame.
    func isAtHome(_ rect: CGRect, in plane: LumaPlane) -> Bool { isAtHome(Int(rect.minX), Int(rect.minY), in: plane) }

    private func isAtHome(_ x: Int, _ y: Int, in plane: LumaPlane) -> Bool {
        // With nothing around it there is nothing to compare.
        guard home.around >= 5 else { return isOnly }
        // The first frame may have shown only a part of what is around it.
        return vote(home, x, y, in: plane).isAtHome || left.map { vote($0.look, x, y, in: plane).isAtHome } == true
    }

    /// Everywhere in a frame where a short piece of one of its rows fits.
    private func places(in plane: LumaPlane, rows: Range<Int>? = nil) -> [(Int, Int)] {
        let xs = -8...plane.width
        let top = max(-8, (rows?.lowerBound ?? 0) - Int(rect.height)), bottom = min(plane.height, rows?.upperBound ?? plane.height)
        guard top <= bottom, xs.count < Self.bufferSize / 4 else { return [] }
        var found: [(x: Int, y: Int, score: Float)] = []
        var scores = [Float](repeating: 0, count: xs.count)
        for row in seek.rows {
            for y in top...bottom where (0..<plane.height).contains(y + row.y) {
                guard correlate(row, seek, xs: xs, y: y + row.y, in: plane, into: &scores) else { continue }
                var most: Float = 0
                vDSP_maxv(scores, 1, &most, vDSP_Length(scores.count))
                guard most > 0.7 else { continue }
                var index = 0
                while index < scores.count {
                    guard scores[index] > 0.7 else { index += 1; continue }
                    while index + 1 < scores.count, scores[index + 1] > scores[index] { index += 1 }
                    found.append((xs.lowerBound + index, y, scores[index]))
                    index += 3
                }
            }
        }
        // What fits everywhere, like a dotted line, can't be found again.
        var places: [(Int, Int)] = []
        for place in found.sorted(by: { $0.score > $1.score }).prefix(4_000) {
            guard !places.contains(where: { abs($0.0 - place.x) <= 2 && abs($0.1 - place.y) <= 2 }) else { continue }
            places.append((place.x, place.y))
            if places.count == 64 { break }
        }
        return places
    }

    /// The part of its best rows with the most in it.
    private static func seek(_ look: Look, height: Int) -> Look {
        var seek = Look()
        for row in look.rows.filter({ (0..<height).contains($0.y) }).prefix(2) {
            let width = min(row.width, 96)
            var values = Array(look.values[row.values..<row.values + row.width]), best = 0, most: Float = -1
            for offset in stride(from: 0, through: row.width - width, by: 8) {
                var squares: Float = 0
                values.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + offset, 1, &squares, vDSP_Length(width)) }
                if squares > most { (best, most) = (offset, squares) }
            }
            values = Array(values[best..<best + width])
            var mean: Float = 0, squares: Float = 0
            vDSP_meanv(values, 1, &mean, vDSP_Length(width))
            values = vDSP.add(-mean, values)
            vDSP_svesq(values, 1, &squares, vDSP_Length(width))
            values = vDSP.multiply(1 / max(squares.squareRoot(), 0.000_1), values)
            seek.rows.append(Row(x: row.x + best, y: row.y, width: width, values: seek.values.count))
            seek.values += values
        }
        return seek
    }

    private func accept(_ place: Place, in plane: LumaPlane) {
        let place = risen(place, in: plane), shift = Shift(x: place.x - originX, y: place.y - originY)
        if shift != .zero {
            motion = shift
            forgetWhatStays(from: originX, originY, to: place.x, place.y, in: plane)
        }
        originX = place.x
        originY = place.y
        rect = CGRect(x: CGFloat(place.x), y: CGFloat(place.y), width: rect.width, height: rect.height)
        isHidden = !shows(place, in: plane)
        if !isHidden {
            isVague = false
            wasStrong = place.votes.strongAsEver * 4 >= Int(place.votes.there[0])
        }
        // The next frame may look like this one and no longer like the first.
        // Only the piece itself: what is around it now may be a window that has
        // been moved next to it and goes on. As long as it does look like the
        // first, nothing can add up.
        if place.votes.there[0] * 10 >= place.votes.possible[0] * 9 {
            latest = nil
        } else if place.votes.there[0] * 10 >= place.votes.possible[0] * 6, place.votes.possible[0] > 3, place.votes.ownChangedLines == 0 {
            var look = Self.look(at: rect, margin: nil, in: plane, buffer: buffer)
            for (index, block) in look.blocks.enumerated() {
                look.blocks[index].atFirst = Self.strength(start.plane, Int(start.rect.minX) + block.x, Int(start.rect.minY) + block.y, block.width, block.height, buffer)
            }
            latest = look
        }
    }

    /// The same place once more when all of the piece is there and stronger than ever: it was
    /// still fading in. All of its letters are stronger then. What shone through it only gets
    /// stronger while they get weaker.
    private func risen(_ place: Place, in plane: LumaPlane) -> Place {
        guard place.votes.showsAll, place.votes.ownNow > place.votes.ownAtFirst * level else { return place }
        let rises = first.blocks.filter { $0.part == 0 }.map { block -> Float in
            let left = place.x + block.x, top = place.y + block.y
            guard left >= 0, top >= 0, left + block.width <= plane.width, top + block.height <= plane.height else { return 0 }
            return Self.strength(plane, left, top, block.width, block.height, buffer) / max(1, block.atFirst)
        }.sorted()
        guard let rise = rises.dropFirst(rises.count / 3).first, rise > level else { return place }
        level = rise
        return (place.x, place.y, votes(place.x, place.y, in: plane))
    }

    /// What stands still while the page moves isn't part of it: a title bar, a
    /// toolbar. It must not say later that the page is where it was.
    private func forgetWhatStays(from x: Int, _ y: Int, to newX: Int, _ newY: Int, in plane: LumaPlane) {
        let came = exact(first, newX, newY, in: plane), stayed = exact(first, x, y, in: plane), was = exact(first, x, y, in: previous)
        var kept: [Block] = []
        kept.reserveCapacity(first.blocks.count)
        for (index, var block) in first.blocks.enumerated() {
            if came[index], !stayed[index] { block.isPage = true }
            if block.part != 0, !block.isPage, stayed[index], was[index], !came[index] { continue }
            kept.append(block)
        }
        guard kept.count < first.blocks.count else { return first.blocks = kept }
        first.blocks = kept
        first.around = kept.count - first.own
        let height = Int(rect.height)
        first.rows.removeAll { row in
            !(0..<height).contains(row.y) && !kept.contains { $0.part != 0 && $0.y - 4 <= row.y && row.y < $0.y + $0.height + 4 }
        }
    }

    // MARK: Where a page went

    private enum Moved {
        /// What is at the piece's place now came from this far away.
        case page(Shift)
        /// All of it is as it was in the last frame.
        case nothing
        case unclear
    }

    /// Looks up in the last frame what is at the piece's place now.
    private func whatMoved(to plane: LumaPlane, likely: Set<Shift>) -> Moved {
        guard plane.width == previous.width, plane.height == previous.height else { return .unclear }
        // With the piece out of sight only its surroundings can tell, and in a list
        // few letters of them are different.
        let now = Self.look(at: rect, margin: margin, in: plane, buffer: buffer, aroundLimit: isHidden ? 160 : 28)
        guard now.blocks.count >= 8 else { return .unclear }
        let stayed = exact(now, originX, originY, in: previous)
        guard stayed.contains(false) else { return .nothing }

        var best: (shift: Shift, worth: Int, came: [Bool])?
        func consider(_ shift: Shift) {
            guard shift != .zero else { return }
            let came = exact(now, originX - shift.x, originY - shift.y, in: previous)
            var worth = zip(now.blocks, came).reduce(0) { $0 + ($1.1 ? ($1.0.part == 0 ? 2 : 1) : 0) }
            guard worth > best?.worth ?? 0 else { return }
            // The rows of a list come from every other row, but for a letter.
            worth -= 8 * changedLines(now, came).all
            if worth > best?.worth ?? 0 { best = (shift, worth, came) }
        }
        let all = now.blocks.reduce(0) { $0 + ($1.part == 0 ? 2 : 1) }
        likely.forEach(consider)
        if (best?.worth ?? 0) * 100 < all * 97 {
            for (x, y) in peaks(now, xs: originX...originX, ys: -Int(rect.height)...plane.height, in: previous, count: 32) { consider(Shift(x: originX - x, y: originY - y)) }
        }
        if (best?.worth ?? 0) * 100 < all * 60 {
            for (x, y) in peaks(now, xs: -Int(rect.width)...plane.width, ys: originY...originY, in: previous, count: 4) { consider(Shift(x: originX - x, y: originY - y)) }
        }
        guard let best else { return .unclear }

        var own = 0, ownCame = 0, ownStayed = 0, came = 0, onlyCame = 0, isNew = 0
        for index in now.blocks.indices {
            if now.blocks[index].part == 0 {
                own += 1
                if best.came[index] { ownCame += 1 }
                if stayed[index] { ownStayed += 1 }
            }
            if best.came[index] { came += 1 }
            if best.came[index], !stayed[index] { onlyCame += 1 }
            if !best.came[index], !stayed[index] { isNew += 1 }
        }
        if !isHidden, own >= 4 {
            if ownCame * 2 < own || ownCame < ownStayed { return .unclear }
            if ownCame > ownStayed { return .page(best.shift) }
        }
        // Its place is empty now, or was under something, or the same text is there
        // again: what is around it
        // tells, but for what stands still there, like a title bar. In a list most
        // of the letters are the same as before, and only a few give it away.
        let changed = changedLines(now, best.came).all
        guard came >= 8, came * 10 >= (came + isNew) * 7, changed <= 1 else { return .unclear }
        return onlyCame >= 6 || onlyCame >= 2 && changedLines(now, stayed).all > changed ? .page(best.shift) : .unclear
    }

    /// Which blocks of a look are at a place exactly as they were.
    private func exact(_ look: Look, _ x: Int, _ y: Int, in plane: LumaPlane) -> [Bool] {
        look.values.withUnsafeBufferPointer { values in
            look.blocks.map { block in
                let left = x + block.x, top = y + block.y
                guard left >= 0, top >= 0, left + block.width <= plane.width, top + block.height <= plane.height else { return false }
                return Self.compare(values.baseAddress! + block.values, plane, left, top, block.width, block.height, buffer).match > Self.exactMatch
            }
        }
    }

    // MARK: Votes

    /// From this much alike two blocks are the same but for a codec's noise; a
    /// digit that is another one is well below.
    private static let exactMatch: Float = 0.93

    private func vote(_ look: Look, _ x: Int, _ y: Int, in plane: LumaPlane) -> Votes {
        var votes = Votes()
        votes.ownTotal = look.own
        var same = [Bool](repeating: false, count: look.blocks.count), others = same
        look.values.withUnsafeBufferPointer { values in
            for (index, block) in look.blocks.enumerated() {
                let left = x + block.x, top = y + block.y
                let worth: Float = block.part == 0 ? 2 : 1
                guard left >= 0, top >= 0, left + block.width <= plane.width, top + block.height <= plane.height else {
                    votes.all += worth / 4
                    continue
                }
                votes.all += worth
                votes.possible[block.part] += 1
                let (match, strength, now) = Self.compare(values.baseAddress! + block.values, plane, left, top, block.width, block.height, buffer)
                if block.part == 0 {
                    votes.ownNow += now
                    votes.ownAtFirst += block.atFirst
                }
                if match > Self.exactMatch {
                    votes.exact += 1
                    same[index] = true
                }
                guard match > 0.72 else {
                    others[index] = true
                    continue
                }
                votes.there[block.part] += 1
                votes.weight += worth * min(1, (match - 0.5) * 2.2)
                votes.strong += strength
                votes.full += block.strength
                guard block.part == 0, now <= block.atFirst * Self.rise * level else { continue }
                votes.seen += 1
                if match > 0.9 { votes.clear += 1 }
                if match > Self.exactMatch, Self.asEver.contains(now / max(0.001, block.atFirst * level)) { votes.strongAsEver += 1 }
            }
        }
        let lines = changedLines(look, same, others)
        votes.lines = lines.exact
        votes.changedLines = lines.all
        votes.ownChangedLines = lines.own
        return votes
    }

    /// Lines of text that are as they were on both sides of something else.
    /// - Parameters:
    ///   - same: Blocks that are exactly as they were.
    ///   - others: Blocks in which something else is; nil for all of the rest.
    /// - Returns: How many lines are there exactly, how many of them have
    ///   something else in the middle, and in how many that is in the piece.
    private func changedLines(_ look: Look, _ same: [Bool], _ others: [Bool]? = nil) -> (exact: Int, all: Int, own: Int) {
        // Along each row of blocks, and then by bands of 16 pixels, about a line
        // of text each.
        let top = margin.y, height = 2 * margin.y + Int(rect.height) + 16, bands = height / 16 + 1
        var spans = [(from: Int, to: Int)](repeating: (Int.max, Int.min), count: height)
        for (index, block) in look.blocks.enumerated() where same[index] {
            let row = min(height - 1, max(0, block.y + top))
            spans[row] = (min(spans[row].from, block.x), max(spans[row].to, block.x))
        }
        var exact = [Bool](repeating: false, count: bands), all = exact, own = exact
        for row in 0..<height where spans[row].from < spans[row].to { exact[row / 16] = true }
        for (index, block) in look.blocks.enumerated() where others?[index] ?? !same[index] {
            let row = min(height - 1, max(0, block.y + top))
            guard spans[row].from < block.x, block.x < spans[row].to else { continue }
            all[row / 16] = true
            if block.part == 0 { own[row / 16] = true }
        }
        return (exact.filter { $0 }.count, all.filter { $0 }.count, own.filter { $0 }.count)
    }

    /// How much alike two blocks are in shape, whatever their brightness and
    /// contrast, how strong that shape is, and how strong everything there is; dark on
    /// light counts like light on dark.
    private static func compare(_ values: UnsafePointer<Float>, _ plane: LumaPlane, _ x: Int, _ y: Int, _ width: Int, _ height: Int,
                                _ buffer: UnsafeMutablePointer<Float>) -> (match: Float, strength: Float, all: Float) {
        for row in 0..<height { vDSP_vfltu8(plane.bytes + (y + row) * plane.width + x, 1, buffer + row * width, 1, vDSP_Length(width)) }
        let count = vDSP_Length(width * height)
        var sum: Float = 0, squares: Float = 0, dot: Float = 0
        vDSP_sve(buffer, 1, &sum, count)
        vDSP_svesq(buffer, 1, &squares, count)
        vDSP_dotpr(buffer, 1, values, 1, &dot, count)
        let spread = squares - sum * sum / Float(count)
        // Flat but for noise: whatever was in the block isn't here.
        guard spread > Float(count) * minimumSpread else { return (0, 0, 0) }
        let all = spread.squareRoot()
        return (abs(dot) / all, abs(dot), all)
    }

    /// Variance below which a block is empty. The noise of a compressed movie
    /// stays under it, light gray text on white doesn't.
    private static let minimumSpread: Float = 9

    // MARK: Search

    /// The places where a few rows of the piece fit best, best first. Rows are
    /// compared along their whole length, which one pass over a row of the frame
    /// does for every distance at once.
    private func peaks(_ look: Look, xs: ClosedRange<Int>, ys: ClosedRange<Int>, in plane: LumaPlane, count: Int, rows limit: Int = 8) -> [(Int, Int)] {
        let rows = look.rows.prefix(limit)
        guard !rows.isEmpty, xs.count < Self.bufferSize / 4 else { return [] }
        var found: [(x: Int, y: Int, score: Float)] = []
        var scores = [Float](repeating: 0, count: xs.count), part = scores
        for y in ys {
            var used = 0
            vDSP_vclr(&scores, 1, vDSP_Length(xs.count))
            for row in rows where (0..<plane.height).contains(y + row.y) {
                guard correlate(row, look, xs: xs, y: y + row.y, in: plane, into: &part) else { continue }
                vDSP_vadd(scores, 1, part, 1, &scores, 1, vDSP_Length(xs.count))
                used += 1
            }
            guard used > 0 else { continue }
            var top: Float = 0, index: vDSP_Length = 0
            vDSP_maxvi(scores, 1, &top, &index, vDSP_Length(xs.count))
            // Rows outside of the frame say nothing for this place.
            let score = top / Float(rows.count)
            guard score > 0.12 else { continue }
            let place = (x: xs.lowerBound + Int(index), y: y, score: score)
            if let near = found.firstIndex(where: { abs($0.x - place.x) <= 2 && abs($0.y - place.y) <= 2 }) {
                if found[near].score < score { found[near] = place }
            } else if found.count < 64 {
                found.append(place)
            } else if let worst = found.indices.min(by: { found[$0].score < found[$1].score }), found[worst].score < score {
                found[worst] = place
            }
        }
        return found.sorted { $0.score > $1.score }.prefix(count).map { ($0.x, $0.y) }
    }

    /// How well a row fits at every x of `xs`, from 0 to 1.
    private func correlate(_ row: Row, _ look: Look, xs: ClosedRange<Int>, y: Int, in plane: LumaPlane, into result: inout [Float]) -> Bool {
        let low = max(0, xs.lowerBound + row.x), high = min(plane.width, xs.upperBound + row.x + row.width)
        let places = high - low - row.width + 1
        guard places > 0, high - low <= Self.bufferSize / 4 else { return false }
        let line = buffer, squares = buffer + Self.bufferSize / 4, sums = buffer + Self.bufferSize / 2, energy = buffer + Self.bufferSize * 3 / 4
        let length = vDSP_Length(high - low), width = vDSP_Length(row.width), n = vDSP_Length(places)
        vDSP_vfltu8(plane.bytes + y * plane.width + low, 1, line, 1, length)
        vDSP_vsq(line, 1, squares, 1, length)
        vDSP_vclr(&result, 1, vDSP_Length(result.count))
        let offset = low - row.x - xs.lowerBound
        look.values.withUnsafeBufferPointer { values in
            result.withUnsafeMutableBufferPointer { out in
                let target = out.baseAddress! + offset
                vDSP_conv(line, 1, values.baseAddress! + row.values, 1, target, 1, n, width)
                vDSP_vswsum(line, 1, sums, 1, n, width)
                vDSP_vswsum(squares, 1, energy, 1, n, width)
                // energy - sums² / width: the spread of what is there.
                var scale = -1 / Float(row.width)
                vDSP_vsq(sums, 1, sums, 1, n)
                vDSP_vsma(sums, 1, &scale, energy, 1, energy, 1, n)
                var least = Float(row.width) * Self.minimumSpread
                vDSP_vthr(energy, 1, &least, energy, 1, n)
                var count = Int32(places)
                vvsqrtf(energy, energy, &count)
                vDSP_vabs(target, 1, target, 1, n)
                vDSP_vdiv(energy, 1, target, 1, target, 1, n)
            }
        }
        return true
    }

    // MARK: Looks

    /// - Parameter margin: How far around the piece to look; nil for the piece alone.
    private static func look(at rect: CGRect, margin: (x: Int, y: Int)?, in plane: LumaPlane, buffer: UnsafeMutablePointer<Float>,
                             aroundLimit: Int = 28) -> Look {
        var look = Look()
        let x = Int(rect.minX), y = Int(rect.minY), width = Int(rect.width), height = Int(rect.height)
        // Flat blocks for the piece itself: they still count when only a few
        // rows of it are in sight.
        addBlocks(to: &look, x: x, y: y, area: (0, 0, width, height), size: (8, 4), part: 0, limit: 160, in: plane, buffer: buffer)
        look.own = look.blocks.count
        guard let margin else {
            addRows(to: &look, x: x, y: y, width: width, height: height, margin: (0, 0), in: plane, buffer: buffer)
            return look
        }
        let left = -margin.x, top = -margin.y, right = width + margin.x, bottom = height + margin.y
        for (index, area) in [(left, top, right, 0), (left, height, right, bottom), (left, 0, 0, height), (width, 0, right, height)].enumerated() {
            addBlocks(to: &look, x: x, y: y, area: area, size: (16, 8), part: index + 1, limit: aroundLimit, in: plane, buffer: buffer)
        }
        look.around = look.blocks.count - look.own
        addRows(to: &look, x: x, y: y, width: width, height: height, margin: margin, in: plane, buffer: buffer)
        return look
    }

    private static func addBlocks(to look: inout Look, x: Int, y: Int, area: (Int, Int, Int, Int), size: (Int, Int), part: Int, limit: Int,
                                  in plane: LumaPlane, buffer: UnsafeMutablePointer<Float>) {
        var candidates: [(x: Int, y: Int)] = []
        let left = max(area.0, -x), top = max(area.1, -y), right = min(area.2, plane.width - x), bottom = min(area.3, plane.height - y)
        guard right - left >= size.0, bottom - top >= size.1 else { return }
        for by in stride(from: top, through: bottom - size.1, by: size.1) {
            for bx in stride(from: left, through: right - size.0, by: size.0) where spread(plane, x + bx, y + by, size.0, size.1, buffer) > textured {
                // An edge that runs on in one direction is the same everywhere along it.
                if part != 0, isEdge(size.0, size.1, buffer) { continue }
                candidates.append((bx, by))
            }
        }
        // Evenly spread over all of it, when there are more than needed.
        let step = max(1, Double(candidates.count) / Double(limit))
        for index in 0..<min(limit, candidates.count) {
            let at = candidates[min(candidates.count - 1, Int(Double(index) * step))]
            let start = look.values.count
            let strength = append(plane, x + at.x, y + at.y, size.0, size.1, to: &look.values, buffer: buffer)
            look.blocks.append(Block(x: at.x, y: at.y, width: size.0, height: size.1, values: start, strength: strength, part: part, atFirst: strength))
        }
    }

    /// Whether all rows or all columns of the block in the buffer are alike: the
    /// side of a window, a line between two rows.
    private static func isEdge(_ width: Int, _ height: Int, _ buffer: UnsafeMutablePointer<Float>) -> Bool {
        let count = vDSP_Length(width * height)
        var mean: Float = 0, squares: Float = 0
        vDSP_meanv(buffer, 1, &mean, count)
        vDSP_measqv(buffer, 1, &squares, count)
        let all = squares - mean * mean
        func explained(_ lines: Int, _ length: Int, _ step: Int, _ stride: Int) -> Float {
            var sum: Float = 0
            for line in 0..<lines {
                var part: Float = 0
                vDSP_meanv(buffer + line * step, stride, &part, vDSP_Length(length))
                sum += (part - mean) * (part - mean)
            }
            return sum / Float(lines)
        }
        return max(explained(height, width, width, 1), explained(width, height, 1, width)) > all * 0.97
    }

    /// The rows to search with: those with the most in them, half from the
    /// piece itself, never two that show the same strokes.
    private static func addRows(to look: inout Look, x: Int, y: Int, width: Int, height: Int, margin: (x: Int, y: Int), in plane: LumaPlane,
                                buffer: UnsafeMutablePointer<Float>) {
        func best(_ rows: Range<Int>, _ left: Int, _ right: Int, _ count: Int) -> [Row] {
            let from = max(left, -x), to = min(right, plane.width - x)
            let length = min(to - from, 512)
            guard length >= 8 else { return [] }
            let spreads = rows.filter { (0..<plane.height).contains(y + $0) }.map { (row: $0, spread: spread(plane, x + from, y + $0, length, 1, buffer)) }
            var chosen: [Int] = []
            for entry in spreads.sorted(by: { $0.spread > $1.spread }) where entry.spread > textured / 2 && chosen.allSatisfy({ abs($0 - entry.row) >= 3 }) {
                chosen.append(entry.row)
                if chosen.count == count { break }
            }
            return chosen.map { row in
                let start = look.values.count
                append(plane, x + from, y + row, length, 1, to: &look.values, buffer: buffer)
                return Row(x: from, y: row, width: length, values: start)
            }
        }
        let own = best(0..<height, width < 40 ? -20 : 0, width < 40 ? width + 20 : width, 4)
        let sides = margin.y <= 2 ? [] : best(-margin.y..<(-2), -margin.x / 2, width + margin.x / 2, 2)
            + best(height + 2..<height + margin.y, -margin.x / 2, width + margin.x / 2, 2)
        // A search with few rows takes the first ones: some of both.
        look.rows = Array(own.prefix(2)) + Array(sides.prefix(2)) + Array(own.dropFirst(2)) + Array(sides.dropFirst(2))
    }

    /// Variance from which a block has something in it to recognize.
    private static let textured: Float = 40

    private static func spread(_ plane: LumaPlane, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ buffer: UnsafeMutablePointer<Float>) -> Float {
        for row in 0..<height { vDSP_vfltu8(plane.bytes + (y + row) * plane.width + x, 1, buffer + row * width, 1, vDSP_Length(width)) }
        let count = vDSP_Length(width * height)
        var sum: Float = 0, squares: Float = 0
        vDSP_sve(buffer, 1, &sum, count)
        vDSP_svesq(buffer, 1, &squares, count)
        return (squares - sum * sum / Float(count)) / Float(count)
    }

    /// The same as a length, like `Block.strength`.
    private static func strength(_ plane: LumaPlane, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ buffer: UnsafeMutablePointer<Float>) -> Float {
        (max(0, spread(plane, x, y, width, height, buffer)) * Float(width * height)).squareRoot()
    }

    /// - Returns: How long the values were.
    @discardableResult
    private static func append(_ plane: LumaPlane, _ x: Int, _ y: Int, _ width: Int, _ height: Int, to values: inout [Float],
                               buffer: UnsafeMutablePointer<Float>) -> Float {
        for row in 0..<height { vDSP_vfltu8(plane.bytes + (y + row) * plane.width + x, 1, buffer + row * width, 1, vDSP_Length(width)) }
        let count = vDSP_Length(width * height)
        var mean: Float = 0, squares: Float = 0
        vDSP_meanv(buffer, 1, &mean, count)
        var offset = -mean
        vDSP_vsadd(buffer, 1, &offset, buffer, 1, count)
        vDSP_svesq(buffer, 1, &squares, count)
        let length = squares.squareRoot()
        var scale = 1 / max(length, 0.000_1)
        vDSP_vsmul(buffer, 1, &scale, buffer, 1, count)
        values.append(contentsOf: UnsafeBufferPointer(start: buffer, count: width * height))
        return length
    }
}
