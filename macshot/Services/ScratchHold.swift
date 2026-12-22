import Cocoa

/// Keeps the cleanup away from a scratch file for as long as this object lives.
/// The cleanup goes by age, and some files are needed for longer than any
/// limit: on the clipboard over a weekend, or behind a save panel that waits.
nonisolated final class ScratchHold: @unchecked Sendable {

    private static let lock = NSLock()
    /// How many holds each folder has. Every scratch file has a folder of its
    /// own, or lies there by itself, with a UUID in its name.
    nonisolated(unsafe) private static var holds: [String: Int] = [:]

    static func isHeld(_ folder: String) -> Bool { lock.withLock { holds[folder] != nil } }
    static func count(of folder: String) -> Int { lock.withLock { holds[folder] ?? 0 } }

    let folder: URL

    init(folder: URL) {
        self.folder = folder
        Self.lock.withLock { Self.holds[folder.lastPathComponent, default: 0] += 1 }
    }

    convenience init(_ file: URL) { self.init(folder: file.deletingLastPathComponent()) }

    deinit {
        // Something may still be reading what was needed until now: the app it
        // was pasted into, for example. Its age counts from here. A file that
        // isn't scratch, like a recording, is in a folder we don't touch.
        if folder.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        }
        Self.lock.withLock {
            let left = Self.holds[folder.lastPathComponent, default: 1] - 1
            Self.holds[folder.lastPathComponent] = left > 0 ? left : nil
        }
    }
}

/// The file that a copied video or GIF is pasted from.
enum ClipboardFile {

    private static var kept: (hold: ScratchHold, pasteboard: NSPasteboard, generation: Int)?

    /// For a file that was just written to `pasteboard`.
    static func keep(_ file: URL, on pasteboard: NSPasteboard = .general) {
        kept = (ScratchHold(file), pasteboard, pasteboard.changeCount)
    }

    /// Lets go of the file once something else was copied. This looks at how
    /// often the clipboard changed, never at what is on it.
    static func releaseIfReplaced() {
        guard let kept, kept.pasteboard.changeCount != kept.generation else { return }
        self.kept = nil
    }

    /// Whether the clipboard still leads to a file in `folder`.
    static func isIn(_ folder: URL) -> Bool {
        releaseIfReplaced()
        return kept?.hold.folder.lastPathComponent == folder.lastPathComponent
    }
}
