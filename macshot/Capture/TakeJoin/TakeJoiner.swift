import AVFoundation
import Foundation

/// All that a take brings into a joined one. It reads the take's files, so
/// make it on a worker queue.
nonisolated struct TakeJoinSource: @unchecked Sendable {
    let folder: URL
    let clip: TakeJoinClip
    let camera: TakeJoinCameraClip?
    let recording: CursorRecording?
    let placement: CameraPlacementTrack?
    let markers: RecordingMarkers?

    init(folder: URL) throws {
        guard let movie = RecordingSessionStore.manifest(in: folder)?.mediaURL(in: folder) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: folder])
        }
        self.folder = folder
        clip = try TakeJoinClip(movie: movie)
        camera = TakeJoinCameraClip(besideMovie: movie, duration: clip.duration)
        recording = CursorRecording.load(url: folder.appendingPathComponent(CursorTelemetry.filename))
        // It says where the webcam was, so it is of no use without one.
        placement = camera == nil ? nil : CameraPlacementTrack.load(url: folder.appendingPathComponent(CameraPlacementTrack.filename))
        markers = RecordingMarkers.load(forMovie: movie)
    }
}

/// Makes one take out of several, one after the other. The new take is an
/// ordinary one with a folder of its own, so Studio opens it as one recording
/// with its pointer, clicks, keys, webcam and marked moments. The takes it is
/// made from are only read.
enum TakeJoiner {
    enum JoinError: Error, Equatable {
        /// The take in this folder couldn't be read.
        case unreadable(URL)
        /// Bytes that would have to be free.
        case noSpace(Int64)
        /// The pointer data has no room to describe them all.
        case tooManyTakes
        /// What was written isn't what the takes add up to.
        case incomplete
    }

    /// Left free on the disk, whatever the join needs.
    nonisolated static let reserve: Int64 = 512 * 1024 * 1024

    /// Builds the take in a scratch folder and moves it into the library as a
    /// whole when it is done. Until then nothing is there, and after a failure
    /// or Cancel nothing is left.
    /// - Parameter scratchRoot: Where it is built, nil for macshot's own
    ///   scratch folder, which every process of this user shares.
    /// - Returns: The new take's folder.
    static func join(_ folders: [URL], filename: String, root: URL = RecordingSessionStore.rootURL, scratchRoot: URL? = nil,
                     cancellation: MediaExportCancellation = MediaExportCancellation(),
                     freeBytes: @escaping @Sendable (URL) -> Int64? = { TakeJoiner.freeBytes(at: $0) },
                     progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let sources = try await MediaExportIO.perform {
            try folders.map { folder -> TakeJoinSource in
                try cancellation.check()
                do { return try TakeJoinSource(folder: folder) } catch { throw JoinError.unreadable(folder) }
            }
        }
        try cancellation.check()
        let clips = sources.map(\.clip), cameras = sources.map(\.camera)
        let clock = TakeJoinClock(clips.map(\.duration))
        let encoding = TakeJoinMovie.encoding(for: clips)
        let needed = bytesNeeded(movies: clips.map(\.byteCount), cameras: cameras.compactMap { $0?.byteCount },
                                 encodedAt: encoding?.bitRate, duration: clock.duration.seconds)
        if let free = try await MediaExportIO.perform({ freeBytes(root) }), free < needed { throw JoinError.noSpace(needed) }

        let scratch = (scratchRoot ?? TmpScratchDirectory.url).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let hold = ScratchHold(folder: scratch)
        let result: Result<URL, Error>
        do {
            result = .success(try await build(sources, on: clock, encoding: encoding, filename: filename, in: scratch, root: root,
                                              cancellation: cancellation, progress: progress))
        } catch { result = .failure(error) }
        try? await MediaExportIO.perform { try FileManager.default.removeItem(at: scratch) }
        withExtendedLifetime(hold) {}
        return try result.get()
    }

    private static func build(_ sources: [TakeJoinSource], on clock: TakeJoinClock, encoding: TakeJoinMovie.Encoding?,
                              filename: String, in scratch: URL, root: URL, cancellation: MediaExportCancellation,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let clips = sources.map(\.clip), cameras = sources.map(\.camera)
        let store = try await MediaExportIO.perform {
            let store = try RecordingSessionStore(filename: filename, root: scratch)
            // First, since it is done at once and can find too many takes.
            try writeData(of: sources, on: clock, canvas: TakeJoinMovie.canvas(of: clips), to: store.directoryURL)
            return store
        }
        let hasWebcam = cameras.contains { $0 != nil }
        let share = hasWebcam ? 0.85 : 1
        try await TakeJoinMovie.write(clips, on: clock, encoding: encoding, to: store.mediaURL) { progress($0 * share) }
        try cancellation.check()
        if hasWebcam {
            try await TakeJoinCamera.write(cameras, on: clock, to: store.directoryURL.appendingPathComponent(VideoCameraRecorder.filename), scratch: scratch) {
                progress(share + $0 * (1 - share))
            }
        }
        return try await MediaExportIO.perform {
            guard let joined = try? TakeJoinClip(movie: store.mediaURL),
                  abs((joined.duration - clock.duration).seconds) < CursorRecording.cutTolerance else { throw JoinError.incomplete }
            try store.update(status: RecordingSessionStore.Status.complete, error: nil)
            try flush(store.directoryURL)
            let destination = root.appendingPathComponent(store.directoryURL.lastPathComponent, isDirectory: true)
            try cancellation.beginPublication()
            guard rename(store.directoryURL.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return destination
        }
    }

    /// What Studio reads beside the movie, on the joined clock.
    private nonisolated static func writeData(of sources: [TakeJoinSource], on clock: TakeJoinClock, canvas: CGSize, to folder: URL) throws {
        let takes = zip(sources, clock.parts).map { (source: $0, part: $1, fit: TakeFit($0.clip.size, in: canvas)) }
        if let data = try TakeJoinTelemetry.file(joining: takes.map { .init(recording: $0.source.recording, part: $0.part, fit: $0.fit) },
                                                 pixelSize: canvas, createdAt: Date()) {
            try data.write(to: folder.appendingPathComponent(CursorTelemetry.filename))
        }
        if let data = TakeJoinPlacement.join(takes.map {
            .init(track: $0.source.placement, size: $0.source.clip.size, part: $0.part, fit: $0.fit)
        })?.encoded() {
            try data.write(to: folder.appendingPathComponent(CameraPlacementTrack.filename))
        }
        if let markers = RecordingMarkers.join(takes.map { ($0.source.markers, $0.part) }) {
            try JSONEncoder().encode(markers).write(to: folder.appendingPathComponent(RecordingMarkers.filename))
        }
    }

    /// A full disk can report itself only now, and by then the take must not
    /// be in the library yet.
    private nonisolated static func flush(_ folder: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let file = try FileHandle(forUpdating: folder.appendingPathComponent(name))
            defer { try? file.close() }
            try file.synchronize()
        }
    }

    // MARK: Space

    /// Everything counts twice: to put the movie's index first, AVFoundation
    /// writes it again at the end, and the webcams go through files of their
    /// own. A movie that is drawn anew comes out about as large as the takes
    /// are, and never larger than the encoder is asked for.
    nonisolated static func bytesNeeded(movies: [Int64], cameras: [Int64], encodedAt bitRate: Int?, duration: Double) -> Int64 {
        let copied = movies.reduce(0, +)
        let movie = bitRate.map { min(3 * copied, Int64(Double($0 + 384_000) / 8 * max(0, duration))) } ?? copied
        return 2 * (movie + cameras.reduce(0, +)) + reserve
    }

    nonisolated static func freeBytes(at folder: URL) -> Int64? {
        // A URL remembers what it was asked before.
        let folder = URL(fileURLWithPath: folder.path, isDirectory: true)
        return try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
}
