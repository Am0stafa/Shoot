import AVFoundation

/// What only a take's movie can tell.
nonisolated struct TakeFacts: @unchecked Sendable {
    let duration: Double
    /// In pixels, upright.
    let size: CGSize
    let picture: CGImage?

    /// The largest picture a card shows, in pixels: twice its size in points.
    static let pictureSize = CGSize(width: 400, height: 260)

    /// Opens the movie. Call it off the main thread, and only for a take whose
    /// movie macshot may open on its own.
    static func read(_ movie: URL) throws -> TakeFacts {
        let asset = AVURLAsset(url: movie)
        guard let track = asset.tracks(withMediaType: .video).first,
              let layout = VideoRenderGeometry.layout(sourceSize: track.naturalSize, preferredTransform: track.preferredTransform),
              asset.duration.isNumeric, asset.duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
        let duration = asset.duration.seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = pictureSize
        // A little into it: the very first frame rarely shows what it is about.
        let moment = CMTime(seconds: min(duration * 0.2, 5), preferredTimescale: 600)
        let tolerance = CMTime(seconds: min(duration * 0.2, 5), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return TakeFacts(duration: duration, size: layout.uprightSize, picture: try? generator.copyCGImage(at: moment, actualTime: nil))
    }
}

/// Reads the facts of the takes on screen: a few at a time, the ones asked for
/// last first, since that is where the user has scrolled to. Pictures are kept
/// for the takes seen last; the numbers are small and stay.
@MainActor
final class TakeFactsLoader {
    typealias Read = @Sendable (RecordedTake) throws -> TakeFacts

    /// The movie wasn't opened, so nothing is known about it. Any other error
    /// is what became of opening it.
    nonisolated struct NotOpened: Error {}

    private struct Request {
        let id: UUID
        let take: RecordedTake
        let version: RecordedTake.FileVersion
        let completion: (TakeFacts?) -> Void
    }

    private let read: Read
    private let limit: Int
    private let picturesKept: Int
    /// A movie that takes longer than this has given its place to the next one.
    private let patience: TimeInterval
    private var waiting: [Request] = []
    /// The movies being read, each with everybody who asked for it. None is read
    /// twice at a time: a movie that is stuck would hold one more thread
    /// whenever somebody asks again.
    private var reading: [RecordedTake.FileVersion: [Request]] = [:]
    private var running = 0
    private var known: [RecordedTake.FileVersion: TakeFacts] = [:]
    private var failed: Set<RecordedTake.FileVersion> = []
    /// Versions whose picture is kept, the latest last.
    private var recent: [RecordedTake.FileVersion] = []

    init(limit: Int = 2, picturesKept: Int = 100, patience: TimeInterval = 15, read: @escaping Read = { try TakeFactsLoader.readNoted($0) }) {
        self.limit = limit
        self.picturesKept = picturesKept
        self.patience = patience
        self.read = read
    }

    /// The movie is opened for macshot's own purposes, so it is noted first.
    nonisolated static func readNoted(_ take: RecordedTake, journal: TakeReadingJournal = .shared) throws -> TakeFacts {
        // Asked again: the journal may just have found out that the movie took an
        // earlier launch down, and the list is older than that.
        guard let movie = take.movie, RecordingSessionStore.manifest(in: take.folder)?.mayOpenMovie == true,
              // A full disk takes no note.
              let result = try? journal.noting(take.folder, { Result { try TakeFacts.read(movie) } }) else { throw NotOpened() }
        return try result.get()
    }

    /// What is known already. The picture may have been let go of meanwhile.
    func facts(of take: RecordedTake) -> TakeFacts? { take.version.flatMap { known[$0] } }

    /// Whether its movie turned out not to open.
    func hasFailed(_ take: RecordedTake) -> Bool { take.version.map(failed.contains) ?? false }

    /// Delivers the facts, now or later, or nil when the movie doesn't open
    /// (`hasFailed`) or couldn't be tried. Then the next call tries it.
    /// - Returns: What `cancel` takes, nil when there is nothing to wait for.
    @discardableResult
    func load(_ take: RecordedTake, completion: @escaping (TakeFacts?) -> Void) -> UUID? {
        guard take.state == .ready, let version = take.version, !failed.contains(version) else {
            completion(nil)
            return nil
        }
        if let facts = known[version], facts.picture != nil || hasNoPicture.contains(version) {
            touch(version)
            completion(facts)
            return nil
        }
        let request = Request(id: UUID(), take: take, version: version, completion: completion)
        if reading[version] != nil {
            reading[version]?.append(request)
        } else {
            waiting.append(request)
            startNext()
        }
        return request.id
    }

    func cancel(_ id: UUID?) {
        guard let id else { return }
        waiting.removeAll { $0.id == id }
        for version in Array(reading.keys) { reading[version]?.removeAll { $0.id == id } }
    }

    /// Movies that opened but gave no picture. Asking again wouldn't help.
    private var hasNoPicture: Set<RecordedTake.FileVersion> = []

    private func startNext() {
        while running < limit, let next = waiting.popLast() {
            running += 1
            reading[next.version] = [next] + waiting.filter { $0.version == next.version }
            waiting.removeAll { $0.version == next.version }
            let read = read, place = Place()
            Task { [weak self] in
                let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<TakeFacts, Error>, Never>) in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Result { try read(next.take) }) }
                }
                guard let self else { return }
                if place.leave() { self.running -= 1 }
                self.keep(result, of: next.version)
                let facts = try? result.get()
                for request in self.reading.removeValue(forKey: next.version) ?? [] { request.completion(facts) }
                self.startNext()
            }
            Task { [weak self, patience] in
                try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                guard let self, place.leave() else { return }
                self.running -= 1
                self.startNext()
            }
        }
    }

    /// One of the few places movies are read in.
    private final class Place {
        private var isTaken = true
        /// Whether it was still taken.
        func leave() -> Bool {
            defer { isTaken = false }
            return isTaken
        }
    }

    private func keep(_ result: Result<TakeFacts, Error>, of version: RecordedTake.FileVersion) {
        let facts: TakeFacts
        do { facts = try result.get() } catch {
            if !(error is NotOpened) { failed.insert(version) }
            return
        }
        known[version] = facts
        guard facts.picture != nil else {
            hasNoPicture.insert(version)
            return
        }
        touch(version)
    }

    private func touch(_ version: RecordedTake.FileVersion) {
        guard known[version]?.picture != nil else { return }
        recent.removeAll { $0 == version }
        recent.append(version)
        while recent.count > picturesKept {
            let oldest = recent.removeFirst()
            if let facts = known[oldest] { known[oldest] = TakeFacts(duration: facts.duration, size: facts.size, picture: nil) }
        }
    }
}
