import Accelerate
import CoreVideo
import Foundation

/// The last frames that were read, for looking back. As many as fit into so
/// much memory; frames in which nothing changed share theirs.
nonisolated struct PlaneHistory {
    struct Entry {
        let time: Double
        let plane: LumaPlane
    }

    private(set) var entries: [Entry] = []
    private(set) var bytes = 0
    let limit: Int

    init(limit: Int = 200 << 20) { self.limit = limit }

    /// Keeps a frame. The oldest ones make room for it.
    /// - Returns: Its plane, and whether it is the very same picture as the one before.
    mutating func append(_ pixels: CVPixelBuffer, at time: Double) -> (plane: LumaPlane, isSame: Bool)? {
        guard let plane = LumaPlane(pixels) else { return nil }
        if let last = entries.last?.plane, last.equals(plane) {
            entries.append(Entry(time: time, plane: last))
            trim()
            return (last, true)
        }
        bytes += plane.width * plane.height
        entries.append(Entry(time: time, plane: plane))
        trim()
        return (plane, false)
    }

    private mutating func trim() {
        var gone = 0, left = bytes
        // Never the last two: whoever follows something compares them.
        while entries.count - gone > 2, left > limit || entries.count - gone > 20_000 {
            if entries[gone].plane !== entries[gone + 1].plane { left -= entries[gone].plane.width * entries[gone].plane.height }
            gone += 1
        }
        guard gone > 0 else { return }
        entries.removeFirst(gone)
        bytes = left
    }

    mutating func removeAll() {
        entries = []
        bytes = 0
    }
}

nonisolated extension LumaPlane {
    func equals(_ other: LumaPlane) -> Bool {
        width == other.width && height == other.height && memcmp(bytes, other.bytes, width * height) == 0
    }

    /// Whether nothing at all is different inside `area`.
    func equals(_ other: LumaPlane, in area: CGRect) -> Bool {
        guard width == other.width, height == other.height else { return false }
        let part = area.integral.intersection(bounds)
        guard !part.isNull, part.width > 0 else { return true }
        let left = Int(part.minX), count = Int(part.width)
        for y in Int(part.minY)..<Int(part.maxY) where memcmp(bytes + y * width + left, other.bytes + y * width + left, count) != 0 { return false }
        return true
    }

    /// The first to the last row that shows something else. A codec's noise
    /// isn't something else.
    func changedRows(since other: LumaPlane, by most: Float = 10) -> Range<Int>? {
        guard width == other.width, height == other.height else { return 0..<height }
        let mine = UnsafeMutablePointer<Float>.allocate(capacity: 2 * width), theirs = mine + width, count = vDSP_Length(width)
        defer { mine.deallocate() }
        func isOther(_ row: Int) -> Bool {
            let a = bytes + row * width, b = other.bytes + row * width
            guard memcmp(a, b, width) != 0 else { return false }
            var difference: Float = 0
            vDSP_vfltu8(a, 1, mine, 1, count)
            vDSP_vfltu8(b, 1, theirs, 1, count)
            vDSP_vsub(theirs, 1, mine, 1, mine, 1, count)
            vDSP_maxmgv(mine, 1, &difference, count)
            return difference > most
        }
        guard let first = (0..<height).first(where: isOther), let last = (first..<height).last(where: isOther) else { return nil }
        return first..<last + 1
    }
}

nonisolated extension MovieFrames {
    /// Reads the frames of `start..<end` from the last to the first. A movie
    /// can only be read forwards, so this goes through it in pieces, each kept
    /// in memory until it has been looked at.
    /// - Parameter body: Gets every frame once, with the moment it comes up:
    ///   the one that is up at `start` counts from there. False ends the
    ///   reading.
    func readBackwards(from end: Double, to start: Double, memory: Int = 200 << 20, cancellation: MediaExportCancellation,
                       _ body: (LumaPlane, Double) throws -> Bool) throws {
        let start = max(0, start)
        // Whoever goes back often only wants to see the last few frames.
        var end = min(end, duration), length = 0.6
        while end - start > 0.000_1 {
            var piece = PlaneHistory(limit: memory)
            let from = max(start, end - length), last = end - 0.000_1
            try read(from: from, to: end, cancellation: cancellation) { pixels, time in
                guard time < last else { return true }
                guard piece.append(pixels, at: time) != nil else { throw ReadError.unreadable }
                return true
            }
            // A piece begins with the frame that was up already. When that came
            // is for the piece before to say.
            let isStart = from <= start + 0.000_1
            let whole = isStart || piece.entries.first.map { $0.time > from + 0.000_1 } == true ? piece.entries[...] : piece.entries.dropFirst()
            guard let first = whole.first else {
                if isStart { return }
                length *= 2
                continue
            }
            for entry in whole.reversed() {
                try cancellation.check()
                guard try body(entry.plane, entry.time) else { return }
            }
            // It may have been too much for the memory: go on where it starts.
            end = first.time
            length = min(20, max(0.2, piece.bytes > memory / 2 ? length / 2 : length * 1.5))
        }
    }
}
