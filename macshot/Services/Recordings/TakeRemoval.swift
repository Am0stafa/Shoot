import Foundation

/// Why a take has to stay where it is for now.
nonisolated enum TakeUse: Equatable, Sendable {
    /// Its recording hasn't ended.
    case recording
    /// It is open in Studio, or Studio is still opening it.
    case openInStudio
    /// An export or upload that outlived its editor still reads it.
    case exporting
    /// It is being copied, converted or joined, or its sound is being merged.
    case copying
}

/// Moves takes from the recordings folder to the Trash, for the Recordings
/// window and for the optional clean-up. Nothing here deletes.
@MainActor
enum TakeRemoval {
    typealias Trash = (URL) throws -> URL?

    /// Why the take in `folder` can't go to the Trash now, nil when it can.
    static func use(of folder: URL) -> TakeUse? {
        // Asked of the disk, not of a list that may be a moment old.
        if RecordingSessionStore.manifest(in: folder)?.status == RecordingSessionStore.Status.recording { return .recording }
        if !VideoEditorWindowController.editors(ofTakeIn: folder).isEmpty { return .openInStudio }
        if isBeingRead(folder) { return .exporting }
        return ScratchHold.count(of: folder.lastPathComponent) > (ClipboardFile.isIn(folder) ? 1 : 0) ? .copying : nil
    }

    /// Moves the take to the Trash, or throws `InUse`. The check and the move
    /// are one step on the main thread, where editors are opened too.
    static func moveToTrash(_ folder: URL, root: URL = RecordingSessionStore.rootURL, trash: Trash? = nil) throws {
        if let use = use(of: folder) { throw InUse(use: use) }
        _ = try trash.map { try RecordingTrash.moveTake(at: folder, root: root, trash: $0) } ?? RecordingTrash.moveTake(at: folder, root: root)
        RecoveredRecordingsNotice.withdraw(folder)
    }

    struct InUse: Error, Equatable { let use: TakeUse }

    /// Studio reads a copy in the take's own folder and holds a lock on it,
    /// and so does every export made from it, for as long as it runs.
    private static func isBeingRead(_ folder: URL) -> Bool {
        let copies = folder.appendingPathComponent(VideoSourceSnapshot.takeFolderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? []
        return names.contains { VideoSourceSnapshot.isBeingRead(copies.appendingPathComponent($0, isDirectory: true)) }
    }
}
