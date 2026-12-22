import Foundation

/// A take this process is recording or still finishing. Its manifest alone
/// can't tell: a full disk may not have taken the last change to it.
nonisolated final class OpenRecording: Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var names: Set<String> = []

    /// The name of the take's folder.
    private let name: String

    init(_ folder: URL) {
        name = folder.lastPathComponent
        _ = Self.lock.withLock { Self.names.insert(name) }
    }

    static func contains(_ folder: URL) -> Bool { lock.withLock { names.contains(folder.lastPathComponent) } }

    /// The take is over, whatever became of it.
    func end() {
        guard Self.lock.withLock({ Self.names.remove(name) }) != nil else { return }
        NotificationCenter.default.post(name: RecordingSessionStore.recordingDidEnd, object: nil)
    }

    /// Nobody is left to finish it.
    deinit { end() }
}

extension RecordingSessionStore {
    /// A take of this process is over. Posted on the thread that ended it.
    nonisolated static let recordingDidEnd = Notification.Name("macshot.recordingDidEnd")

    /// Whether the take in `folder` is being recorded or finished at this
    /// moment, here or by another copy of macshot: the one that "Restart
    /// macshot" replaces ends its take while the next one already runs.
    nonisolated static func isBeingRecorded(_ folder: URL, copies: RunningCopies = .system) -> Bool {
        if OpenRecording.contains(folder) { return true }
        guard let manifest = manifest(in: folder), manifest.status == Status.recording else { return false }
        // Earlier versions didn't write down who records it.
        guard let process = manifest.process else { return !copies.others().isEmpty }
        return copies.isRunning(process)
    }
}
