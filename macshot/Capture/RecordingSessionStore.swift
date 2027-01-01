import Foundation

/// Original takes live outside temporary storage. Saving, closing an editor,
/// launch cleanup, and a failed export must not delete the only recording.
struct RecordingSessionStore: Sendable {
    let directoryURL: URL
    let mediaURL: URL
    private let createdAt: Date
    /// Lasts as long as the take is recorded or finished.
    private let recording: OpenRecording

    #if VIDEO_EDITOR_PROBE
    /// The isolated UI probe points the recording library at its fixtures.
    nonisolated(unsafe) static var probeRoot: URL?
    #endif

    nonisolated static var rootURL: URL {
        #if VIDEO_EDITOR_PROBE
        if let probeRoot { return probeRoot }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("com.sw33tlie.macshot/Recordings", isDirectory: true)
    }

    nonisolated static func owns(_ url: URL, root: URL = Self.rootURL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(
            root.resolvingSymlinksInPath().standardizedFileURL.path + "/")
    }

    nonisolated init(filename: String, root: URL = Self.rootURL) throws {
        directoryURL = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // Configuration can also come from an internal driver. Treat its name
        // as a display name, never as a relative path outside this session.
        let cleaned = FilenameSanitizer.sanitize(filename)
        let name = cleaned.isEmpty ? "Recording" : cleaned
        mediaURL = directoryURL.appendingPathComponent(name + ".mp4")
        createdAt = Date()
        recording = OpenRecording(directoryURL)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        do { try update(status: Status.recording, error: nil) }
        catch {
            try? FileManager.default.removeItem(at: directoryURL)
            throw error
        }
    }

    /// The manifest beside each take.
    nonisolated static let manifestFilename = "session.plist"

    /// Manifest statuses. A take stays at `recording` until the engine
    /// completes it; one still there at launch was cut off by a crash, a
    /// force quit or a power loss.
    nonisolated enum Status {
        static let recording = "recording"
        static let complete = "complete"
        static let interrupted = "interrupted"
        /// The movie exists but never reached the user: macshot quit during
        /// the take, the movie could not be finalized, or the take was
        /// recovered and the user has not answered its notice yet. Every
        /// launch offers it (`RecordingRecovery`) until the user does.
        static let undelivered = "undelivered"

        /// How a take ends. A movie that exists but was not delivered stays
        /// on offer; anything else is complete, or interrupted after a problem.
        static func ending(delivered: Bool, movieExists: Bool, failed: Bool) -> String {
            if movieExists && !delivered { return undelivered }
            return failed ? interrupted : complete
        }
    }

    /// The small, versioned property list remains readable even if a new
    /// version adds fields. Media never depends on successfully decoding it.
    /// Fields that aren't about how the take ended, such as the name the user
    /// gave it, stay as they are.
    nonisolated func update(status: String, error: Error?) throws {
        // Over, also when a full disk doesn't take it.
        defer { if status != Status.recording { recording.end() } }
        // The engine ends a take as interrupted beside its movie only when it
        // hands that movie over with a warning (`Status.ending`): the writer
        // finished it.
        let finishedWithAWarning = status == Status.interrupted
            && FileManager.default.fileExists(atPath: mediaURL.path)
        try Self.changeManifest(in: directoryURL, createsIt: true) { fields in
            fields["version"] = 1
            fields["createdAt"] = createdAt
            fields["filename"] = mediaURL.lastPathComponent
            fields["status"] = status
            fields["error"] = error?.localizedDescription
            fields["process"] = Int(getpid())
            if finishedWithAWarning { fields["playable"] = true }
        }
    }

    /// Records how the take ended and tidies its folder. Pointer data is
    /// written from setup on, but it describes the movie from its first
    /// frame, and so do the moments the user marked. When they and the
    /// manifest are all a take left, no frame was written (no permission, a
    /// stop before the stream delivered anything): they describe nothing and
    /// go, and so does the folder. A folder holding anything else is kept
    /// whole.
    nonisolated func close(status: String, error: Error?) {
        try? update(status: status, error: error)
        let fileManager = FileManager.default
        let describesTheMovie = [CursorTelemetry.filename, RecordingMarkers.filename]
        if let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path),
           Set(names).isSubset(of: describesTheMovie + [Self.manifestFilename]) {
            for name in describesTheMovie {
                try? fileManager.removeItem(at: directoryURL.appendingPathComponent(name))
            }
        }
        removeIfEmpty()
    }

    /// Removes the session folder only while its manifest is all it holds:
    /// setup ended before anything was recorded. A movie in any state, a
    /// camera file, the camera placement track, pointer data or marked
    /// moments keep the folder, even when the movie itself is missing.
    nonisolated func removeIfEmpty() {
        defer { recording.end() }
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path),
              names.allSatisfy({ $0 == Self.manifestFilename }) else { return }
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(Self.manifestFilename))
        // rmdir removes only an empty folder: anything written since the
        // check above stays where it is.
        _ = directoryURL.withUnsafeFileSystemRepresentation { path in path.map { rmdir($0) } }
    }

    // MARK: - Reading and changing a session folder

    /// What a session folder's manifest says, read leniently: missing or
    /// unexpected fields leave the rest usable.
    nonisolated struct Manifest: Equatable, Sendable {
        var status: String
        var filename: String?
        var createdAt: Date?
        /// The name the user gave the take, if any. The files keep theirs.
        var name: String? = nil
        /// Whether the movie is known to open: true once it has, false when
        /// macshot went down while reading it. Nil says nothing either way.
        var isPlayable: Bool? = nil
        /// The process that records it. Only there until it ends.
        var process: pid_t? = nil
        /// When the clean-up moved it to the Trash. It is only read once the
        /// user has put the take back.
        var cleanedUpAt: Date? = nil

        /// The take's movie, if the manifest names a plain file in `directory`.
        func mediaURL(in directory: URL) -> URL? {
            guard let filename, !filename.isEmpty, filename != ".", filename != "..",
                  !filename.contains("/"), !filename.contains("\0") else { return nil }
            return directory.appendingPathComponent(filename, isDirectory: false)
        }

        /// Whether macshot may open the movie on its own, for a thumbnail or
        /// its length. Never while it is being recorded, and never one that
        /// was cut off and hasn't opened since: `RecordingRecovery` marks a
        /// take interrupted before it opens the movie, so that one that takes
        /// the process down is not opened again.
        var mayOpenMovie: Bool {
            if let isPlayable { return isPlayable && status != Status.recording }
            return status == Status.complete || status == Status.undelivered
        }
    }

    nonisolated static func manifest(in directory: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(manifestFilename)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let status = plist["status"] as? String else { return nil }
        return Manifest(status: status, filename: plist["filename"] as? String,
                        createdAt: plist["createdAt"] as? Date,
                        name: (plist["name"] as? String).flatMap(cleanedName),
                        isPlayable: plist["playable"] as? Bool,
                        process: (plist["process"] as? Int).flatMap { pid_t(exactly: $0) },
                        cleanedUpAt: plist["cleanedUpAt"] as? Date)
    }

    /// Rewrites only the status (and an explanatory note, and that the movie
    /// opens) of an existing session's manifest. Every other field, including
    /// ones written by a newer version, is kept as it was.
    nonisolated static func setStatus(_ status: String, note: String?, plays: Bool = false,
                                      in directory: URL) throws {
        try changeManifest(in: directory) { fields in
            fields["status"] = status
            if let note { fields["error"] = note }
            if plays { fields["playable"] = true }
        }
    }

    /// Names the take in `directory`. Nil or an empty name goes back to the
    /// movie's own name.
    nonisolated static func setName(_ name: String?, in directory: URL) throws {
        try changeManifest(in: directory) { $0["name"] = name.flatMap(cleanedName) }
    }

    /// Records whether the take's movie opens (`Manifest.isPlayable`).
    nonisolated static func setPlayable(_ playable: Bool, in directory: URL) throws {
        try changeManifest(in: directory) { $0["playable"] = playable }
    }

    /// Records that the clean-up moves the take to the Trash, or with nil that
    /// it didn't (`Manifest.cleanedUpAt`).
    nonisolated static func setCleanedUp(_ date: Date?, in directory: URL) throws {
        try changeManifest(in: directory) { $0["cleanedUpAt"] = date }
    }

    /// The movie of a take opened: macshot may read it on its own from now on.
    nonisolated static func noteMovieOpened(_ movie: URL, root: URL = Self.rootURL) {
        let folder = movie.deletingLastPathComponent()
        guard owns(movie, root: root), let manifest = manifest(in: folder), !manifest.mayOpenMovie,
              manifest.filename == movie.lastPathComponent, !isBeingRecorded(folder) else { return }
        try? changeManifest(in: folder) { fields in
            // Its end was never written down. The user has seen it now, so no
            // launch has to offer it.
            if fields["status"] as? String == Status.recording { fields["status"] = Status.interrupted }
            fields["playable"] = true
        }
    }

    /// What a take is called: the name the user gave it, else its movie's.
    /// Any other video is called what its file is.
    nonisolated static func displayName(forMovie movie: URL, root: URL = Self.rootURL) -> String {
        givenName(forMovie: movie, root: root) ?? movie.deletingPathExtension().lastPathComponent
    }

    /// The same as the name of a file made from the video, without an
    /// extension.
    nonisolated static func suggestedFileName(forMovie movie: URL, root: URL = Self.rootURL) -> String {
        let name = givenName(forMovie: movie, root: root).map { FilenameSanitizer.sanitize($0) } ?? ""
        return name.isEmpty ? movie.deletingPathExtension().lastPathComponent : name
    }

    private nonisolated static func givenName(forMovie movie: URL, root: URL) -> String? {
        owns(movie, root: root) ? manifest(in: movie.deletingLastPathComponent())?.name : nil
    }

    /// One line without control characters, nil when nothing is left.
    private nonisolated static func cleanedName(_ name: String) -> String? {
        let scalars = name.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || scalar.value == 0x2028 || scalar.value == 0x2029
                ? " " : scalar
        }
        let line = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(maximumNameLength))
    }

    nonisolated static let maximumNameLength = 200

    private nonisolated static let manifestLock = NSLock()

    /// Every change to a manifest reads it, sets its own fields and writes it
    /// back, one change at a time. The engine ends a take on its own queue
    /// while the user may be naming one, and neither may lose what the other
    /// wrote. A manifest that can't be read is replaced only by the take that
    /// owns it (`createsIt`).
    private nonisolated static func changeManifest(in directory: URL, createsIt: Bool = false,
                                                   _ change: (inout [String: Any]) -> Void) throws {
        manifestLock.lock()
        defer { manifestLock.unlock() }
        let url = directory.appendingPathComponent(manifestFilename)
        var fields: [String: Any]
        do {
            guard let read = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
                as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
            fields = read
        } catch {
            guard createsIt else { throw error }
            fields = [:]
        }
        change(&fields)
        if fields["status"] as? String != Status.recording { fields["process"] = nil }
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }
}
