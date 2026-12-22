import Foundation

/// What stays at the bottom of the window while the page moves behind it, such as
/// a banner or a toolbar. `ScrollStitcher` holds those rows back and adds them
/// once, at the end. Judged from one pair of frames after another.
nonisolated struct ScrollPinnedBottom {

    /// Height of the window in pixels.
    let height: Int
    /// Rows held back. A few more than needed cost nothing: they come from the last frame.
    private(set) var rows = 0
    /// Those that certainly aren't part of the page. They are left out when frames are compared.
    private(set) var certainRows = 0

    /// More still rows than that, seen in the last pair. A consent panel can
    /// settle after the first frames.
    private var pendingRows = 0

    /// Rows at the bottom that change without following the page. A bar that lets
    /// the page show through does (a glass toolbar, a blurred banner), and so does
    /// a playing video on its way in. But the bar stays where it is, while the
    /// video's upper edge goes up with the page.
    private struct Veil {
        /// Its height when it was first seen, the most since then, and where the page was at first.
        var first: Int, rows: Int, offset: Int
        var isBar = false
        /// Its height is measured in blocks of rows, so two of them can differ by this much.
        static let tolerance = 2 * ScrollFrameMatcher.blockRows
    }
    private var veil: Veil?

    init(height: Int) { self.height = height }

    /// What the first pair that moved shows. A veil is held back before it is
    /// known to be a bar, or it would stay in the first frame.
    /// - Parameter offset: where the page was in the older frame of the pair.
    mutating func decide(_ match: ScrollFrameMatcher.Match, offset: Int) {
        certainRows = Self.heldRows(match.staticBottomRows, height: height)
        _ = watchVeil(match, offset: offset)
        rows = max(certainRows, heldVeil)
    }

    /// What another pair shows. More still rows count once a second pair agrees,
    /// a veil once it is known to be a bar. Rows are only given back when a veil
    /// turns out to move with the page: a banner that disappears just costs a
    /// little of each strip.
    mutating func follow(_ match: ScrollFrameMatcher.Match, offset: Int) {
        let still = Self.heldRows(match.staticBottomRows, height: height)
        if still > certainRows, pendingRows > certainRows { certainRows = min(still, pendingRows) }
        pendingRows = still > certainRows ? still : 0
        let movesAlong = watchVeil(match, offset: offset)
        if veil?.isBar == true { certainRows = max(certainRows, heldVeil) }
        if movesAlong { rows = min(rows, certainRows) }
    }

    /// Rows to hold back from the next strip on, if that is more than now.
    var growth: Int? { certainRows > rows ? certainRows : nil }
    mutating func grow(to rows: Int) { self.rows = rows }

    /// Rows to hold back for a pinned bottom of `staticRows`: a little more,
    /// for the soft shadow above a floating panel. It changes with the
    /// content behind it, so it isn't detected as pinned, and left in, it
    /// cuts across the first frame and lies faintly over every strip (Stack
    /// Overflow's and Booking.com's cookie panels).
    static func heldRows(_ staticRows: Int, height: Int) -> Int {
        guard staticRows > 0 else { return 0 }
        return min(height * 3 / 4, staticRows + max(4, height / 60))
    }

    private var heldVeil: Int { min(veil?.rows ?? 0, height / 3) }

    /// - Returns: whether the veil moved along with the page.
    private mutating func watchVeil(_ match: ScrollFrameMatcher.Match, offset: Int) -> Bool {
        guard match.shift > 0, !match.followingRows.isEmpty else { return false }
        // The rows that follow end this far above the end of what both frames show.
        let rows = height - match.shift - match.followingRows.upperBound
        guard rows > 0 else {
            // A bar over a blank part of the page doesn't show. Nothing is known then.
            if veil?.isBar == false { veil = nil }
            return false
        }
        guard var seen = veil else {
            veil = Veil(first: rows, rows: rows, offset: offset)
            return false
        }
        let moved = offset - seen.offset
        if abs(rows - seen.first) < Veil.tolerance {
            seen.rows = max(seen.rows, rows)
            if abs(moved) >= 2 * Veil.tolerance { seen.isBar = true }
            veil = seen
            return false
        }
        guard !seen.isBar else { return false }
        veil = Veil(first: rows, rows: rows, offset: offset)
        return abs(rows - seen.first - moved) < Veil.tolerance
    }
}
