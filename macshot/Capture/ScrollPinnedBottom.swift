import Foundation

/// What stays at the bottom of the window while the page moves behind it, such as
/// a banner or a toolbar. `ScrollStitcher` holds those rows back and adds them
/// once, at the end. Judged from one pair of frames after another.
nonisolated struct ScrollPinnedBottom {

    /// Height of the window in pixels.
    let height: Int
    /// Rows held back, and left out when frames are compared. A few more than needed
    /// cost nothing: they come from the last frame.
    var rows: Int { max(stillRows, barRows) }

    /// Rows that look the same in every frame.
    private var stillRows = 0
    /// More of them, seen in the last pair only. A consent panel can settle after
    /// the first frames.
    private var pendingRows: Int?

    /// Rows of a bar that changes with the page behind it (a glass toolbar, a
    /// blurred banner) or shows only where it covered something (a plain one).
    private var barRows = 0
    /// A change that may be such a bar, and where the page was when it was first seen.
    private var sighting: (change: Change, offset: Int)?
    /// Whether the page has moved far enough to tell a bar from a part of the page that
    /// was at the lower edge in the first frame.
    private(set) var isSettled = false
    /// Stretches of the page seen where the bar should be.
    private var stretchesSeen = 0

    init(height: Int) { self.height = height }

    /// Takes in what another pair shows. More still rows count once a second pair
    /// agrees. They are never given back: a banner that disappears just costs a
    /// little of each strip.
    /// - Parameter offset: where the page was in the older frame of the pair.
    mutating func follow(_ match: ScrollFrameMatcher.Match, offset: Int) {
        guard match.shift > 0 else { return }
        let still = Self.heldRows(match.staticBottomRows, height: height)
        if let pendingRows {
            if still > stillRows, pendingRows > stillRows { stillRows = min(still, pendingRows) }
        } else {
            stillRows = still
        }
        pendingRows = still > stillRows ? still : 0
        watchBar(match, offset: offset)
        isSettled = isSettled || barRows > 0 || offset > height / 6
    }

    /// Rows to hold back for a pinned bottom of `staticRows`: a little more,
    /// for the soft shadow above a floating panel. It changes with the
    /// content behind it, so it isn't detected as pinned, and left in, it
    /// cuts across the first frame and lies faintly over every strip (Stack
    /// Overflow's and Booking.com's cookie panels).
    static func heldRows(_ staticRows: Int, height: Int) -> Int {
        guard staticRows > 0 else { return 0 }
        return min(height * 3 / 4, staticRows + max(4, height / 60))
    }

    /// A bar stays where it is. Where a video or a picture begins goes up with the page.
    private mutating func watchBar(_ match: ScrollFrameMatcher.Match, offset: Int) {
        if barRows > 0 {
            let covered = match.stretches.suffix((barRows - 1) / ScrollFrameMatcher.blockRows)
            stretchesSeen = covered.contains(.changed) ? 0 : stretchesSeen + covered.filter { $0 == .followed }.count
            if stretchesSeen > 2 {
                barRows = 0
                stretchesSeen = 0
            }
        }
        // What is held back already explains a change that begins there.
        guard let change = Change(in: match, height: height),
              change.least > stillRows + ScrollFrameMatcher.blockRows else { return }
        guard let first = sighting, change.begins(0, above: first.change) else {
            sighting = (change, offset)
            return
        }
        // Until the page has moved on a little, either is possible.
        guard !change.begins(offset - first.offset, above: first.change) else { return }
        // With its soft edge. One taller than a third of the window would leave too
        // little to compare.
        let bar = max(change.least + ScrollFrameMatcher.blockRows, min(change.most, first.change.most))
        barRows = max(barRows, min(height / 3, bar))
    }

    /// What changed at the lower edge of the window without following the page: a bar
    /// that lets it show through, a video on its way in, a picture that has only just loaded.
    struct Change {
        /// How far up from the lower edge it begins, in the older frame. Between
        /// these: the page can be blank there.
        let least: Int, most: Int

        /// Nil when nothing changed there, or nothing above it followed the page.
        init?(in match: ScrollFrameMatcher.Match, height: Int) {
            var top: Int?, following = 0
            for (index, stretch) in match.stretches.enumerated().reversed() {
                if stretch == .changed {
                    top = index
                    following = 0
                } else if stretch == .followed {
                    following += 1
                    // Behind glass a stretch can seem to follow.
                    if following > 2 { break }
                }
            }
            guard let top, let above = match.stretches[..<top].lastIndex(of: .followed) else { return nil }
            least = height - match.shift - top * ScrollFrameMatcher.blockRows
            most = height - match.shift - (above + 1) * ScrollFrameMatcher.blockRows
        }

        /// Whether it can begin `rows` further up than `other` did. Measured in blocks
        /// of rows, its edge can be off by more than one of them.
        func begins(_ rows: Int, above other: Change) -> Bool {
            let tolerance = ScrollFrameMatcher.blockRows * 3 / 2
            return least - rows < other.most + tolerance && other.least < most - rows + tolerance
        }
    }
}
