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

        /// How far the box follows, and where the user has to look.
        /// - Parameters:
        ///   - duration: Of the recording.
        ///   - time: Gives a moment of the recording as the transport bar shows it.
        func message(of duration: Double, isOneOfSeveralTakes: Bool, time: (Double) -> String) -> String {
            if unsure.count > 1 { return String(format: L("The box couldn't follow in %d places. Check it there."), unsure.count) }
            if let unsure = unsure.first {
                guard unsure.upperBound < span.upperBound - 0.05 else {
                    return String(format: L("The box couldn't follow from %@ on. Check it there."), time(unsure.lowerBound))
                }
                return String(format: L("The box couldn't follow from %1$@ to %2$@. Check it there."), time(unsure.lowerBound), time(unsure.upperBound))
            }
            var text = L("The box follows from %1$@ to %2$@.")
            if reach == .whileVisible, span.lowerBound > 0.05 || span.upperBound < duration - 0.05 {
                text = isOneOfSeveralTakes ? L("The box follows from %1$@ to %2$@. Only this take was searched.")
                    : L("The box follows from %1$@ to %2$@. What it hides wasn't found before or after that.")
            }
            return String(format: text, time(span.lowerBound), time(span.upperBound))
        }
    }

    /// The cover as it was when following started, and how far to follow.
    /// Always compared with, and taken from, a copy of the project: saving one
    /// rounds.
    private struct Order {
        let id: UUID, path: VideoCensorPath?, box: CGRect, edges: ClosedRange<Double>
        let time: Double, span: ClosedRange<Double>, reach: Reach

        /// The cover in `project`, unless it was changed or removed since.
        func cover(in project: VideoProject) -> VideoCensorSegment? {
            guard let cover = project.censors.first(where: { $0.id == id }), cover.path == path, cover.spot(at: cover.nearest(to: time)) == box,
                  cover.startTime...max(cover.startTime, cover.endTime) == edges else { return nil }
            return cover
        }

        /// Gives `cover` what was found.
        func apply(_ found: CoverFollowing.Outcome, to cover: VideoCensorSegment) -> Followed {
            cover.follow(found, in: span, movesEdges: reach == .whileVisible)
            let covered = cover.startTime...max(cover.startTime, cover.endTime)
            return Followed(span: covered, unsure: cover.path?.unsure(in: covered) ?? [], reach: reach)
        }
    }

    private let document: VideoEditorDocument
    /// The cover that is being followed now.
    private(set) var coverID: UUID?
    private(set) var progress = 0.0
    private var work: VideoUnfinishedCovers.Work?

    /// A run has started or ended.
    var onChange: () -> Void = {}
    var onProgress: (Double) -> Void = { _ in }
    var onFinish: (UUID, Outcome) -> Void = { _, _ in }

    init(document: VideoEditorDocument) { self.document = document }

    private static var changed: String { L("The box was changed meanwhile. Follow again.") }

    /// Follows from the frame at `time`, in which the cover is where it has to be.
    /// That can be a frame before the item's first one, or after its last: what
    /// the preview shows while the playhead is in a part that is cut out.
    func follow(_ id: UUID, from time: Double, reach: Reach) {
        guard coverID == nil, let cover = document.project.copy()?.censors.first(where: { $0.id == id }) else { return }
        let time = time.isFinite ? min(max(0, time), document.duration) : cover.startTime
        let edges = cover.startTime...max(cover.startTime, cover.endTime)
        let whole = reach == .item ? edges : 0...max(document.duration, edges.upperBound)
        let reached = cover.reachOfFollowing(from: time, in: min(whole.lowerBound, time)...max(whole.upperBound, time))
        let order = Order(id: id, path: cover.path, box: cover.spot(at: cover.nearest(to: time)), edges: edges, time: time,
                          span: CoverFollowing.span(reached, around: time, cuts: document.takeStarts), reach: reach)
        let cancellation = MediaExportCancellation()
        // In a file that is made now the box would stand still.
        let work = document.unfinishedCovers.begin(status: L("Following a box first..."), halt: { cancellation.cancel() }) { project in
            guard project.censors.contains(where: { $0.id == id }) else { return false }
            guard order.cover(in: project) != nil else { throw VideoExportFailure(Self.changed) }
            return true
        }
        self.work = work
        coverID = id
        progress = 0
        onChange()

        let url = document.source.mediaURL, lease = document.source.lease
        let report: @Sendable (Double) -> Void = { [weak self, weak work] value in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let work else { return }
                    work.report(value)
                    self?.show(value, of: work)
                }
            }
        }
        let change = change(for: order)
        // Whoever needs what it finds holds the work. It goes on without the
        // editor when a file does.
        Task { [weak self, weak work] in
            let result: Result<CoverFollowing.Outcome, Error>
            do {
                let frames = try await MovieFrames.open(url, lease: lease)
                let request = CoverFollowing.Request(frames: frames, rect: order.box, time: time, span: order.span, whileVisible: reach == .whileVisible)
                result = .success(try await Self.run(request, cancellation: cancellation, progress: report))
            } catch { result = .failure(error) }
            guard let work else { return }
            work.end(result.map { found in { try change($0, $1, found) } })
            self?.finish(order, result, of: work)
        }
    }

    private func finish(_ order: Order, _ result: Result<CoverFollowing.Outcome, Error>, of run: VideoUnfinishedCovers.Work) {
        guard work === run else { return }
        work = nil
        coverID = nil
        let outcome: Outcome
        switch result {
        case .success(let found):
            var followed: Followed?
            if document.project.copy().flatMap(order.cover(in:)) != nil {
                document.meanwhile {
                    document.edit([.segments, .render]) { project in
                        followed = project.censors.first { $0.id == order.id }.map { order.apply(found, to: $0) }
                    }
                }
            }
            outcome = followed.map(Outcome.followed) ?? .changedMeanwhile
        case .failure(let error):
            outcome = .failed(error.localizedDescription)
        }
        onChange()
        onFinish(order.id, outcome)
    }

    /// Gives a file's own copy of the edit what was found.
    private func change(for order: Order) -> @MainActor (VideoProject, ClosedRange<Double>, CoverFollowing.Outcome) throws -> Void {
        let duration = document.duration, takes = !document.takeStarts.isEmpty
        return { project, shown, found in
            guard let cover = order.cover(in: project) else { throw VideoExportFailure(Self.changed) }
            var followed = order.apply(found, to: cover)
            let pieces = VideoRenderPlanner.pieces(project: project, from: shown.lowerBound, to: shown.upperBound)
            followed.unsure.removeAll { range in !pieces.contains { $0.srcStart <= range.upperBound && $0.srcEnd >= range.lowerBound } }
            // Nobody has looked yet at what the file would show there.
            guard followed.unsure.isEmpty else {
                throw VideoExportFailure(followed.message(of: duration, isOneOfSeveralTakes: takes) {
                    VideoTransportBar.format(VideoOutputClock.time(forSource: $0, in: pieces))
                })
            }
        }
    }

    func cancel() {
        guard let work, let id = coverID else { return }
        work.stop(because: L("Following a box was stopped. Follow it again, or export with the box as it is."))
        self.work = nil
        coverID = nil
        onChange()
        onFinish(id, .cancelled)
    }

    /// The window closes: nobody is left to tell. A file that waits for the cover
    /// still gets it.
    func tearDown() {
        onChange = {}
        onProgress = { _ in }
        onFinish = { _, _ in }
        work = nil
        coverID = nil
    }

    private func show(_ value: Double, of run: VideoUnfinishedCovers.Work) {
        guard work === run, value - progress > 0.004 || value < progress else { return }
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
