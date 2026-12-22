import AppKit

/// Which takes' movies macshot is reading on its own at this moment, kept on
/// disk. A damaged movie can take the whole process down with it. The next
/// launch then finds the take here, and macshot doesn't open that movie on its
/// own again (`Manifest.mayOpenMovie`); the user still can.
nonisolated final class TakeReadingJournal: @unchecked Sendable {
    static let shared = TakeReadingJournal()

    /// Beside the recordings folder, not in it: the list of recordings is
    /// watched for changes.
    static var defaultURL: URL {
        RecordingSessionStore.rootURL.deletingLastPathComponent().appendingPathComponent("recordings-being-read.plist")
    }

    /// Settles what an earlier launch left behind, once. Whoever reads the list of
    /// takes comes here first: it decides which movies macshot may open.
    static func settle(in root: URL) {
        // Folders made by a test have no journal of their own.
        if root == RecordingSessionStore.rootURL { _ = shared }
    }

    private let url: URL
    private let lock = NSLock()
    private var reading: [String: Int] = [:]
    private var isClosed = false
    private let notifications: NotificationCenter
    private var observer: NSObjectProtocol?

    /// Settles what an earlier launch left behind.
    init(url: URL = TakeReadingJournal.defaultURL, root: URL = RecordingSessionStore.rootURL, notifications: NotificationCenter = .default) {
        self.notifications = notifications
        self.url = url
        if let data = try? Data(contentsOf: url),
           let names = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] {
            for name in names {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                if RecordingTrash.isTake(folder, root: root) { try? RecordingSessionStore.setPlayable(false, in: folder) }
            }
        }
        try? FileManager.default.removeItem(at: url)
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
