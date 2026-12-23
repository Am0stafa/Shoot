import Foundation

/// Lets a cover follow what it hides, in the background, one cover at a time.
/// The movie is read once per run and not kept.
@MainActor
final class VideoCoverFollower {
    enum Reach {
        /// From the item's start to its end.
        case item
        /// From the first to the last time that what it hides can be seen in
        /// the recording. The item gets those edges.
        case whileVisible
    }

    enum Outcome: Equatable {
        case followed(Followed)
        /// The cover was moved or removed while the movie was read.
        case changedMeanwhile
        case failed(String)
        case cancelled
    }

    /// What came of it.
    struct Followed: Equatable {
        /// The item, from its start to its end.
        let span: ClosedRange<Double>
        /// Where nobody could see whether the box is right.
        var unsure: [ClosedRange<Double>] = []
        let reach: Reach
    }

    private let document: VideoEditorDocument
    /// The cover that is being followed now.
    private(set) var coverID: UUID?
    private(set) var progress = 0.0
    private var cancellation: MediaExportCancellation?

    /// A run has started or ended.
    var onChange: () -> Void = {}
    var onProgress: (Double) -> Void = { _ in }
    var onFinish: (UUID, Outcome) -> Void = { _, _ in }

    init(document: VideoEditorDocument) { self.document = document }

    /// Follows from the frame at `time`, in which the cover is where it has to be.
    /// That can be a frame before the item's first one, or after its last: what
    /// the preview shows while the playhead is in a part that is cut out.
    func follow(_ id: UUID, from time: Double, reach: Reach) {
        guard coverID == nil, let cover = document.project.censors.first(where: { $0.id == id }) else { return }
        let time = time.isFinite ? min(max(0, time), document.duration) : cover.startTime
        let start = cover.path, box = cover.spot(at: cover.nearest(to: time)), edges = cover.startTime...max(cover.startTime, cover.endTime)
        let whole = reach == .item ? edges : 0...max(document.duration, edges.upperBound)
        let reached = cover.reachOfFollowing(from: time, in: min(whole.lowerBound, time)...max(whole.upperBound, time))
        let span = CoverFollowing.span(reached, around: time, cuts: document.takeStarts)
        let cancellation = MediaExportCancellation()
        self.cancellation = cancellation
        coverID = id
        progress = 0
        onChange()

        let url = document.source.mediaURL, lease = document.source.lease
        let report: @Sendable (Double) -> Void = { [weak self] value in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(value, of: cancellation) } }
        }
        Task { [weak self] in
            let result: Result<CoverFollowing.Outcome, Error>
            do {
                let frames = try await MovieFrames.open(url, lease: lease)
                let request = CoverFollowing.Request(frames: frames, rect: box, time: time, span: span, whileVisible: reach == .whileVisible)
                result = .success(try await Self.run(request, cancellation: cancellation, progress: report))
            } catch { result = .failure(error) }
            guard let self, self.cancellation === cancellation else { return }
            self.cancellation = nil
            self.coverID = nil
            let outcome: Outcome
            switch result {
            case .success(let found):
                let now = self.document.project.censors.first { $0.id == id }
                if let now, now.path == start, now.spot(at: now.nearest(to: time)) == box, now.startTime...max(now.startTime, now.endTime) == edges {
                    self.document.edit([.segments, .render]) { project in
                        project.censors.first { $0.id == id }?.follow(found, in: span, movesEdges: reach == .whileVisible)
                    }
                    let item = self.document.project.censors.first { $0.id == id }
                    let covered = (item?.startTime ?? 0)...max(item?.startTime ?? 0, item?.endTime ?? 0)
                    outcome = .followed(Followed(span: covered, unsure: item?.path?.unsure(in: covered) ?? [], reach: reach))
                } else {
                    outcome = .changedMeanwhile
                }
            case .failure(let error):
                outcome = .failed(error.localizedDescription)
            }
            self.onChange()
            self.onFinish(id, outcome)
        }
    }

    func cancel() {
        guard let cancellation, let id = coverID else { return }
        cancellation.cancel()
        self.cancellation = nil
        coverID = nil
        onChange()
        onFinish(id, .cancelled)
    }

    /// The window closes: nobody is left to tell.
    func tearDown() {
        onChange = {}
        onProgress = { _ in }
        onFinish = { _, _ in }
        cancel()
    }

    private func show(_ value: Double, of run: MediaExportCancellation) {
        guard cancellation === run, value - progress > 0.004 || value < progress else { return }
        progress = value
        onProgress(value)
    }

    private nonisolated static let queue = DispatchQueue(label: "macshot.cover-following", qos: .userInitiated)

    private nonisolated static func run(_ request: CoverFollowing.Request, cancellation: MediaExportCancellation,
                                        progress: @escaping @Sendable (Double) -> Void) async throws -> CoverFollowing.Outcome {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try CoverFollowing.run(request, cancellation: cancellation, progress: progress) })
            }
        }
    }
}

extension VideoEditorDocument {
    /// Where each take of a joined recording starts. Following never goes from
    /// one into the next: what looks alike there is something else.
    var takeStarts: [Double] { (recording?.stretches ?? []).dropFirst().map(\.start) }
}

extension VideoCensorSegment {
    /// The part of `span` that following from `time` may change: up to the
    /// places the user has set.
    func reachOfFollowing(from time: Double, in span: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let path else { return span }
        // A place set in the frame at `time` is a little earlier, see `VideoCensorPath.move`.
        let before = path.keys.last { $0.isUser && $0.time < time - VideoCensorPath.margin - 0.001 }?.time
        let after = path.keys.first { $0.isUser && $0.time > time + 0.001 }?.time
        let low = max(span.lowerBound, before.map { $0 + 0.001 } ?? -.infinity), high = min(span.upperBound, after.map { $0 - 0.001 } ?? .infinity)
        return min(low, time)...max(high, time)
    }

    /// Takes over where following has found it in `span`.
    ///
    /// Where following has lost it but the path already knew, the path stays:
    /// following again from a corrected place must not undo what was right
    /// before it.
    /// - Parameter movesEdges: The item covers what it hides as long as that is
    ///   in sight, and no longer.
    func follow(_ found: CoverFollowing.Outcome, in span: ClosedRange<Double>, movesEdges: Bool) {
        let known = path
        if var path = known {
            let doubt = path.unsure(in: span)
            let stays = found.path.lost.flatMap { Self.subtracting(doubt, from: $0) }
            for part in Self.subtracting(stays, from: span) { path.replace(part, with: found.path) }
            self.path = path
        } else {
            path = found.path
        }
        guard movesEdges else { return }
        // It went out of sight on the way; at the end of the way it is still
        // there, and what comes after was for the user to say.
        let isWhole = { (edge: Double, limit: Double) in abs(edge - limit) < 0.001 }
        let hasEarlier = known?.keys.contains { $0.isUser && $0.time < span.lowerBound } == true
        let hasLater = known?.keys.contains { $0.isUser && $0.time > span.upperBound } == true
        if !hasEarlier || !isWhole(found.span.lowerBound, span.lowerBound) { startTime = max(0, found.span.lowerBound) }
        if !hasLater || !isWhole(found.span.upperBound, span.upperBound) { endTime = max(startTime + 0.1, found.span.upperBound) }
    }

    /// What is left of `span` without `ranges`.
    static func subtracting(_ ranges: [ClosedRange<Double>], from span: ClosedRange<Double>) -> [ClosedRange<Double>] {
        var rest: [ClosedRange<Double>] = [], from = span.lowerBound
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.upperBound > from {
            guard range.lowerBound < span.upperBound else { break }
            if range.lowerBound > from { rest.append(from...range.lowerBound) }
            from = range.upperBound
        }
        if from < span.upperBound { rest.append(from...span.upperBound) }
        return rest
    }
}
