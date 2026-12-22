import AppKit

/// Joins takes as a job of its own: it shows its progress, holds up Quit like
/// an export, and goes on when the Recordings window is closed.
@MainActor
enum TakeJoinJob {
    /// - Parameter finished: Gets the new take's folder.
    /// - Returns: The job, for its progress.
    @discardableResult
    static func start(_ takes: [RecordedTake], root: URL = RecordingSessionStore.rootURL,
                      finished: @escaping (Result<URL, Error>) -> Void) -> MediaExportCoordinator.Job? {
        guard let first = takes.first else { return nil }
        let folders = takes.map(\.folder), filename = name(for: first)
        // They can't be moved to the Trash meanwhile.
        let holds = folders.map(ScratchHold.init(folder:))
        var joined: URL?
        return MediaExportCoordinator.shared.start(title: filename, status: L("Joining recordings..."),
            operation: { cancellation, progress in
                joined = try await TakeJoiner.join(folders, filename: filename, root: root, cancellation: cancellation, progress: progress)
            }, completion: { result in
                withExtendedLifetime(holds) {}
                finished(result.flatMap { joined.map(Result.success) ?? .failure(TakeJoiner.JoinError.incomplete) })
            })
    }

    /// The new take's file is named after the first of them.
    static func name(for first: RecordedTake) -> String {
        String(format: L("%@ (joined)"), RecordingTexts.name(of: first))
    }

    /// What went wrong, in words, with the takes' names.
    static func message(for error: Error, joining takes: [RecordedTake]) -> String {
        switch error as? TakeJoiner.JoinError {
        case .unreadable(let folder):
            let name = takes.first { $0.folder.lastPathComponent == folder.lastPathComponent }.map(RecordingTexts.name(of:)) ?? folder.lastPathComponent
            return String(format: L("The recordings were not joined: \"%@\" can't be read. Nothing was changed."), name)
        case .noSpace(let bytes):
            return String(format: L("The recordings were not joined: that needs %@ of free space on the disk. Nothing was changed."), RecordingTexts.bytes(bytes))
        case .tooManyTakes:
            return L("The recordings were not joined: there are too many of them. Nothing was changed.")
        case .incomplete:
            return L("The recordings were not joined: the result was not complete. Nothing was changed.")
        case nil:
            return String(format: L("The recordings were not joined: %@ Nothing was changed."), error.localizedDescription)
        }
    }
}
