import Foundation

/// A take in the recordings folder, as the Recordings window lists it. This is
/// what its folder says by itself: the movie isn't opened for it.
nonisolated struct RecordedTake: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// macshot may open the movie on its own, for a picture or its length.
        case ready
        /// It is being recorded right now.
        case recording
        /// It was cut off, or macshot went down while it read the movie. Only
        /// the user opens it.
        case doubtful
        /// Its folder holds no movie.
        case withoutMovie
        /// Its folder couldn't be read.
        case unreadable
    }

    /// What its pointer data is good for.
    enum Pointer: Equatable, Sendable {
        case none
        /// The pointer is part of the picture. Zooms can still follow it.
        case inPicture
        /// Studio draws the pointer, so its look can be changed.
        case editable
    }

    /// Which file a picture was made of. A changed one needs a new picture.
    struct FileVersion: Hashable, Sendable {
        let path: String
        let byteCount: Int64
        let modified: Date
    }

    /// The name of its folder.
    let id: String
    let folder: URL
    var state = State.unreadable
    /// How it ended (`RecordingSessionStore.Status`), nil when its manifest
    /// doesn't say.
    var status: String?
    /// The movie that was recorded.
    var movie: URL?
    /// The one Studio opens: a merged copy that was edited, else `movie`.
    var movieToOpen: URL?
    var version: FileVersion?
    /// The name the user gave it, or its movie's. Empty when it has neither.
    var name = ""
    /// Whether the user named it.
    var isNamed = false
    var createdAt: Date?
    /// Everything in its folder.
    var byteCount: Int64 = 0
    /// Whether Studio saved edits for it, and when it last did.
    var hasEdits = false
    var editedAt: Date?
    var hasWebcam = false
    var pointer = Pointer.none
    var hasMarkers = false

    /// What the user has to open. A take without a movie has nothing to play.
    var canOpen: Bool { movieToOpen != nil && state != .recording }
}

/// Reads the recordings folder. Call it off the main thread.
nonisolated enum RecordingLibraryScan {
    /// Every take, newest first. Throws when the folder is there but can't be
    /// read; without one there are no takes yet.
    ///
    /// - Parameter launch: When this macshot started. A take from before that
    ///   can't be running any more, whatever its manifest says.
    static func takes(in root: URL = RecordingSessionStore.rootURL, launchedAt launch: Date) throws -> [RecordedTake] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        return names.map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { RecordingTrash.isTake($0, root: root) && isFolder($0) }
            .map { take(in: $0, launchedAt: launch) }
            .sorted {
                let first = $0.createdAt ?? .distantPast, second = $1.createdAt ?? .distantPast
                return first == second ? $0.id < $1.id : first > second
            }
    }

    static func take(in folder: URL, launchedAt launch: Date) -> RecordedTake {
        var take = RecordedTake(id: folder.lastPathComponent, folder: folder)
        let manifest = RecordingSessionStore.manifest(in: folder)
        take.status = manifest?.status
        take.name = manifest?.name ?? manifest?.filename.map(nameWithoutExtension) ?? ""
        take.isNamed = manifest?.name != nil
        take.createdAt = manifest?.createdAt
            ?? (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date
        guard let files = try? files(in: folder) else { return take }

        // The movie the manifest names, else the largest one there: the user
        // may have renamed it, or the manifest is gone.
        let movies = files.filter { ["mp4", "mov", "m4v"].contains($0.url.pathExtension.lowercased()) && $0.name != VideoCameraRecorder.filename }
        let recorded = movies.first { $0.name == manifest?.filename }
        let movie = recorded ?? movies.max { $0.byteCount < $1.byteCount }
        take.movie = movie?.url
        take.version = movie.map { .init(path: $0.url.path, byteCount: $0.byteCount, modified: $0.modified) }
        if take.name.isEmpty, let movie { take.name = nameWithoutExtension(movie.name) }

        let projects = files.filter { $0.name.hasSuffix(projectSuffix) }.sorted { $0.modified > $1.modified }
        take.hasEdits = !projects.isEmpty
        take.editedAt = projects.first?.modified
        // Merging a take's audio leaves a second movie beside the first, and
        // that may be the one that was edited.
        take.movieToOpen = projects.lazy.compactMap { project in
            movies.first { nameWithoutExtension($0.name) + projectSuffix == project.name }
        }.first?.url ?? take.movie

        take.hasWebcam = files.contains { $0.name == VideoCameraRecorder.filename && $0.byteCount > 0 }
        take.hasMarkers = files.contains { $0.name == RecordingMarkers.filename }
        if files.contains(where: { $0.name == CursorTelemetry.filename }),
           let header = CursorTelemetry.header(ofFileAt: folder.appendingPathComponent(CursorTelemetry.filename)) {
            let hidden = header.parts?.contains { $0.cursorHiddenInVideo } ?? header.cursorHiddenInVideo
            take.pointer = hidden ? .editable : .inPicture
        }
        take.byteCount = files.reduce(0) { $0 + $1.byteCount } + bytesInSubfolders(of: folder, beside: files)

        if take.status == RecordingSessionStore.Status.recording, let started = manifest?.createdAt,
           // Manifests store whole seconds.
           started.timeIntervalSince1970 >= launch.timeIntervalSince1970.rounded(.down) {
            take.state = .recording
        } else if movie == nil {
            take.state = .withoutMovie
        } else {
            take.state = recorded != nil && manifest?.mayOpenMovie == true ? .ready : .doubtful
        }
        return take
    }

    private static let projectSuffix = ".project.json"

    private struct File {
        let url: URL
        let byteCount: Int64
        let modified: Date
        var name: String { url.lastPathComponent }
    }

    private static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    private static func files(in folder: URL) throws -> [File] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
            let url = folder.appendingPathComponent(name, isDirectory: false)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            return File(url: url, byteCount: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                        modified: attributes[.modificationDate] as? Date ?? .distantPast)
        }
    }

    /// Studio's working copy of the movie shares its space on the disk with
    /// it, so it doesn't count. A backup of what Save replaced does.
    private static func bytesInSubfolders(of folder: URL, beside files: [File]) -> Int64 {
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return 0 }
        var total: Int64 = 0
        for case let path as String in paths where path.contains("/") {
            guard let attributes = paths.fileAttributes, attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.int64Value else { continue }
            let name = (path as NSString).lastPathComponent
            if path.hasPrefix(VideoSourceSnapshot.takeFolderName + "/"), files.contains(where: { $0.name == name && $0.byteCount == size }) { continue }
            total += size
        }
        return total
    }

    private static func nameWithoutExtension(_ filename: String) -> String { (filename as NSString).deletingPathExtension }
}
