import AppKit

/// Where a pin is and what it looks like, as it is kept for the next launch.
nonisolated struct PinRecord: Codable, Equatable {
    var createdAt = Date.distantPast
    /// The picture's size in points. Its file only knows the pixels.
    var width = 0.0
    var height = 0.0
    /// The lower left corner of the picture. Nil: nobody knows any more.
    var x: Double?
    var y: Double?
    var scale = 1.0
    var opacity = 1.0
    var isLocked = false
    var isHiddenFromCaptures = false
    /// Put away with Hide All.
    var isHidden = false
}

extension PinRecord {
    nonisolated init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        createdAt = container.decode(.createdAt, or: createdAt)
        width = container.decode(.width, or: width)
        height = container.decode(.height, or: height)
        x = container.decodeOptional(.x)
        y = container.decodeOptional(.y)
        scale = container.decode(.scale, or: scale)
        opacity = container.decode(.opacity, or: opacity)
        isLocked = container.decode(.isLocked, or: isLocked)
        isHiddenFromCaptures = container.decode(.isHiddenFromCaptures, or: isHiddenFromCaptures)
        isHidden = container.decode(.isHidden, or: isHidden)
    }

    /// The size of `picture`, unless what is written here can't belong to it.
    nonisolated func size(of picture: CGImage) -> NSSize {
        let pixels = NSSize(width: picture.width, height: picture.height)
        guard width >= 1, height >= 1, width <= pixels.width * 2,
              abs(width * pixels.height - height * pixels.width) <= 0.02 * width * pixels.height else { return pixels }
        return NSSize(width: width, height: height)
    }
}

/// Keeps pins on disk for the next launch.
///
/// A pin has two files, its picture and its record. The picture is written
/// first and removed last, so either of them alone is what a crash left
/// behind, and is cleared away. The picture is what the pin shows and nothing
/// else: what a redaction covers isn't in it.
final class PinStore {
    nonisolated struct KeptPin {
        let id: UUID
        let record: PinRecord
        let picture: CGImage
    }

    /// Opt-in: the pictures stay on disk until their pins are closed.
    nonisolated static let userDefaultsKey = "keepPinsAfterRestart"
    nonisolated static let maximumPins = 20

    /// A pin that could not be written.
    var onFailure: (UUID, Error) -> Void = { _, _ in }

    private let folder: URL
    private let queue = DispatchQueue(label: "macshot.pins", qos: .utility)
    private var pendingWrites = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.folder = folder ?? support.appendingPathComponent("com.sw33tlie.macshot/Pins", isDirectory: true)
    }

    // MARK: - Writing

    /// - Parameter image: Only the first time. It never changes.
    func save(_ record: PinRecord, for id: UUID, image: NSImage?) {
        let folder = folder, isNew = image != nil, picture = image?.backingCGImage
        perform(for: id) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if isNew {
                // One that is too large would not be read either.
                guard let picture, Self.isReadable(width: picture.width, height: picture.height),
                      let data = ImageEncoder.encodeWithCGImageDestination(cgImage: picture, type: "public.png", lossyQuality: nil)
                else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: Self.picture(of: id, in: folder), options: .atomic)
            }
            try JSONEncoder().encode(record).write(to: Self.record(of: id, in: folder), options: .atomic)
        }
    }

    func remove(_ id: UUID) {
        let folder = folder
        perform(for: id) { Self.remove(id, in: folder) }
    }

    func removeAll() {
        let folder = folder
        perform(for: nil) { try? FileManager.default.removeItem(at: folder) }
    }

    private func perform(for id: UUID?, _ work: @escaping @Sendable () throws -> Void) {
        pendingWrites += 1
        queue.async {
            let result = autoreleasepool { Result(catching: work) }
            DispatchQueue.main.async {
                self.pendingWrites -= 1
                if case .failure(let error) = result, let id { self.onFailure(id, error) }
                guard self.pendingWrites == 0 else { return }
                let waiters = self.idleWaiters
                self.idleWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
    }

    var hasPendingWrites: Bool { pendingWrites > 0 }

    func waitUntilIdle() async {
        guard hasPendingWrites else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: - Reading

    /// The pins that can come back, the oldest first. Everything else in the
    /// folder is removed.
    func load() async -> [KeptPin] {
        let folder = folder
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.load(from: folder)) }
        }
    }

    nonisolated private static func load(from folder: URL) -> [KeptPin] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let records = files.compactMap { file -> (id: UUID, record: PinRecord)? in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), file.pathExtension == "json",
                  let data = try? Data(contentsOf: file) else { return nil }
            // Whatever is wrong with it, there was a pin.
            return (id, (try? JSONDecoder().decode(PinRecord.self, from: data)) ?? PinRecord())
        }
        let newest = records.sorted { $0.record.createdAt < $1.record.createdAt }.suffix(maximumPins)
        let pins = newest.compactMap { id, record in
            readPicture(at: picture(of: id, in: folder)).map { KeptPin(id: id, record: record, picture: $0) }
        }
        let wanted = Set(pins.flatMap { [picture(of: $0.id, in: folder), record(of: $0.id, in: folder)].map(\.lastPathComponent) })
        for file in files where !wanted.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        return pins
    }

    nonisolated private static func readPicture(at url: URL) -> CGImage? {
        // From memory: the file goes when the pin is closed. ImageIO makes a
        // picture of half a file too, so this looks for the end of the PNG.
        guard let data = try? Data(contentsOf: url), data.suffix(8).prefix(4) == Data("IEND".utf8),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, isReadable(width: width, height: height)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    nonisolated private static func isReadable(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && Double(width) * Double(height) <= Double(SavedCaptureValidation.maximumImagePixels)
    }

    nonisolated private static func picture(of id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(id.uuidString + ".png")
    }

    nonisolated private static func record(of id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(id.uuidString + ".json")
    }

    nonisolated private static func remove(_ id: UUID, in folder: URL) {
        try? FileManager.default.removeItem(at: record(of: id, in: folder))
        try? FileManager.default.removeItem(at: picture(of: id, in: folder))
    }
}
