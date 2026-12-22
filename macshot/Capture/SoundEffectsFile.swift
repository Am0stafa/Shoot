import Foundation

/// The click and key sounds of an edit as one sound file, as long as the edit.
/// One file with silence in it plays and exports like any other sound; a
/// timeline with a piece for every click takes seconds longer to read. The
/// file goes away with the object.
nonisolated final class SoundEffectsFile: @unchecked Sendable {
    let url: URL
    /// An editor can stay open for longer than the cleanup lets files live.
    private let hold: ScratchHold

    /// Samples written at a time. In large blocks even an hour takes less than
    /// half a second.
    private static let block = 262_144

    /// - Parameters:
    ///   - events: In order.
    ///   - frames: How long the edit is, in samples (`SoundEffect.sampleRate`).
    init(_ events: [SoundEffectEvent], frames: Int, in directory: URL = FileManager.default.temporaryDirectory) throws {
        // Swept by its name if macshot goes down meanwhile.
        url = directory.appendingPathComponent("macshot_effects_\(UUID().uuidString).caf")
        // It has no folder of its own, so it goes by its name.
        hold = ScratchHold(folder: url)
        try Self.header(frames: frames).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()

        // The block being filled, and what sounds on into the next one.
        let reach = SoundEffect.longest
        var samples = [Int16](repeating: 0, count: Self.block + reach)
        var isSilent = true, next = 0
        for start in stride(from: 0, to: frames, by: Self.block) {
            let count = min(Self.block, frames - start)
            try samples.withUnsafeMutableBufferPointer { samples in
                while next < events.count, events[next].frame < start + count {
                    let sound = events[next].effect.samples(version: events[next].version), place = events[next].frame - start
                    // Too soft for the few that overlap to add up to too much.
                    for index in 0..<sound.count { samples[place + index] &+= sound[index] }
                    isSilent = false
                    next += 1
                }
                let first = samples.baseAddress!
                try file.write(contentsOf: Data(bytesNoCopy: first, count: count * 2, deallocator: .none))
                guard !isSilent else { return }
                first.update(from: first + Self.block, count: reach)
                (first + reach).update(repeating: 0, count: Self.block)
                isSilent = !samples[..<reach].contains { $0 != 0 }
            }
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// A Core Audio file with one channel of 16 bits, up to its samples.
    private static func header(frames: Int) -> Data {
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        func add(_ name: String) { data.append(contentsOf: Array(name.utf8)) }
        add("caff"); add(UInt16(1)); add(UInt16(0))
        add("desc"); add(Int64(32))
        add(Double(SoundEffect.sampleRate).bitPattern)
        // 2: little-endian integers, as this Mac holds them.
        add("lpcm"); add(UInt32(2))
        add(UInt32(2)); add(UInt32(1)); add(UInt32(1)); add(UInt32(16))
        // Counts the edit number that comes before the samples.
        add("data"); add(Int64(4 + frames * 2)); add(UInt32(0))
        return data
    }
}
