import AppKit

/// Which takes' movies macshot is reading on its own at this moment, kept on
/// disk. A damaged movie can take the whole process down with it. The next
/// launch then finds the take here, and macshot doesn't open that movie on its
/// own again (`Manifest.mayOpenMovie`); the user still can.
///
/// Every process has a list of its own, named after it, so nobody changes or
/// removes another's: when macshot restarts, two of them run for a while. A
/// list says something about its movies only once its process is gone.
nonisolated final class TakeReadingJournal: @unchecked Sendable {
    static let shared = TakeReadingJournal()

    /// "recordings-being-read-<process>.plist", an array of folder names. The
    /// first versions had one list for all, without the process.
    private static let prefix = "recordings-being-read", suffix = ".plist"

    /// Settles what processes that are gone left behind. Whoever reads the list
    /// of takes comes here first: it decides which movies macshot may open.
    static func settle(in root: URL) {
        // Folders made by a test have no journal of their own.
        if root == RecordingSessionStore.rootURL { shared.settle() }
    }

    private let folder: URL
    private let root: URL
    private let copies: RunningCopies
    /// This process's own list.
    private let url: URL
    private let lock = NSLock()
    private var reading: [String: Int] = [:]
    private var isClosed = false
    private let notifications: NotificationCenter
    private var observer: NSObjectProtocol?

    /// - Parameter folder: Where the lists are, nil for the place beside the
    ///   recordings folder. Not in it: the list of recordings is watched for
    ///   changes.
    init(folder: URL? = nil, root: URL = RecordingSessionStore.rootURL, process: pid_t = getpid(), copies: RunningCopies = .system,
         notifications: NotificationCenter = .default) {
        self.folder = folder ?? root.deletingLastPathComponent()
        self.root = root
        self.copies = copies
        self.notifications = notifications
        url = self.folder.appendingPathComponent("\(Self.prefix)-\(process)\(Self.suffix)")
        // Nothing was read yet: a list with this id is from an earlier process.
        settle(includingOwn: true)
        // Quitting in the middle of a movie says nothing about it.
        observer = notifications.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.close()
        }
    }

    deinit { observer.map(notifications.removeObserver(_:)) }

    /// Runs `body`, which opens the movie of the take in `folder`. Without a
    /// note on disk the movie isn't opened.
    func noting<Result>(_ folder: URL, _ body: () throws -> Result) throws -> Result {
        try change { $0[folder.lastPathComponent, default: 0] += 1 }
        defer {
            try? change {
                let left = $0[folder.lastPathComponent, default: 1] - 1
                $0[folder.lastPathComponent] = left > 0 ? left : nil
            }
        }
        return try body()
    }

    func close() {
        lock.withLock {
            isClosed = true
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// A copy that was still running at launch may have gone down since.
    func settle() { settle(includingOwn: false) }

    private func settle(includingOwn: Bool) {
        lock.withLock {
            let lists = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
                $0.hasPrefix(Self.prefix) && $0.hasSuffix(Self.suffix) && (includingOwn || $0 != url.lastPathComponent)
            }
            guard !lists.isEmpty else { return }
            let running = copies.others()
            for name in lists {
                let process = pid_t(name.dropFirst(Self.prefix.count + 1).dropLast(Self.suffix.count))
                // Without a process any copy that runs may be the one.
                let isStillRead = process.map { running.contains($0) } ?? !running.isEmpty
                if !isStillRead { distrustMovies(on: folder.appendingPathComponent(name)) }
            }
        }
    }

    private func distrustMovies(on list: URL) {
        let names = (try? Data(contentsOf: list)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String] } ?? []
        let takes = names.map { root.appendingPathComponent($0, isDirectory: true) }.filter { RecordingTrash.isTake($0, root: root) }
        for take in takes { try? RecordingSessionStore.setPlayable(false, in: take) }
        // A full disk doesn't take that. The list stays until it does.
        guard !takes.contains(where: { RecordingSessionStore.manifest(in: $0)?.mayOpenMovie == true }) else { return }
        try? FileManager.default.removeItem(at: list)
    }

    private func change(_ change: (inout [String: Int]) -> Void) throws {
        try lock.withLock {
            guard !isClosed else { throw CancellationError() }
            var changed = reading
            change(&changed)
            if changed.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else if Set(changed.keys) != Set(reading.keys) {
                try PropertyListSerialization.data(fromPropertyList: changed.keys.sorted(), format: .xml, options: 0).write(to: url, options: .atomic)
            }
            reading = changed
        }
    }
}
