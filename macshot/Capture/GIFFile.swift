import Foundation

/// How often a GIF plays. The raw values are stored with the settings and in
/// presets: never rename one.
nonisolated enum GIFLoop: String, CaseIterable, Sendable {
    case forever, once, threeTimes

    /// The repeats after the first play, as the file states them: 0 is
    /// forever, and a file that says nothing plays once.
    var repeats: Int? {
        switch self {
        case .forever: return 0
        case .once: return nil
        case .threeTimes: return 2
        }
    }
}

/// What a GIF file says about itself, read without decoding a picture.
nonisolated struct GIFFile: Equatable, Sendable {
    let width: Int
    let height: Int
    private(set) var frames = 0
    /// How long the frames show together, in hundredths of a second.
    private(set) var hundredths = 0
    /// Repeats after the first play; nil when the file doesn't say.
    private(set) var repeats: Int?

    /// Nil when the file is not a GIF or ends before its last block.
    init?(contentsOf url: URL) {
        // Mapped: an animation can be larger than what the app can hold.
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data)
    }

    init?(_ data: Data) {
        var bytes = GIFReader(data)
        guard let header = bytes.take(13), [Data("GIF87a".utf8), Data("GIF89a".utf8)].contains(header.prefix(6)) else { return nil }
        let fields = [UInt8](header)
        width = Int(fields[6]) | Int(fields[7]) << 8
        height = Int(fields[8]) | Int(fields[9]) << 8
        guard bytes.skip(Self.paletteSize(fields[10])) else { return nil }
        while let kind = bytes.byte() {
            switch kind {
            case 0x3b:
                return
            case 0x2c:
                guard let descriptor = bytes.take(9), bytes.skip(Self.paletteSize([UInt8](descriptor)[8]) + 1),
                      bytes.skipBlocks() else { return nil }
                frames += 1
            case 0x21:
                guard let label = bytes.byte(), let length = bytes.byte(), let block = bytes.take(Int(length)) else { return nil }
                let content = [UInt8](block)
                if label == 0xf9, content.count == 4 {
                    hundredths += Int(content[1]) | Int(content[2]) << 8
                    guard bytes.skipBlocks() else { return nil }
                } else if label == 0xff, block == Data("NETSCAPE2.0".utf8) {
                    guard let length = bytes.byte(), let loop = bytes.take(Int(length)) else { return nil }
                    let content = [UInt8](loop)
                    if content.count == 3, content[0] == 1 { repeats = Int(content[1]) | Int(content[2]) << 8 }
                    guard bytes.skipBlocks() else { return nil }
                } else if length > 0 {
                    guard bytes.skipBlocks() else { return nil }
                }
            default:
                return nil
            }
        }
        return nil
    }

    private static func paletteSize(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
}

/// Steps through a GIF's blocks.
private nonisolated struct GIFReader {
    private let data: Data
    private var cursor: Data.Index

    init(_ data: Data) { self.data = data; cursor = data.startIndex }

    mutating func byte() -> UInt8? {
        guard cursor < data.endIndex else { return nil }
        defer { cursor += 1 }
        return data[cursor]
    }

    mutating func take(_ count: Int) -> Data? {
        guard count <= data.endIndex - cursor else { return nil }
        defer { cursor += count }
        return data.subdata(in: cursor..<(cursor + count))
    }

    mutating func skip(_ count: Int) -> Bool {
        guard count <= data.endIndex - cursor else { return false }
        cursor += count
        return true
    }

    /// Past a chain of data blocks, which ends with an empty one.
    mutating func skipBlocks() -> Bool {
        while let length = byte() {
            if length == 0 { return true }
            guard skip(Int(length)) else { return false }
        }
        return false
    }
}
