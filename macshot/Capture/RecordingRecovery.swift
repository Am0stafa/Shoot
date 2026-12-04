import AVFoundation

/// Finds takes that a crash, a force quit or a power loss cut short.
///
/// Such a take keeps its session folder, with `session.plist` still at
/// "recording": only the engine's completion ever changes that status, and
/// nothing read it, so the take sat unnoticed in the library. No take of this
/// process can be running when it launches, so a session still "recording"
/// that was created before launch is stale. `scan` marks each one
/// "interrupted", so it is offered once, and returns those whose movie still
/// plays: a fragmented MP4 keeps every fragment completed before the cut.
/// Nothing is moved or deleted (recording originals are durable).
nonisolated enum RecordingRecovery {
    struct Take: Equatable, Sendable {
        let directoryURL: URL
        let mediaURL: URL
        /// When the take started.
        let createdAt: Date
        /// Seconds of the movie that still play.
        let duration: Double
    }

    /// Stored in the manifest of a take the scan marks interrupted.
    static let interruptionNote = "macshot quit before this recording finished."

    /// Call off the main thread: it reads every session's manifest and opens
    /// the movie of each stale one. Newest first.
    ///
    /// - Parameter cutoff: Only sessions created before this are considered,
    ///   so a take this process has started in the meantime is never touched.
    static func scan(root: URL = RecordingSessionStore.rootURL, createdBefore cutoff: Date) async -> [Take] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        // Manifests store whole seconds: a take started in the launch's own
        // second reads as earlier than the launch and must not count as stale.
        let threshold = Date(timeIntervalSince1970: cutoff.timeIntervalSince1970.rounded(.down))
        var takes: [Take] = []
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            guard let values = try? folder.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let manifest = RecordingSessionStore.manifest(in: folder),
                  manifest.status == RecordingSessionStore.Status.recording,
                  let createdAt = manifest.createdAt ?? values.creationDate,
                  createdAt < threshold else { continue }
            // Marked before the movie is opened, so a take that turns out not
            // to play isn't examined again at every launch.
            try? RecordingSessionStore.setStatus(RecordingSessionStore.Status.interrupted,
                                                 note: interruptionNote, in: folder)
            guard let mediaURL = manifest.mediaURL(in: folder), isRegularFile(mediaURL),
                  let duration = await playableDuration(of: mediaURL) else { continue }
            takes.append(Take(directoryURL: folder, mediaURL: mediaURL, createdAt: createdAt, duration: duration))
        }
        return takes.sorted { $0.createdAt > $1.createdAt }
    }

    /// The length of a movie with at least one video track, or nil when it
    /// has no readable video.
    static func playableDuration(of url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { return nil }
        return duration.seconds
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}
