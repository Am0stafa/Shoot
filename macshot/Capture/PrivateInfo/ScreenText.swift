import CoreGraphics
import Foundation

/// Something private that was read. In memory only.
nonisolated struct FoundText {
    var kind: SensitiveTextDetector.Kind
    /// As it is compared with other readings.
    var text: String
    /// In pixels, from the frame's top-left corner.
    var box: CGRect

    /// Two readings of the same text are the same text, although Vision may
    /// take one letter for another that looks like it.
    static func compared(_ text: some StringProtocol) -> String {
        let alike: [Character: Character] = ["o": "0", "q": "0", "i": "1", "l": "1", "|": "1", "!": "1", "s": "5", "b": "8", "z": "2"]
        return String(text.lowercased().compactMap { $0.isWhitespace ? nil : alike[$0] ?? $0 })
    }
}

/// The text on screen, as far as it has been read, and what was there before.
///
/// A password is known by the word beside it or above it, and the two are rarely
/// read together. The word has been there for minutes when somebody clicks
/// "Show", and the head of a table is far above the row that scrolls in, or comes
/// into sight after it. So what was read stays known: along with its page, also
/// above and below what can be seen of it, and in its place while another page is
/// there.
///
/// Like everything that was read it is in memory only, until the search ends.
nonisolated final class ScreenText {
    typealias Shift = ScreenFollower.Shift
    typealias Kind = SensitiveTextDetector.Kind

    struct Line {
        let observation: OCRTextObservation
        /// The picture it was read in, in pixels of the frame from its top-left corner.
        let picture: CGRect
        /// How far it has gone since then.
        fileprivate var moved = Shift.zero
        /// When and where it was in sight before, the last frame of each time. What is
        /// known to be private is covered there already.
        fileprivate var before: [(time: Double, moved: Shift)] = []
        /// What of it is private. Once that is known, it stays so.
        fileprivate var secrets: [Secret] = []

        init(_ observation: OCRTextObservation, in picture: CGRect) {
            self.observation = observation
            self.picture = picture
        }

        /// Where a part of it is now. Vision's boxes are fractions of the picture, from
        /// its bottom-left corner.
        private func place(_ box: CGRect, _ moved: Shift) -> CGRect {
            CGRect(x: picture.minX + box.minX * picture.width + CGFloat(moved.x), y: picture.minY + (1 - box.maxY) * picture.height + CGFloat(moved.y),
                   width: box.width * picture.width, height: box.height * picture.height)
        }

        var rect: CGRect { place(observation.boundingBox, moved) }

        fileprivate func moved(by shift: Shift) -> Line {
            var line = self
            line.moved = Shift(x: moved.x + shift.x, y: moved.y + shift.y)
            return line
        }

        fileprivate func text(_ secret: Secret, at moved: Shift? = nil) -> FoundText {
            FoundText(kind: secret.kind, text: FoundText.compared(observation.text[secret.range]),
                      box: place(observation.coverBox(for: secret.range), moved ?? self.moved))
        }

        fileprivate mutating func add(_ secret: Secret) {
            var secret = secret
            for other in secrets where other.range.overlaps(secret.range) {
                secret.range = min(other.range.lowerBound, secret.range.lowerBound)..<max(other.range.upperBound, secret.range.upperBound)
                if other.kind.severity > secret.kind.severity { secret.kind = other.kind }
            }
            secrets.removeAll { $0.range.overlaps(secret.range) }
            secrets.append(secret)
        }
    }

    fileprivate struct Secret {
        var kind: Kind
        var range: Range<String.Index>
    }

    /// Something else is in its place.
    private struct Gone {
        var line: Line
        let look: LumaPlane
        /// Where that would be now.
        var place: CGRect
        /// Which page went with it. Nil while its page is there, and the line only out of
        /// sight or under something: then it goes where its page goes.
        var page: Int?
        /// It could be seen when its page went.
        var wasInSight = false
    }

    private(set) var lines: [Line] = []
    private var gone: [Gone] = []
    private var pages = 0
    /// Two lines are on screen that nobody has seen together.
    private(set) var hasNews = false
    private let looks = LookComparison()
    /// As much as fits on several screens.
    private let mostGone: Int

    init(mostGone: Int = 1_500) { self.mostGone = mostGone }

    func removeAll() { (lines, gone, hasNews) = ([], [], false) }

    // MARK: What was read

    /// Takes in what was read in a part of the frame that is up.
    /// - Parameter isSecondLook: All of it was read in smaller pieces before, and better.
    func add(_ read: [Line], isSecondLook: Bool = false) {
        for var line in read {
            let rect = line.rect
            guard rect.width > 0, rect.height > 0 else { continue }
            let others = lines.indices.filter { Self.areOne(lines[$0].rect, rect) }
            // Where a picture ends, a line may be cut off. The one with more of it counts.
            if !others.isEmpty, isSecondLook || others.contains(where: { lines[$0].rect.width > 1.1 * rect.width }) { continue }
            line.before = others.flatMap { lines[$0].before }
            for index in others.reversed() { lines.remove(at: index) }
            // It came back, and wasn't recognized.
            let text = FoundText.compared(line.observation.text)
            for index in gone.indices.reversed() where gone[index].page == nil && Self.areOne(gone[index].line.rect, rect) {
                guard FoundText.compared(gone[index].line.observation.text) == text else { continue }
                line.before += gone.remove(at: index).line.before
            }
            lines.append(line)
            hasNews = true
        }
    }

    /// Whether two lines are one text in one place.
    private static func areOne(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.height > 0.6 * min(a.height, b.height) && shared.width > 0.8 * min(a.width, b.width)
    }

    // MARK: What is private

    /// What is private in lines that were read together.
    static func secrets(in lines: [Line], by detector: SensitiveTextDetector) -> [FoundText] {
        matches(in: lines, by: detector).map { lines[$0.line].text($0.secret) }
    }

    /// What is private now that all of this is known.
    /// - Returns: What is on screen, and what was there before, with the last frame
    ///   of every time.
    func secrets(by detector: SensitiveTextDetector) -> (now: [FoundText], before: [(text: FoundText, time: Double)]) {
        hasNews = false
        // Above and below what can be seen of a page.
        let behind = gone.indices.filter { index in
            let entry = gone[index]
            return entry.page == nil && !lines.contains { Self.areOne($0.rect, entry.line.rect) }
        }
        // Among more lines, one can be taken for what it isn't.
        for all in behind.isEmpty ? [lines] : [lines, lines + behind.map { gone[$0].line }] {
            for match in Self.matches(in: all, by: detector) {
                if match.line < lines.count { lines[match.line].add(match.secret) } else { gone[behind[match.line - lines.count]].line.add(match.secret) }
            }
        }
        var before: [(FoundText, Double)] = []
        func lookBack(_ line: inout Line) {
            for secret in line.secrets { before += line.before.map { (line.text(secret, at: $0.moved), $0.time) } }
            if !line.secrets.isEmpty { line.before = [] }
        }
        for index in lines.indices { lookBack(&lines[index]) }
        for index in gone.indices { lookBack(&gone[index].line) }
        return (lines.flatMap { line in line.secrets.map { line.text($0) } }, before)
    }

    private static func matches(in lines: [Line], by detector: SensitiveTextDetector) -> [(line: Int, secret: Secret)] {
        // The detector wants y to go up.
        let matches = detector.matches(in: lines.map { line -> SensitiveTextDetector.Line in
            let rect = line.rect
            return .init(text: line.observation.text, bounds: CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height))
        })
        return SensitiveTextDetector.covering(matches).compactMap { index, range in
            let kinds = matches.filter { $0.lineIndex == index && $0.range.overlaps(range) }.map(\.kind)
            return kinds.max { $0.severity < $1.severity }.map { (index, Secret(kind: $0, range: range)) }
        }
    }

    // MARK: Going on

    /// The next frame is up.
    /// - Parameters:
    ///   - time: When `old` came up.
    ///   - shifts: How far things moved.
    /// - Returns: Where something was that is somewhere else now, or that is forgotten.
    ///   What shows there again has to be read again.
    func go(from old: LumaPlane, at time: Double, to next: LumaPlane, shifts: [Shift]) -> [CGRect] {
        guard !lines.isEmpty || !gone.isEmpty else { return [] }
        let shifts = shifts.filter { $0 != .zero }
        var there: [Line] = [], left: [Line] = [], moves: [(rect: CGRect, shift: Shift)] = [], vacated: [CGRect] = []
        for line in lines {
            guard let shift = whereItWent(line.rect, from: old, to: next, shifts: shifts) else { left.append(line); continue }
            moves.append((line.rect, shift))
            there.append(shift == .zero ? line : line.moved(by: shift))
            if shift != .zero { vacated.append(line.rect) }
        }

        /// How far the page around `rect` went; nil when another one is there now.
        func pageMove(around rect: CGRect) -> Shift? {
            func isInColumn(_ other: CGRect) -> Bool { other.minX < rect.maxX && other.maxX > rect.minX }
            let column = moves.filter { isInColumn($0.rect) }
            guard let nearest = column.min(by: { abs($0.rect.midY - rect.midY) < abs($1.rect.midY - rect.midY) }) else { return nil }
            // The bars above and below a page stay when another one comes.
            guard nearest.shift != .zero || column.count >= left.lazy.filter({ isInColumn($0.rect) }).count else { return nil }
            return nearest.shift
        }
        pages += 1
        var hasMoved = Set<Int>()
        if !left.isEmpty || moves.contains(where: { $0.shift != .zero }) {
            for index in gone.indices where gone[index].page == nil {
                guard let shift = pageMove(around: gone[index].line.rect) else { gone[index].page = pages; continue }
                guard shift != .zero else { continue }
                vacated.append(gone[index].place)
                gone[index].line = gone[index].line.moved(by: shift)
                gone[index].place = gone[index].place.offsetBy(dx: CGFloat(shift.x), dy: CGFloat(shift.y))
                hasMoved.insert(index)
            }
        }
        comeBack(from: old, to: next, hasMoved, into: &there)

        for var line in left {
            guard let (look, place) = old.part(line.rect) else { vacated.append(line.rect); continue }
            if line.secrets.isEmpty { line.before.append((time, line.moved)) }
            let shift = pageMove(around: line.rect)
            if let shift, shift != .zero { vacated.append(line.rect) }
            gone.append(Gone(line: line.moved(by: shift ?? .zero), look: look, place: place.offsetBy(dx: CGFloat(shift?.x ?? 0), dy: CGFloat(shift?.y ?? 0)),
                             page: shift == nil ? pages : nil, wasInSight: shift == nil))
        }
        lines = there
        if gone.count > mostGone {
            vacated += gone.prefix(gone.count - mostGone).map(\.place)
            gone.removeFirst(gone.count - mostGone)
        }
        return vacated
    }

    /// What lay on them has gone, or their page scrolls back, or is there again.
    private func comeBack(from old: LumaPlane, to next: LumaPlane, _ moved: Set<Int>, into there: inout [Line]) {
        let back = gone.indices.filter { index in
            let entry = gone[index]
            guard next.bounds.contains(entry.place), moved.contains(index) || !old.equals(next, in: entry.place) else { return false }
            return looks.isSame(entry.look, entry.look.bounds, next, movedBy: Shift(x: Int(entry.place.minX), y: Int(entry.place.minY)))
        }
        guard !back.isEmpty else { return }
        for page in Set(back.compactMap { gone[$0].page }) {
            // Two pages may have the same title. This is the one when most of it is there,
            // and then what is above and below it is there as well.
            let seen = gone.lazy.filter { $0.page == page && $0.wasInSight }.count
            guard back.lazy.filter({ self.gone[$0].page == page && self.gone[$0].wasInSight }).count * 2 >= seen else { continue }
            for index in gone.indices where gone[index].page == page { (gone[index].page, gone[index].wasInSight) = (nil, false) }
        }
        for index in back.reversed() {
            var line = gone.remove(at: index).line
            hasNews = true
            // It was read again meanwhile, or only a part of it that looked out.
            let others = there.indices.filter { Self.areOne(there[$0].rect, line.rect) }
            if let whole = others.first(where: { there[$0].rect.width > 0.9 * line.rect.width }) {
                there[whole].before += line.before
                continue
            }
            line.before += others.flatMap { there[$0].before }
            for other in others.reversed() { there.remove(at: other) }
            there.append(line)
        }
    }

    /// - Returns: How far a line has moved; nil when it isn't in sight any more.
    private func whereItWent(_ rect: CGRect, from old: LumaPlane, to next: LumaPlane, shifts: [Shift]) -> Shift? {
        let part = rect.integral.intersection(old.bounds)
        guard !part.isNull, part.width >= 4, part.height >= 4 else { return nil }
        if old.equals(next, in: part) || looks.isSame(old, part, next) { return .zero }
        return shifts.first { shift in
            let x = CGFloat(shift.x), y = CGFloat(shift.y), there = part.offsetBy(dx: x, dy: y).intersection(next.bounds)
            guard !there.isNull, there.width * 2 >= part.width, there.height * 2 >= part.height else { return false }
            return looks.isSame(old, there.offsetBy(dx: -x, dy: -y), next, movedBy: shift)
        }
    }
}

private nonisolated extension LumaPlane {
    /// A copy of a part of it, and where that is.
    func part(_ area: CGRect) -> (LumaPlane, CGRect)? {
        let part = area.integral.intersection(bounds)
        guard !part.isNull, part.width >= 4, part.height >= 4 else { return nil }
        let copy = LumaPlane(width: Int(part.width), height: Int(part.height))
        for y in 0..<copy.height { memcpy(copy.bytes + y * copy.width, bytes + (Int(part.minY) + y) * width + Int(part.minX), copy.width) }
        return (copy, part)
    }
}
