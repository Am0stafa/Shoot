import Foundation

/// Original takes live outside temporary storage. Saving, closing an editor,
/// launch cleanup, and a failed export must not delete the only recording.
struct RecordingSessionStore: Sendable {
    let directoryURL: URL
    let mediaURL: URL
    private let createdAt: Date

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
    nonisolated func update(status: String, error: Error?) throws {
        var metadata: [String: Any] = ["version": 1, "createdAt": createdAt,
            "filename": mediaURL.lastPathComponent, "status": status]
        if let error = error { metadata["error"] = error.localizedDescription }
        let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try data.write(to: directoryURL.appendingPathComponent(Self.manifestFilename), options: .atomic)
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
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path),
              names.allSatisfy({ $0 == Self.manifestFilename }) else { return }
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(Self.manifestFilename))
        // rmdir removes only an empty folder: anything written since the
        // check above stays where it is.
        _ = directoryURL.withUnsafeFileSystemRepresentation { path in path.map { rmdir($0) } }
    }

    // MARK: - Reading a session folder

    /// What a session folder's manifest says, read leniently: missing or
    /// unexpected fields leave the rest usable.
    nonisolated struct Manifest: Equatable, Sendable {
        var status: String
        var filename: String?
        var createdAt: Date?

        /// The take's movie, if the manifest names a plain file in `directory`.
        func mediaURL(in directory: URL) -> URL? {
            guard let filename, !filename.isEmpty, filename != ".", filename != "..",
                  !filename.contains("/"), !filename.contains("\0") else { return nil }
            return directory.appendingPathComponent(filename, isDirectory: false)
        }
    }

    nonisolated static func manifest(in directory: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(manifestFilename)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let status = plist["status"] as? String else { return nil }
        return Manifest(status: status, filename: plist["filename"] as? String,
                        createdAt: plist["createdAt"] as? Date)
    }

    /// Rewrites only the status (and an explanatory note) of an existing
    /// session's manifest. Every other field, including ones written by a
    /// newer version, is kept as it was.
    nonisolated static func setStatus(_ status: String, note: String?, in directory: URL) throws {
        let url = directory.appendingPathComponent(manifestFilename)
        let data = try Data(contentsOf: url)
        guard var plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        plist["status"] = status
        if let note { plist["error"] = note }
        let updated = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try updated.write(to: url, options: .atomic)
    }
}
