import Foundation

/// Finds the rows of one frame again in the next one, sample for sample.
///
/// `ScrollFrameMatcher` goes by the mean difference of two frames. In a table or
/// a log whose rows differ in a few digits, being a whole row off costs next to
/// nothing that way, less than the noise a mean has to allow for, and rows went
/// missing or came twice. So rows are also compared as a whole, in a few groups
/// of columns: at the right shift all that were on screen before are there, at
/// any other the rare ones are missing.
nonisolated struct ScrollRowMatcher {

    struct Match: Equatable {
        let shift: Int
        /// It explains enough of what changed to be the scroll, whatever else
        /// is on the page.
        let isConclusive: Bool
    }

    /// Rows of a frame above what is known to be pinned at its bottom.
    private let height: Int
    private let groups: Int
    /// The sampled columns of each group.
    private let columns: [Range<Int>]
    /// A number per row and column group, the same for the same samples; 0 for a plain one.
    private let before: [UInt64]
    private let now: [UInt64]
    /// Groups in which something changed in place. The others hold a sidebar or
    /// a margin, which say nothing about the page.
    private let moving: [Int]

    /// Where a row was before: the last place, how many there are, and in how
    /// many stretches of equal rows, such as those of a thick letter.
    private struct Places { var last = -1, count = 0, stretches = 0 }
    private let places: [UInt64: Places]
    /// For every place, the one before it with the same row.
    private let earlier: [Int]

    /// - Parameter bands: the stretches of sampled columns that belong to the page. The groups
    ///   lie side by side in each of them: one with a part of a sidebar in it never follows it.
    init(previous: ScrollFrameMatcher.Samples, current: ScrollFrameMatcher.Samples, bands: [ClosedRange<Int>], pinnedBottom: Int = 0) {
        // Not narrower than over the whole frame: the number that tells the rows of a table
        // apart has to stay in one piece.
        let all = ScrollFrameMatcher.columnGroups(width: current.columnCount).count
        let columns = bands.flatMap { band -> [Range<Int>] in
            let count = max(1, (band.count * all + current.columnCount / 4) / current.columnCount)
            return (0..<count).map { (band.lowerBound + $0 * band.count / count)..<(band.lowerBound + ($0 + 1) * band.count / count) }
        }
        let groups = columns.count
        height = max(0, min(previous.height, current.height) - pinnedBottom)
        self.groups = groups
        self.columns = columns
        let before = Self.keys(previous, rows: height, groups: columns), now = Self.keys(current, rows: height, groups: columns)
        var changed = [Int](repeating: 0, count: groups)
        for index in now.indices where before[index] != now[index] { changed[index % groups] += 1 }
        moving = changed.indices.filter { changed[$0] >= 6 }

        var places: [UInt64: Places] = [:], earlier = [Int](repeating: -1, count: before.count)
        places.reserveCapacity(before.count)
        for (index, key) in before.enumerated() where key != 0 {
            var entry = places[key] ?? Places()
            earlier[index] = entry.last
            entry.last = index
            entry.count += 1
            if index < groups || before[index - groups] != key { entry.stretches += 1 }
            places[key] = entry
        }
        self.before = before
        self.now = now
        self.places = places
        self.earlier = earlier
    }

    private static func keys(_ samples: ScrollFrameMatcher.Samples, rows: Int, groups: [Range<Int>]) -> [UInt64] {
        var keys = [UInt64](repeating: 0, count: rows * groups.count)
        samples.values.withUnsafeBufferPointer { values in
            for row in 0..<rows {
                let base = row * samples.columnCount
                for (index, group) in groups.enumerated() {
                    var key: UInt64 = 0xcbf2_9ce4_8422_2325 &+ UInt64(index), low: Float = 255, high: Float = 0
                    for column in group {
                        let value = values[base + column]
                        low = min(low, value)
                        high = max(high, value)
                        key = (key ^ UInt64(value.bitPattern)) &* 0x100_0000_01b3
                    }
                    if high - low >= 16 { keys[row * groups.count + index] = max(1, key) }
                }
            }
        }
        return keys
    }

    // MARK: - Sides

    /// Sides that went a way of their own beside the page: the last column of one at the left, the
    /// first of one at the right.
    struct Sides {
        var left: Int?, right: Int?

        /// The columns between them, if there are any sides.
        func page(of columnCount: Int) -> ClosedRange<Int>? {
            left == nil && right == nil ? nil : ((left ?? -1) + 1)...((right ?? columnCount) - 1)
        }
    }

    /// Sidebars that scroll at another rate, or along with the page until they stop. They are
    /// found again as completely as the page, and with more in them than in a page of a few
    /// lines they would be taken for it. The page is the widest piece that went one way.
    /// Where no piece stands out nothing is taken for a side.
    func sides(previous: ScrollFrameMatcher.Samples, current: ScrollFrameMatcher.Samples) -> Sides {
        let ways = ways()
        guard let least = ways.min(), let most = ways.max(), least < most,
              let first = moving.first, let last = moving.last else { return Sides() }
        let rows = max(0, -least)..<max(0, -least, min(height, height - most))
        guard rows.count >= 16 else { return Sides() }
        let count = current.columnCount, columns = self.columns[first].lowerBound..<self.columns[last].upperBound
        // Of each column, the rows that aren't there again, and whether there is anything in it.
        var missing = [Int](repeating: 0, count: ways.count * count)
        var low = [Float](repeating: 255, count: count), high = [Float](repeating: 0, count: count)
        previous.values.withUnsafeBufferPointer { before in
            current.values.withUnsafeBufferPointer { now in
                for row in rows {
                    for column in columns {
                        let value = now[row * count + column]
                        low[column] = min(low[column], value)
                        high[column] = max(high[column], value)
                        for (index, way) in ways.enumerated() where value != before[(row + way) * count + column] {
                            missing[index * count + column] += 1
                        }
                    }
                }
            }
        }
        // A video went no way, and the rows of a list can fit where the sidebar went as well.
        // Such columns could be part of either.
        var undecided = 0
        let went = columns.map { column -> Int? in
            let order = ways.indices.sorted { missing[$0 * count + column] < missing[$1 * count + column] }
            let fewest = missing[order[0] * count + column], next = missing[order[1] * count + column]
            if next - fewest >= max(8, fewest / 4) { return order[0] }
            if high[column] - low[column] >= 16 { undecided += 1 }
            return nil
        }
        func piece(_ way: Int) -> (range: Range<Int>, width: Int) {
            var best = (range: 0..<0, width: 0), start = 0, width = 0
            for index in 0...went.count {
                if index < went.count, went[index] == nil || went[index] == way {
                    if went[index] == way { width += 1 }
                    continue
                }
                if width > best.width { best = (start..<index, width) }
                (start, width) = (index + 1, 0)
            }
            return best
        }
        let pieces = ways.indices.map(piece)
        // In rows that are blank no column says anything, and there is no page to find.
        guard let page = pieces.indices.max(by: { pieces[$0].width < pieces[$1].width }), pieces[page].width > 0, pieces[page].width >= 2 * undecided,
              pieces.indices.allSatisfy({ $0 == page || pieces[$0].width * 5 <= pieces[page].width * 4 }) else { return Sides() }
        let range = pieces[page].range
        func isSide(_ other: ArraySlice<Int?>) -> Bool {
            !other.contains(page) && other.count * 16 >= went.count
        }
        return Sides(left: isSide(went[..<range.lowerBound]) ? columns.lowerBound + range.lowerBound - 1 : nil,
                     right: isSide(went[range.upperBound...]) ? columns.lowerBound + range.upperBound : nil)
    }

    /// How far rows went that were nowhere else before: the page and what is beside it. At most three ways.
    private func ways() -> [Int] {
        let common = max(16, height / 8)
        var ways: [Int: Int] = [:]
        for group in moving {
            var found = [Int](repeating: 0, count: 2 * height + 1)
            for row in 0..<height {
                let key = now[row * groups + group]
                guard key != 0, key != before[row * groups + group], let entry = places[key],
                      entry.stretches == 1, entry.count <= common else { continue }
                var place = entry.last
                while place >= 0 {
                    found[place / groups - row + height] += 1
                    place = earlier[place]
                }
            }
            if let best = found.indices.max(by: { found[$0] < found[$1] }), found[best] >= 8 { ways[best - height, default: 0] += found[best] }
        }
        return ways.filter { $0.value >= 16 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key)
    }

    // MARK: - One shift

    /// Rows of the current frame that were on screen before if the page moved by `shift`.
    private func rows(for shift: Int) -> Range<Int> {
        let first = max(0, -shift)
        return first..<max(first, min(height, height - shift))
    }

    /// How the rows on screen in both frames compare at one shift. A row counts
    /// once for each group of columns, and not at all where it is plain in both.
    struct Fit: Equatable {
        /// Rows that are the same, that stayed where they were instead, and that
        /// are something else. In the stretch that fits best: a header above it
        /// and a banner below it don't follow the scroll.
        var same = 0, put = 0, other = 0
        /// Of the same rows, those that looked different in place. The others, such
        /// as the lines of a grid between two rows, don't say where the page went.
        var moved = 0
        /// On the whole screen: rows that changed in place, and rows that stayed
        /// where they were instead.
        var changed = 0, stayed = 0
        /// `score` of the whole screen.
        var total = 0

        /// The same rows count double: a side that moves at a rate of its own
        /// can take up half the columns.
        var score: Int { 2 * same - put - other }
        /// The same rows explain a good part of what changed.
        var isExact: Bool { same >= 8 && same * 3 >= changed }
        /// Hardly any row speaks against it.
        var isClean: Bool { other * 16 <= moved }
    }

    func fit(at shift: Int) -> Fit {
        var best = Fit(), here = Fit(), whole = Fit()
        for row in rows(for: shift) {
            if here.score <= 0 { here = Fit() }
            var same = 0, moved = 0, put = 0, other = 0
            for group in moving {
                let key = now[row * groups + group], stays = key == before[row * groups + group]
                if key != 0, !stays { whole.changed += 1 }
                if key == before[(row + shift) * groups + group] {
                    if key != 0 { same += 1 }
                    if key != 0, !stays { moved += 1 }
                } else if stays {
                    put += 1
                    if key != 0 { whole.stayed += 1 }
                } else {
                    other += 1
                }
            }
            here.same += same
            here.moved += moved
            here.put += put
            here.other += other
            whole.total += 2 * same - put - other
            if here.score > best.score { best = here }
        }
        best.changed = whole.changed
        best.stayed = whole.stayed
        best.total = whole.total
        return best
    }

    /// What the rows say about a shift.
    enum Verdict { case confirmed, refuted, silent }

    func verdict(at shift: Int) -> Verdict {
        let fit = fit(at: shift)
        return fit.isExact ? (isAnotherPartOfAList(at: shift, fit) ? .refuted : .confirmed) : .silent
    }

    /// In a list most rows are somewhere else as well, so they line up in many
    /// places. What tells its rows apart has to line up too. Only a few lines may
    /// not: the one under the pointer often has a color of its own.
    private func isAnotherPartOfAList(at shift: Int, _ fit: Fit) -> Bool {
        guard !fit.isClean else { return false }
        var same = 0, repeated = 0, own = 0, foreign = 0
        for row in rows(for: shift) {
            var isOwn = false, isForeign = false
            for group in moving {
                let key = now[row * groups + group]
                if key != before[(row + shift) * groups + group] {
                    if key != before[row * groups + group] { isForeign = true }
                } else if key != 0, let entry = places[key] {
                    same += 1
                    if entry.stretches > 1 { repeated += 1 } else { isOwn = true }
                }
            }
            if isForeign { foreign += 1 } else if isOwn { own += 1 }
        }
        return repeated * 2 > same && foreign > own
    }

    /// What whole lines say about a shift.
    struct Lines: Equatable {
        /// Lines of text that are there again over the whole width, to the last
        /// sample and with the gaps around them, and that were nowhere else before.
        var found = 0
        /// Above them as well as below, rows fit neither there nor in place.
        var areAmongOthers = false

        /// Two of them settle it, whatever plays beside them. A single one can be
        /// something the page repeats, such as the row of buttons under every post.
        /// Beside a video or a banner everything on its other side fits as well.
        var showThePlace: Bool { found >= 2 || found == 1 && !areAmongOthers }
    }

    func lines(at shift: Int) -> Lines {
        var lines = Lines(), edges = 0, own = 0, height = 0, wasWhole = false
        var othersAbove = false, othersSince = false
        func endLine() {
            if own >= 6, own * 2 >= edges {
                if lines.found == 0 { othersAbove = othersSince }
                lines.found += 1
                othersSince = false
            }
            (edges, own, height) = (0, 0, 0)
        }
        for row in rows(for: shift) {
            let base = row * groups, place = (row + shift) * groups
            guard moving.allSatisfy({ now[base + $0] == before[place + $0] }) else {
                endLine()
                wasWhole = false
                if moving.contains(where: { now[base + $0] != before[place + $0] && now[base + $0] != before[base + $0] }) { othersSince = true }
                continue
            }
            // Rows inside a thick letter are all the same and fit a few rows off
            // as well. Where one row follows another one is the place.
            if wasWhole {
                for group in moving where now[base + group] != now[base - groups + group] {
                    let isLower = now[base + group] != 0, index = isLower ? base + group : base - groups + group
                    guard now[index] != before[index] else { continue }
                    edges += 1
                    if places[now[index]]?.stretches == 1 { own += 1 }
                }
            }
            wasWhole = true
            height += 1
            // A picture has no gaps. Every so many of its rows are worth a line.
            if height >= 48 || moving.allSatisfy({ now[base + $0] == 0 }) { endLine() }
        }
        endLine()
        lines.areAmongOthers = othersAbove && othersSince
        return lines
    }

    // MARK: - All shifts

    /// How far from the right shift the rows of thick letters are still found.
    static let reach = 12

    /// The shift at which the rows that changed are found again, if one stands
    /// out; nil otherwise.
    /// - Parameter expected: how far the page probably went, 0 if that isn't known.
    func match(in range: ClosedRange<Int>, expected: Int = 0) -> Match? {
        let parts = partsFound(in: range)
        var places = parts.indices.filter { parts[$0] > 0 }.sorted { parts[$0] > parts[$1] }
        guard let most = places.first.map({ parts[$0] }) else { return nil }
        var found: (match: Match, part: Float)?
        // The highlighted row of a table goes along with the pointer, and it can
        // be found as completely as the page. Then the next best place counts.
        for _ in 0..<6 {
            guard let peak = places.first, parts[peak] >= 0.6 * most else { break }
            // Next to the right shift the changed rows can often be found as well:
            // those of a bar or a thick letter are all the same. Further away
            // nothing may come close.
            places.removeAll { abs($0 - peak) <= Self.reach }
            if let found, parts[peak] <= found.part * 0.9 { return found.match }
            let near = max(0, peak - Self.reach)...min(parts.count - 1, peak + Self.reach)
            // Only at the right one do they also begin and end where they should.
            let fits = near.map { $0 + range.lowerBound }.filter { $0 != 0 }.map { (shift: $0, fit: fit(at: $0)) }
            guard let best = fits.max(by: { ($0.fit.score, $0.fit.total) < ($1.fit.score, $1.fit.total) }),
                  best.shift != found?.match.shift, !isAnotherPartOfAList(at: best.shift, best.fit) else { continue }
            guard found == nil else { return nil }
            // Whole lines are enough, whatever plays beside them, but a single one only
            // where the page was expected. And where more stayed put than went along,
            // something on the page moved and not the page.
            let isExpected = expected != 0 && abs(best.shift - expected) <= max(4, abs(expected) / 4)
            let lines = lines(at: best.shift)
            let isPlace = best.fit.isExact || lines.found >= 2 || isExpected && lines.showThePlace
            found = (Match(shift: best.shift, isConclusive: isPlace && best.fit.same >= best.fit.stayed), parts[peak])
        }
        return found?.match
    }

    /// Per shift in `range`: of the rows that changed in place and can be found
    /// somewhere, the part found there. A row counts for less the more often it
    /// occurs. Too few rows prove nothing and count as none.
    private func partsFound(in range: ClosedRange<Int>) -> [Float] {
        // The lines of a grid are everywhere, and that they are says nothing.
        let common = max(16, height / 8), first = range.lowerBound
        // Steps up and down along the shifts, summed up below.
        var known = [Float](repeating: 0, count: range.count + 1)
        var weight = [Float](repeating: 0, count: range.count), rows = [Int](repeating: 0, count: range.count)
        for (index, key) in now.enumerated() where key != 0 && key != before[index] {
            guard let entry = places[key], entry.count <= common else { continue }
            let row = index / groups, share = 1 / Float(entry.count)
            let low = max(first, -row), high = min(range.upperBound, height - 1 - row)
            guard low <= high else { continue }
            known[low - first] += share
            known[high + 1 - first] -= share
            var place = entry.last
            while place >= 0 {
                let shift = place / groups - row
                if range.contains(shift) {
                    weight[shift - first] += share
                    rows[shift - first] += 1
                }
                place = earlier[place]
            }
        }
        var sum: Float = 0
        return weight.indices.map { index in
            sum += known[index]
            return rows[index] >= 8 && weight[index] >= 2 ? weight[index] / max(sum, weight[index]) : 0
        }
    }
}
