import Accelerate
import CoreGraphics
import Foundation

/// What of the screen has been read, while a recording goes on.
///
/// Reading text takes the better part of a second, and a recording has
/// thousands of frames. Nearly all of them show what the one before has shown,
/// maybe a little further up the page. So the map goes along with the picture:
/// what was read counts as read for as long as it stays, wherever it moves, and
/// when it comes back from under a pointer. Only what is new is read, once.
nonisolated final class ReadMap {
    typealias Shift = ScreenFollower.Shift

    static let cellWidth = LookComparison.partWidth, cellHeight = LookComparison.partHeight

    /// What becomes of a frame when the next one comes.
    struct Step {
        fileprivate enum Source {
            case empty
            /// It was elsewhere in the last frame.
            case moved(Shift)
            /// It was here before, and has been read then.
            case known(Float)
            /// An edge runs through it: one part of it moved, the other stayed.
            case rows(Shift)
            case new
        }
        fileprivate var sources: [(cell: Int, source: Source)] = []
        /// Places of the last frame that nobody has read and that are gone now.
        fileprivate var lost: [Int] = []
        /// Places nobody has read where something begins to go: the end of a line that is
        /// deleted, or that a window slides over, or a page that fades.
        fileprivate var going: [Int] = []
        /// Those of them that are part of a picture that moves all the time.
        fileprivate var restless: Set<Int> = []
        /// How far things moved, what moved most of them first.
        fileprivate(set) var shifts: [Shift] = []
        /// Most of what is different has only moved.
        fileprivate var isMove = false
        /// What was read while it was dark, and is lighter now.
        fileprivate var lighter: [Int] = []
        /// How strong what is still unread is now.
        fileprivate var strengths: [(cell: Int, strength: Float)] = []

        /// Something other than noise is different.
        var isChange: Bool { !sources.isEmpty || !lighter.isEmpty }
    }

    private struct Cell {
        var isUnread = false
        /// Only read while it moved. Some of it may have been cut off or under
        /// the pointer then.
        var isWeak = false
        /// Nobody could read it, and it is still there.
        var isIllegible = false
        var isEmpty = true
        /// Since when the oldest of what is unread has been on screen, here or
        /// where it was before.
        var since = Double.infinity
        /// When it last changed or moved.
        var changed = -Double.infinity
        /// Read a moment ago: not again before this.
        var quiet = -Double.infinity
        var pause = ReadMap.pause
        /// The end of a line was read here because it began to go. Not again before this.
        var calm = -Double.infinity
        /// How often in a row something else came before it had rested.
        var unrest = 0
    }

    let width: Int, height: Int
    /// Pixels per point of the recording: how large its text is.
    private let scale: CGFloat
    private let columns: Int, rows: Int
    private var cells: [Cell]
    /// For every pixel, whether what is there was read. Per pixel, because a
    /// page moves by pixels, and per cell a page that creeps would lose what is
    /// known of it. What is unread has the moment it came up as its mark.
    private var marks: LumaPlane, spare: LumaPlane
    private static let read: UInt8 = 0, weak: UInt8 = 255, illegible: UInt8 = 254
    private static let ticks = 250, tick = 0.1
    /// What was read in a cell before something else came: a caret that blinks,
    /// a pointer that passes, a menu that opens and closes.
    private struct Look { let bytes: [UInt8], strength: Float }
    private var known: [Int: [Look]] = [:]
    /// What each cell showed when something else in it was last noticed, or when it was read. A page
    /// that dissolves into another one looks the same in every single step.
    private let noticed: LumaPlane
    /// The frame in which that was looked for last.
    private var looked: (plane: LumaPlane, at: Double)
    /// How strong what is in a cell was when it was read. Text can't be read well
    /// while it fades in, and it is the same text all the time.
    private var strengths: [Float]
    /// How strong what is in a cell has been since it came. What gets weaker goes.
    private var peaks: [Float]
    private let knownLooks: Int
    private var recent: [Shift] = []
    private var searchesInVain = 0
    /// How many more times something can be read only because it is about to go.
    private var hurries = ReadMap.mostHurries, hurriedAt = 0.0
    /// The same for what came with an animation, or stood still for a moment in a film.
    private var stills = ReadMap.mostStills
    private let looks = LookComparison()
    private let nothing = [UInt8](repeating: 0, count: ReadMap.cellWidth)

    /// How long something has to stay before it is worth reading: it may only be
    /// half of what is coming.
    static let settle = 0.15
    /// What goes on and on is read after this long.
    static let patience = 0.5
    /// What was read while it moved is read again when it has stayed this long.
    static let rest = 0.4
    /// Something as small as a pointer has to stay this long. A pointer that goes
    /// on leaves nothing behind that has to be read.
    static let restOfSmall = 0.8
    /// A place that was read isn't read again before this, whatever comes. Who
    /// types is still typing.
    static let pause = 1.0
    /// From this often on, a place counts as one where a picture moves. It is
    /// looked at now and then, unless it comes to rest.
    /// More than the letters that can be typed into a cell one by one.
    private static let restless = 11
    private static let longestPause = 4.0
    /// Fewer unread cells than this are waited for until they rest: a pointer
    /// is on its way, or a letter is typed.
    private static let few = 24
    private static let mostHurries = 12.0, hurriesPerSecond = 6.0
    /// As often as somebody can look at one page after the other. A film has stills all the time.
    private static let mostStills = 4.0, stillsPerSecond = 1.0
    /// What has less of its strength left is about to go, as a variance.
    private static let fading: Float = 0.7
    /// Who deletes a letter has looked at it for longer than this, and a pointer on its
    /// way never stays that long.
    private static let glance = 0.11

    init?(width: Int, height: Int, scale: CGFloat = 1) {
        guard width >= Self.cellWidth, height >= Self.cellHeight else { return nil }
        self.width = width
        self.height = height
        self.scale = max(1, scale)
        columns = (width + Self.cellWidth - 1) / Self.cellWidth
        rows = (height + Self.cellHeight - 1) / Self.cellHeight
        cells = Array(repeating: Cell(), count: columns * rows)
        strengths = Array(repeating: .infinity, count: columns * rows)
        peaks = Array(repeating: 0, count: columns * rows)
        marks = LumaPlane(width: width, height: height)
        spare = LumaPlane(width: width, height: height)
        noticed = LumaPlane(width: width, height: height)
        looked = (LumaPlane(width: width, height: height), 0)
        knownLooks = width * height > 9_000_000 ? 2 : 3
    }

    // MARK: Going on

    /// The first frame, or the first one of another take: all of it is new.
    func begin(with plane: LumaPlane, at time: Double) {
        known = [:]
        recent = []
        searchesInVain = 0
        hurriedAt = time
        for other in [noticed, looked.plane] { memcpy(other.bytes, plane.bytes, width * height) }
        looked.at = time
        for cell in cells.indices {
            let at = corner(cell), isEmpty = looks.isEmpty(plane, at.x, at.y)
            cells[cell] = Cell(isUnread: !isEmpty, isEmpty: isEmpty, since: isEmpty ? .infinity : time, changed: time)
            fill(marks, cell, isEmpty ? Self.read : Self.mark(at: time))
            strengths[cell] = isEmpty ? LookComparison.noise : .infinity
            peaks[cell] = isEmpty ? 0 : looks.strength(plane, at.x, at.y)
        }
    }

    /// What has become something else a little in every frame is new as soon as it rests. While it
    /// changes nobody could read it well, and nothing would be known again by how it looked then.
    /// - Parameters:
    ///   - plane: The frame that has been up since `start`, until `time`.
    func findSlowChanges(in plane: LumaPlane, since start: Double, until time: Double) {
        guard time - looked.at >= Self.rest else { return }
        for cell in cells.indices where !cells[cell].isUnread {
            let at = corner(cell)
            guard !isIdentical(noticed, plane, at.x, at.y), !isSame(noticed, at.x, at.y, plane, at.x, at.y),
                  time - start >= Self.rest || isSame(looked.plane, at.x, at.y, plane, at.x, at.y) else { continue }
            let isEmpty = looks.isEmpty(plane, at.x, at.y)
            fill(marks, cell, isEmpty ? Self.read : Self.mark(at: looked.at))
            cells[cell].isEmpty = isEmpty
            strengths[cell] = isEmpty ? LookComparison.noise : .infinity
            peaks[cell] = isEmpty ? 0 : looks.strength(plane, at.x, at.y)
            update(cell, at: time)
            notice(cell, in: plane)
        }
        memcpy(looked.plane.bytes, plane.bytes, width * height)
        looked.at = time
    }

    /// Works out where everything in the next frame comes from.
    func compare(_ old: LumaPlane, with next: LumaPlane) -> Step {
        var step = Step(), changed: [Int] = []
        for row in 0..<rows {
            let y = min(row * Self.cellHeight, height - Self.cellHeight)
            guard memcmp(old.bytes + y * width, next.bytes + y * width, width * Self.cellHeight) != 0 else { continue }
            for column in 0..<columns {
                let x = min(column * Self.cellWidth, width - Self.cellWidth)
                let cell = row * columns + column
                guard !isIdentical(old, next, x, y) else { continue }
                guard !isSame(old, x, y, next, x, y) else {
                    let strength = looks.strength(next, x, y)
                    if cells[cell].isUnread {
                        step.strengths.append((cell, strength))
                        if strength < Self.fading * peaks[cell] { step.going.append(cell) }
                    } else if strength > 3 * strengths[cell] {
                        step.lighter.append(cell)
                    }
                    continue
                }
                changed.append(cell)
            }
        }
        guard !changed.isEmpty else { return step }

        var open: [Int] = []
        for cell in changed {
            let at = corner(cell)
            if looks.isEmpty(next, at.x, at.y) { step.sources.append((cell, .empty)) } else { open.append(cell) }
        }
        var moves = moves(from: old, to: next, open: open, changed: changed)
        func fits(_ cell: Int, _ move: Shift) -> Bool {
            let at = corner(cell)
            return isMoved(old, by: move, next, at.x, at.y)
        }
        // A cell or two that look like others by chance are no page that moved.
        let main = moves.first { move in open.lazy.filter { fits($0, move) }.prefix(3).count == 3 }
        moves.removeAll { $0 == main }
        var used = [Shift: Int](), left: [Int] = []
        for run in runs(of: open, gap: 3) {
            let isMain = run.map { cell in main.map { fits(cell, $0) } ?? false }
            // The rows of a list are made of the same words. So a line is an old one
            // only when all of it came from one place.
            if isMain.contains(false), run.count >= 3, let move = moves.first(where: { move in run.allSatisfy { fits($0, move) } }) {
                step.sources += run.map { ($0, .moved(move)) }
                used[move, default: 0] += run.count
                continue
            }
            for (cell, isMain) in zip(run, isMain) {
                guard isMain, let main else { left.append(cell); continue }
                step.sources.append((cell, .moved(main)))
                used[main, default: 0] += 1
            }
        }
        for cell in left { step.sources.append((cell, isKnown(cell, next).map { .known($0) } ?? main.map { .rows($0) } ?? .new)) }
        step.shifts = used.sorted { ($0.value, $1.key.y) > ($1.value, $0.key.y) }.map(\.key)
        step.isMove = main.map { used[$0, default: 0] * 2 >= open.count } ?? false
        // A pointer that goes on takes nothing along but itself. Text goes as a line,
        // also when only its last letters haven't been read.
        let lines = runs(of: changed, gap: 1).filter(isWide)
        let losses = changed.filter { cells[$0].isUnread && !cells[$0].isEmpty }.map { (cell: $0, loss: loss(of: $0, from: old, to: next, shifts: step.shifts)) }
        step.lost = lost(losses.filter { $0.loss == .all }.map(\.cell), in: Set(lines.flatMap { $0 }))
        // What was here before is here again: a pointer has gone on.
        step.going += losses.filter { $0.loss != .none && isKnown($0.cell, next) == nil }.map(\.cell)
        for line in lines where line.lazy.filter({ self.cells[$0].unrest >= Self.restless }).count * 2 > line.count {
            step.restless.formUnion(line)
        }
        return step
    }

    /// The next frame is up.
    /// - Parameter places: Where something private is. What comes back there has
    ///   to be read again: nobody knows whether it is still covered.
    func go(_ step: Step, from old: LumaPlane, to next: LumaPlane, at time: Double, notKnowing places: [CGRect] = []) {
        for (cell, strength) in step.strengths { peaks[cell] = max(peaks[cell], strength) }
        guard step.isChange else { return }
        memcpy(spare.bytes, marks.bytes, width * height)
        let mark = Self.mark(at: time)
        for (cell, source) in step.sources {
            let at = corner(cell)
            // What was read here may come back, unless it was only passing.
            if case .moved = source {} else if !cells[cell].isUnread, !cells[cell].isIllegible, !cells[cell].isEmpty, time - cells[cell].changed >= Self.settle,
               !places.contains(where: { $0.intersects(rect(cell)) }) {
                keep(old, cell)
            }
            var isNew = false
            switch source {
            case .empty, .known:
                fill(spare, cell, Self.read)
            case .new:
                isNew = true
                fill(spare, cell, mark)
            case .moved(let shift):
                for row in 0..<Self.cellHeight {
                    memcpy(spare.bytes + (at.y + row) * width + at.x, marks.bytes + (at.y + row - shift.y) * width + at.x - shift.x, Self.cellWidth)
                }
            case .rows(let shift):
                isNew = true
                for y in at.y..<at.y + Self.cellHeight where !isSameRow(old, at.x, y, next, at.x, y) {
                    let from = (x: at.x - shift.x, y: y - shift.y)
                    if from.y >= 0, from.y < height, from.x >= 0, from.x + Self.cellWidth <= width, isSameRow(old, from.x, from.y, next, at.x, y) {
                        memcpy(spare.bytes + y * width + at.x, marks.bytes + from.y * width + from.x, Self.cellWidth)
                    } else {
                        memset(spare.bytes + y * width + at.x, Int32(looks.isEmpty(next, at.x, y, height: 1) ? Self.read : mark), Self.cellWidth)
                    }
                }
            }
            if time - cells[cell].changed > 2 * cells[cell].pause { (cells[cell].unrest, cells[cell].pause) = (0, Self.pause) }
            // Where a page comes in, there is something new all the time.
            if isNew, !step.isMove { cells[cell].unrest += 1 }
            cells[cell].changed = time
            if case .empty = source { cells[cell].isEmpty = true } else { cells[cell].isEmpty = false }
            switch source {
            case .known(let strength): strengths[cell] = strength
            // Whatever may come out of it.
            case .empty: strengths[cell] = LookComparison.noise
            default: strengths[cell] = .infinity
            }
        }
        // Who types doesn't write that much at once.
        if !step.isMove {
            let new = step.sources.compactMap { entry -> Int? in if case .new = entry.source { return entry.cell } else { return nil } }.sorted()
            for cell in runs(of: new, gap: 1).filter(isWide).joined() where cells[cell].unrest < Self.restless { (cells[cell].quiet, cells[cell].calm) = (-.infinity, -.infinity) }
        }
        for cell in step.sources.map(\.cell) + step.lighter { peaks[cell] = strength(next, cell) }
        for cell in step.lighter {
            fill(spare, cell, mark)
            strengths[cell] = .infinity
            cells[cell].isEmpty = false
            cells[cell].changed = time
        }
        swap(&marks, &spare)
        for cell in step.sources.map(\.cell) + step.lighter {
            update(cell, at: time)
            notice(cell, in: next)
        }
        recent = Array((step.shifts + recent.filter { !step.shifts.contains($0) }).prefix(3))
    }

    /// Everything in `areas` was read in `plane`, the frame that is up until `time`.
    /// - Parameter isHurried: Only because something was about to go. What comes now is
    ///   something else, and doesn't have to wait.
    /// - Parameter isLegible: Otherwise it was tried in vain. It isn't tried again, but
    ///   the map knows for how long it stays.
    func markRead(_ areas: [CGRect], on plane: LumaPlane, until time: Double, isHurried: Bool = false, isLegible: Bool = true) {
        for area in areas {
            guard let part = inside(area) else { continue }
            let touched = indices(touching: part)
            // What still moved may have been cut off, or under the pointer.
            var isCalm = [Int: Bool]()
            for cell in touched {
                isCalm[cell] = time - cells[cell].changed >= Self.settle
                let at = corner(cell)
                notice(cell, in: plane)
                strengths[cell] = max(LookComparison.noise, looks.strength(plane, at.x, at.y))
                if cells[cell].unrest >= Self.restless { cells[cell].pause = min(Self.longestPause, cells[cell].pause * 2) }
                if !isHurried || cells[cell].unrest >= Self.restless { cells[cell].quiet = time + cells[cell].pause }
                if isHurried { cells[cell].calm = time + Self.pause }
            }
            for cell in touched {
                let overlap = rect(cell).intersection(part)
                guard !overlap.isNull, isLegible || cells[cell].isUnread || cells[cell].isWeak else { continue }
                let mark = !isLegible ? Self.illegible : isCalm[cell] == true ? Self.read : Self.weak
                for y in Int(overlap.minY)..<Int(overlap.maxY) {
                    memset(marks.bytes + y * width + Int(overlap.minX), Int32(mark), Int(overlap.width))
                }
            }
            for cell in touched { update(cell, at: time) }
        }
    }

    /// Whether something is on screen that nobody could read.
    var hasIllegible: Bool { cells.contains(where: \.isIllegible) }

    /// Since when something is on screen in `areas` that hasn't been read; nil when nothing is.
    func unreadSince(in areas: [CGRect]) -> Double? {
        areas.compactMap(inside).flatMap(indices).filter { cells[$0].isUnread }.map { cells[$0].since }.min()
    }

    /// What is in `area` has to be read, although it looks like something that
    /// was read before.
    func renew(_ area: CGRect, at time: Double) {
        guard let part = inside(area) else { return }
        for cell in indices(touching: part) where !cells[cell].isEmpty {
            fill(marks, cell, Self.mark(at: time))
            cells[cell].quiet = -.infinity
            update(cell, at: time)
        }
    }

    /// What was remembered at `area` doesn't count any more: it has turned out to
    /// be private, and nobody would cover it when it comes back.
    func forget(_ area: CGRect) {
        guard let part = inside(area) else { return }
        for cell in indices(touching: part) { known[cell] = nil }
    }

    // MARK: When to read, and what

    struct Reading {
        /// Where to read now.
        var areas: [CGRect] = []
        /// Not because it rests, but because it goes.
        var isHurried = false
        /// What goes without anybody having read it.
        var missed: [CGRect] = []
        /// The same in a picture that moves all the time: a film, or for a
        /// moment a window that opens and a page that is zoomed.
        var flashed: [CGRect] = []
    }

    /// What to read of the frame that is up until `time`.
    /// - Parameter step: What the next frame does to it; nil for a last frame,
    ///   after which nothing is left to be read.
    func reading(until time: Double, before step: Step?) -> Reading {
        hurries = min(Self.mostHurries, hurries + max(0, time - hurriedAt) * Self.hurriesPerSecond)
        stills = min(Self.mostStills, stills + max(0, time - hurriedAt) * Self.stillsPerSecond)
        hurriedAt = time
        guard let step else { return Reading(areas: areas(until: time, isLast: true)) }
        if isTimeToRead(until: time) { return Reading(areas: areas(until: time)) }
        // What has rested is no film: a page that has zoomed in, and goes again before anybody
        // would look there for a film.
        let restless = step.restless.filter { !hasRested(cells[$0], until: time) }
        let lost = step.lost.filter { !restless.contains($0) }, going = step.going.filter { !restless.contains($0) && isWorthAHurry($0, until: time) }
        // Nobody can read every frame of a film.
        var reading = Reading(flashed: boxes(around: step.lost.filter(restless.contains)).filter(canHoldText))
        guard !lost.isEmpty || !going.isEmpty else { return reading }
        let isStill = (lost + going).allSatisfy { cells[$0].unrest >= Self.restless }
        // Some are kept for what goes all at once.
        if isStill ? stills >= 1 : hurries >= (lost.isEmpty ? 4 : 1) {
            if isStill { stills -= 1 } else { hurries -= 1 }
            reading.areas = areas(until: time, isLast: true)
            reading.isHurried = true
        } else {
            reading.missed = boxes(around: lost).filter(canHoldText)
        }
        return reading
    }

    /// Something begins to go in a cell. A pointer or a caret does that all the time,
    /// and leaves nothing behind that anybody would have to read.
    private func isWorthAHurry(_ index: Int, until time: Double) -> Bool {
        let cell = cells[index], first = index / columns * columns
        guard cell.unrest < Self.restless || hasRested(cell, until: time) else { return false }
        let line = (first..<first + columns).filter { cells[$0].isUnread }
        if runs(of: line, gap: 1).contains(where: { $0.contains(index) && isWide($0) }) { return true }
        return time >= cell.calm && time - cell.changed >= Self.glance
    }

    /// Whether the frame that is up until `time` should be read.
    func isTimeToRead(until time: Double) -> Bool {
        var resting: [Int] = [], waiting = 0
        for index in cells.indices where cells[index].isUnread || cells[index].isWeak {
            let cell = cells[index]
            if isAtRest(cell, until: time) {
                if time - cell.changed >= Self.restOfSmall { return true }
                resting.append(index)
            }
            if cell.isUnread, isImpatient(cell, until: time) { waiting += 1 }
        }
        return waiting >= Self.few || isWide(resting)
    }

    private func hasRested(_ cell: Cell, until time: Double) -> Bool { time - cell.changed >= Self.rest }

    private func isAtRest(_ cell: Cell, until time: Double) -> Bool {
        let rested = time - cell.changed
        guard rested >= (cell.isUnread && cell.unrest < Self.restless ? Self.settle : Self.rest) else { return false }
        return time >= cell.quiet
    }

    private func isImpatient(_ cell: Cell, until time: Double) -> Bool { time - cell.since >= Self.patience && time >= cell.quiet }

    /// - Parameter isLast: Whatever hasn't been read yet, because it is about to go.
    private func areas(until time: Double, isLast: Bool = false) -> [CGRect] {
        let wanted = cells.indices.filter { index in
            let cell = cells[index]
            guard cell.isUnread || cell.isWeak else { return false }
            if isLast { return cell.isUnread && (cell.unrest < Self.restless || hasRested(cell, until: time)) }
            // What has only just come goes along with the rest, and so does what
            // would be read again in a moment.
            return cell.isUnread && (cell.unrest < Self.restless || time >= cell.quiet)
                || cell.isWeak && time - cell.changed >= Self.settle && cell.unrest < Self.restless
        }
        return boxes(around: wanted).map(alongItsLine)
    }

    /// Whether some of `cells` are next to each other in a row that is wider than
    /// a pointer, or than the letter or two that were typed last.
    private func isWide(_ cells: [Int]) -> Bool {
        runs(of: cells, gap: 1).contains { CGFloat(($0[$0.count - 1] - $0[0] + 1) * Self.cellWidth) >= 96 * scale + 32 }
    }

    /// Whether there is room for a word in it: the seconds of a clock aren't
    /// worth a warning.
    private func canHoldText(_ box: CGRect) -> Bool { box.width >= 64 * scale }

    // MARK: Boxes around cells

    /// Cells that follow each other in a row, with at most `gap` others between two of them.
    private func runs(of cells: [Int], gap: Int) -> [[Int]] {
        var result: [[Int]] = []
        for cell in cells {
            if let last = result.last?.last, last / columns == cell / columns, cell - last <= gap + 1 {
                result[result.count - 1].append(cell)
            } else {
                result.append([cell])
            }
        }
        return result
    }

    /// Rectangles around cells that are next to each other or nearly so.
    private func boxes(around wanted: [Int]) -> [CGRect] {
        var done: [CGRect] = [], open: [CGRect] = []
        // With gaps as wide as between two words.
        for run in runs(of: wanted, gap: 3) {
            let row = rect(run[0]).union(rect(run[run.count - 1])), far = CGFloat((run[0] / columns - 2) * Self.cellHeight)
            done += open.filter { $0.maxY < far }
            open.removeAll { $0.maxY < far }
            var box = row
            let reach = row.insetBy(dx: -CGFloat(Self.cellWidth), dy: -CGFloat(3 * Self.cellHeight))
            for other in open where other.intersects(reach) { box = box.union(other) }
            open.removeAll { $0.intersects(reach) }
            open.append(box)
        }
        return done + open
    }

    /// A letter means nothing without its word, and a word may need the ones in
    /// front of it, or the line above: "Password:".
    private func alongItsLine(_ box: CGRect) -> CGRect {
        let gap = Int((2 * scale).rounded(.up)) + 1, reach = Int(40 * scale)
        let top = index(0, Int(box.minY)) / columns, bottom = index(0, Int(box.maxY) - 1) / columns
        func isText(_ column: Int) -> Bool { (top...bottom).contains { !cells[$0 * columns + column].isEmpty } }
        func far(from start: Int, by step: Int) -> Int {
            var end = start, column = start + step
            while column >= 0, column < columns, abs(column - end) <= gap, abs(column - start) <= reach {
                if isText(column) { end = column }
                column += step
            }
            return end
        }
        let left = far(from: Int(box.minX) / Self.cellWidth, by: -1), right = far(from: min(columns - 1, (Int(box.maxX) - 1) / Self.cellWidth), by: 1)
        let across = CGRect(x: CGFloat(left * Self.cellWidth), y: box.minY, width: CGFloat((right - left + 1) * Self.cellWidth), height: box.height).union(box)
        return across.insetBy(dx: -16 * scale, dy: -36 * scale).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }

    // MARK: Cells

    /// A cell's corner. The last ones reach back over their neighbours, so that
    /// all are whole.
    private func corner(_ cell: Int) -> (x: Int, y: Int) {
        (min(cell % columns * Self.cellWidth, width - Self.cellWidth), min(cell / columns * Self.cellHeight, height - Self.cellHeight))
    }

    private func strength(_ plane: LumaPlane, _ cell: Int) -> Float {
        let at = corner(cell)
        return looks.strength(plane, at.x, at.y)
    }

    private func rect(_ cell: Int) -> CGRect {
        let at = corner(cell)
        return CGRect(x: at.x, y: at.y, width: Self.cellWidth, height: Self.cellHeight)
    }

    private func index(_ x: Int, _ y: Int) -> Int {
        min(max(0, y / Self.cellHeight), rows - 1) * columns + min(max(0, x / Self.cellWidth), columns - 1)
    }

    private func inside(_ area: CGRect) -> CGRect? {
        let part = area.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return part.isNull || part.width < 1 || part.height < 1 ? nil : part
    }

    private func indices(touching part: CGRect) -> [Int] {
        let first = index(Int(part.minX), Int(part.minY)), last = index(Int(part.maxX) - 1, Int(part.maxY) - 1)
        // The last ones reach back over their neighbours.
        let right = last % columns == columns - 2 ? columns - 1 : last % columns, bottom = last / columns == rows - 2 ? rows - 1 : last / columns
        return (first / columns...bottom).flatMap { row in (first % columns...right).map { row * columns + $0 } }
    }

    private static func mark(at time: Double) -> UInt8 { UInt8(1 + Int((max(0, time) / tick).rounded(.down)) % ticks) }

    private static func moment(of mark: UInt8, at time: Double) -> Double {
        let now = Int((max(0, time) / tick).rounded(.down)), ago = ((now - Int(mark) + 1) % ticks + ticks) % ticks
        return Double(now - ago) * tick
    }

    /// Reads off the marks what a cell has in it.
    private func update(_ cell: Int, at time: Double) {
        let at = corner(cell)
        var since = Double.infinity, isWeak = false, isIllegible = false
        for y in at.y..<at.y + Self.cellHeight {
            let row = marks.bytes + y * width + at.x
            guard memcmp(row, nothing, Self.cellWidth) != 0 else { continue }
            // Most of the time all of a row is the same.
            let count = memcmp(row, row + 1, Self.cellWidth - 1) == 0 ? 1 : Self.cellWidth
            for x in 0..<count {
                switch row[x] {
                case Self.read: break
                case Self.weak: isWeak = true
                case Self.illegible: isIllegible = true
                default: since = min(since, Self.moment(of: row[x], at: time))
                }
            }
        }
        cells[cell].since = since
        cells[cell].isUnread = since.isFinite
        cells[cell].isWeak = isWeak && !since.isFinite
        cells[cell].isIllegible = isIllegible
    }

    private func notice(_ cell: Int, in plane: LumaPlane) {
        let at = corner(cell)
        for row in at.y..<at.y + Self.cellHeight { memcpy(noticed.bytes + row * width + at.x, plane.bytes + row * width + at.x, Self.cellWidth) }
    }

    private func fill(_ plane: LumaPlane, _ cell: Int, _ value: UInt8) {
        let at = corner(cell)
        for y in at.y..<at.y + Self.cellHeight { memset(plane.bytes + y * width + at.x, Int32(value), Self.cellWidth) }
    }

    /// Remembers what was read in a cell before it goes.
    private func keep(_ old: LumaPlane, _ cell: Int) {
        guard isKnown(cell, old) == nil else { return }
        let at = corner(cell)
        var look = [UInt8](repeating: 0, count: Self.cellWidth * Self.cellHeight)
        look.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for row in 0..<Self.cellHeight { memcpy(base + row * Self.cellWidth, old.bytes + (at.y + row) * width + at.x, Self.cellWidth) }
        }
        var looks = known[cell] ?? []
        if looks.count >= knownLooks { looks.removeFirst() }
        looks.append(Look(bytes: look, strength: strengths[cell]))
        known[cell] = looks
    }

    /// - Returns: How strong it was when it was read; nil when it wasn't, or not well enough.
    private func isKnown(_ cell: Int, _ plane: LumaPlane) -> Float? {
        guard let kept = known[cell] else { return nil }
        let at = corner(cell), strength = looks.strength(plane, at.x, at.y)
        return kept.first { look in
            strength <= 3 * look.strength && look.bytes.withUnsafeBufferPointer { buffer in
                buffer.baseAddress.map { looks.isSame($0, Self.cellWidth, plane.bytes + at.y * width + at.x, width) } ?? false
            }
        }?.strength
    }

    // MARK: Comparing

    private func isIdentical(_ a: LumaPlane, _ b: LumaPlane, _ x: Int, _ y: Int) -> Bool {
        for row in y..<y + Self.cellHeight where memcmp(a.bytes + row * width + x, b.bytes + row * width + x, Self.cellWidth) != 0 { return false }
        return true
    }

    private func isSame(_ a: LumaPlane, _ ax: Int, _ ay: Int, _ b: LumaPlane, _ bx: Int, _ by: Int) -> Bool {
        looks.isSame(a.bytes + ay * width + ax, width, b.bytes + by * width + bx, width)
    }

    private func isSameRow(_ a: LumaPlane, _ ax: Int, _ ay: Int, _ b: LumaPlane, _ bx: Int, _ by: Int) -> Bool {
        looks.isSame(a.bytes + ay * width + ax, width, b.bytes + by * width + bx, width, height: 1)
    }

    /// Whether what is in a cell now was that far away in the last frame.
    private func isMoved(_ old: LumaPlane, by shift: Shift, _ next: LumaPlane, _ x: Int, _ y: Int) -> Bool {
        let fromX = x - shift.x, fromY = y - shift.y
        guard fromX >= 0, fromY >= 0, fromX + Self.cellWidth <= width, fromY + Self.cellHeight <= height else { return false }
        return isSame(old, fromX, fromY, next, x, y)
    }

    // MARK: What is gone

    /// Those of `gone` that are not at the side of something that only moves.
    /// - Parameter lines: A pointer that goes on isn't in them.
    private func lost(_ gone: [Int], in lines: Set<Int>) -> [Int] {
        let gone = Set(gone).intersection(lines)
        guard !gone.isEmpty else { return [] }
        // The side of a window that moves cuts through its cells: one part goes
        // along, the other doesn't. What lies next to them is still there.
        return gone.filter { cell in
            var alive = 0
            for y in max(0, cell / columns - 1)...min(rows - 1, cell / columns + 1) {
                for x in max(0, cell % columns - 1)...min(columns - 1, cell % columns + 1) {
                    let other = y * columns + x
                    if other != cell, cells[other].isUnread, !gone.contains(other) { alive += 1 }
                }
            }
            return alive <= 2
        }.sorted()
    }

    private enum Loss { case none, letter, all }

    /// What of a cell can be seen nowhere any more.
    private func loss(of cell: Int, from old: LumaPlane, to next: LumaPlane, shifts: [Shift]) -> Loss {
        let at = corner(cell), here = old.bytes + at.y * width + at.x
        // Or it only fades.
        let isAlike = looks.likeness(here, width, next.bytes + at.y * width + at.x, width, width: Self.cellWidth, height: Self.cellHeight) ?? 1 > 0.8
        // Something may have come next to it. So look at its strokes, and not at
        // what is between them.
        var counts = [Int](repeating: 0, count: 32), least = 255, most = 0
        for row in 0..<Self.cellHeight {
            for column in 0..<Self.cellWidth {
                let value = Int(here[row * width + column])
                counts[value / 8] += 1
                least = min(least, value)
                most = max(most, value)
            }
        }
        let paper = (counts.indices.max { counts[$0] < counts[$1] } ?? 0) * 8 + 4, contrast = max(most - paper, paper - least)
        guard contrast > 12 else { return .none }
        // It is still here, or was read here before. Or it has moved.
        let kept = known[cell] ?? []
        var written = 0, gone = 0, stayed = [Row](repeating: Row(), count: 1 + kept.count), moved = [Row](repeating: Row(), count: shifts.count)
        var all = 0, still = 0, missing = 0, columns: UInt32 = 0
        for row in 0..<Self.cellHeight {
            var strokes: UInt32 = 0
            for index in stayed.indices { stayed[index] = Row() }
            for index in moved.indices { moved[index] = Row() }
            for column in 0..<Self.cellWidth {
                let value = Int(here[row * width + column]), bit: UInt32 = 1 << UInt32(column)
                guard abs(value - paper) * 3 > contrast else { continue }
                strokes |= bit
                func isLike(_ other: UInt8) -> Bool { abs(Int(other) - value) * 4 < contrast }
                if isLike(next.bytes[(at.y + row) * width + at.x + column]) { stayed[0].bits |= bit }
                for index in kept.indices where isLike(kept[index].bytes[row * Self.cellWidth + column]) { stayed[index + 1].bits |= bit }
                for (index, shift) in shifts.enumerated() {
                    let x = at.x + column + shift.x, y = at.y + row + shift.y
                    if x >= 0, x < width, y >= 0, y < height, isLike(next.bytes[y * width + x]) { moved[index].bits |= bit }
                }
            }
            let known = (stayed + moved).reduce(UInt32(0)) { $0 | $1.bits } & strokes
            all += strokes.nonzeroBitCount
            still += known.nonzeroBitCount
            missing += (strokes & ~known).nonzeroBitCount
            columns |= strokes & ~known
            guard strokes.nonzeroBitCount >= 2 else { continue }
            written += 1
            if Row.most(stayed, moved) * 10 < strokes.nonzeroBitCount * 7 { gone += 1 }
        }
        if !isAlike, written > 0, gone * 2 >= written { return .all }
        // The others are there as they were.
        return still * 5 >= all * 2 && columns.nonzeroBitCount >= 2 && missing >= Int(6 * scale) ? .letter : .none
    }

    /// The strokes in one row of a cell that can still be accounted for.
    private struct Row {
        var bits: UInt32 = 0

        /// The side of a window may run through the row: what is on one side of it
        /// stayed, or was read before the window came, and the other side has moved.
        static func most(_ stayed: [Row], _ moved: [Row]) -> Int {
            var most = stayed.lazy.map(\.bits.nonzeroBitCount).max() ?? 0
            for other in moved {
                most = max(most, other.bits.nonzeroBitCount)
                for one in stayed {
                    for edge in 1..<ReadMap.cellWidth {
                        let left = UInt32.max >> UInt32(ReadMap.cellWidth - edge)
                        most = max(most, (one.bits & left | other.bits & ~left).nonzeroBitCount, (other.bits & left | one.bits & ~left).nonzeroBitCount)
                    }
                }
            }
            return most
        }
    }

    // MARK: What moved

    /// How far things may have moved, what explains most of the frame first.
    private func moves(from old: LumaPlane, to next: LumaPlane, open: [Int], changed: [Int]) -> [Shift] {
        guard open.count >= 3 else { return [] }
        let sample = stride(from: 0, to: open.count, by: max(1, open.count / 300)).map { open[$0] }
        var found: [(shift: Shift, count: Int)] = []
        func consider(_ shifts: [Shift]) {
            for shift in shifts where shift != .zero && !found.contains(where: { $0.shift == shift }) {
                let count = sample.reduce(0) { sum, cell in
                    let at = corner(cell)
                    return sum + (isMoved(old, by: shift, next, at.x, at.y) ? 1 : 0)
                }
                found.append((shift, count))
            }
        }
        /// How much of the frame the best of them explains.
        func explained() -> Double { Double(found.map(\.count).max() ?? 0) / Double(sample.count) }
        consider(recent)
        // A letter that is typed moves nothing.
        guard changed.count >= 12, let first = changed.first, let last = changed.last, last / columns - first / columns >= 2 else {
            return found.filter { $0.count > 0 }.sorted { $0.count > $1.count }.map(\.shift)
        }
        if explained() < 0.8 {
            consider(Self.verticalMoves(from: old, to: next, in: extent(of: changed)).map { Shift(x: 0, y: $0) })
        }
        // A window can go anywhere. That takes longer to find out, and in a film
        // there is nothing to be found.
        if explained() < 0.4, open.count >= 40 {
            searchesInVain += 1
            if searchesInVain <= 3 || searchesInVain % 10 == 0 {
                consider(windowMoves(from: old, to: next, open: open))
                if explained() >= 0.4 { searchesInVain = 0 }
            }
        } else {
            searchesInVain = 0
        }
        // A second page may have scrolled by another distance.
        if let best = found.max(by: { $0.count < $1.count }), explained() < 0.8 {
            let rest = open.filter { cell in
                let at = corner(cell)
                return !isMoved(old, by: best.shift, next, at.x, at.y)
            }
            if rest.count >= 30 { consider(Self.verticalMoves(from: old, to: next, in: extent(of: rest)).map { Shift(x: 0, y: $0) }) }
        }
        return Array(found.filter { $0.count > 0 }.sorted { $0.count > $1.count }.map(\.shift).prefix(6))
    }

    private func extent(of cells: [Int]) -> CGRect { cells.reduce(CGRect.null) { $0.union(rect($1)) } }

    /// Looks for where some of the text in the next frame was in the last one.
    private func windowMoves(from old: LumaPlane, to next: LumaPlane, open: [Int]) -> [Shift] {
        // Longer ones may reach from the window into what is next to it.
        let words = runs(of: open, gap: 0).filter { (2...8).contains($0.count) }.sorted { $0.count > $1.count }
        var tried: [CGRect] = [], found: [Shift] = []
        for word in words {
            let piece = extent(of: word).insetBy(dx: 0, dy: -CGFloat(Self.cellHeight)).intersection(next.bounds)
            guard !tried.contains(where: { $0.intersects(piece) }) else { continue }
            tried.append(piece)
            if let follower = ScreenFollower(piece, in: next), case .here(let place) = follower.step(in: old) {
                let shift = Shift(x: Int(piece.minX - place.minX), y: Int(piece.minY - place.minY))
                // Two that say the same.
                if shift != .zero, found.contains(shift) { return [shift] }
                found.append(shift)
            }
            if tried.count == 4 { break }
        }
        return found
    }
}

// MARK: - A page that scrolls

nonisolated extension ReadMap {
    /// How far the rows in `area` may have moved up or down, likeliest first.
    ///
    /// Rows are known by the brightness of a dozen parts of them, and compared
    /// for every distance at once. What all parts of a row have in common only
    /// says whether there is a line of text, and lines come at even distances.
    /// So they are compared without it first.
    static func verticalMoves(from old: LumaPlane, to next: LumaPlane, in area: CGRect, count: Int = 4) -> [Int] {
        let length = Int(area.height), band = Int(area.width) / bands
        guard band >= 2, length >= 24 else { return [] }
        let a = profile(of: old, in: area, band: band), b = profile(of: next, in: area, band: band)
        return best(count, from: withoutRows(a), to: withoutRows(b), length: length) + best(count, from: a, to: b, length: length)
    }

    private static let bands = 12

    /// The brightness of every part of every row, less what is usual there.
    private static func profile(of plane: LumaPlane, in area: CGRect, band: Int) -> [Float] {
        let left = Int(area.minX), top = Int(area.minY), length = Int(area.height)
        var result = [Float](repeating: 0, count: length * bands), line = [Float](repeating: 0, count: band * bands)
        for y in 0..<length {
            vDSP_vfltu8(plane.bytes + (top + y) * plane.width + left, 1, &line, 1, vDSP_Length(band * bands))
            line.withUnsafeBufferPointer { line in
                for index in 0..<bands { vDSP_meanv(line.baseAddress! + index * band, 1, &result[y * bands + index], vDSP_Length(band)) }
            }
        }
        result.withUnsafeMutableBufferPointer { result in
            for index in 0..<bands {
                var mean: Float = 0
                vDSP_meanv(result.baseAddress! + index, bands, &mean, vDSP_Length(length))
                mean = -mean
                vDSP_vsadd(result.baseAddress! + index, bands, &mean, result.baseAddress! + index, bands, vDSP_Length(length))
            }
        }
        return result
    }

    private static func withoutRows(_ profile: [Float]) -> [Float] {
        var result = profile
        result.withUnsafeMutableBufferPointer { result in
            for start in stride(from: 0, to: result.count, by: bands) {
                var mean: Float = 0
                vDSP_meanv(result.baseAddress! + start, 1, &mean, vDSP_Length(bands))
                mean = -mean
                vDSP_vsadd(result.baseAddress! + start, 1, &mean, result.baseAddress! + start, 1, vDSP_Length(bands))
            }
        }
        return result
    }

    private static func best(_ count: Int, from a: [Float], to b: [Float], length: Int) -> [Int] {
        func energies(_ profile: [Float]) -> [Double] {
            var sums = [0.0]
            sums.reserveCapacity(length + 1)
            profile.withUnsafeBufferPointer { profile in
                for y in 0..<length {
                    var squares: Float = 0
                    vDSP_svesq(profile.baseAddress! + y * bands, 1, &squares, vDSP_Length(bands))
                    sums.append(sums[y] + Double(squares))
                }
            }
            return sums
        }
        let energyA = energies(a), energyB = energies(b), far = length - max(24, length / 10)
        guard energyA[length] > 0, energyB[length] > 0, far > 0 else { return [] }
        var scores = [Float](repeating: 0, count: 2 * far + 1)
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for move in -far...far where move != 0 {
                    // Row y of the old frame is row y + move of the next one.
                    let from = max(0, -move), rows = length - abs(move)
                    var dot: Float = 0
                    vDSP_dotpr(a.baseAddress! + from * bands, 1, b.baseAddress! + (from + move) * bands, 1, &dot, vDSP_Length(rows * bands))
                    let energy = (energyA[from + rows] - energyA[from]) * (energyB[from + move + rows] - energyB[from + move])
                    // Two that are as good: the one that leaves more of the page.
                    if energy > 0 { scores[move + far] = dot / Float(energy.squareRoot()) - 0.002 * Float(abs(move)) / Float(length) }
                }
            }
        }
        var found: [Int] = []
        while found.count < count {
            var top: Float = 0, at: vDSP_Length = 0
            vDSP_maxvi(scores, 1, &top, &at, vDSP_Length(scores.count))
            guard top > 0.3 else { break }
            found.append(Int(at) - far)
            for near in max(0, Int(at) - 1)...min(scores.count - 1, Int(at) + 1) { scores[near] = 0 }
        }
        return found
    }
}
