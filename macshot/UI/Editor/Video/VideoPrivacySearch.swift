import CoreGraphics
import Foundation

/// The search for private text in a recording, and what it has found until the
/// user has said what to hide.
///
/// The list and its pictures are in memory only, for as long as the window is
/// open. The project gets covers, with the kind of what is under them.
@MainActor
final class VideoPrivacySearch {
    typealias Kind = SensitiveTextDetector.Kind

    /// One line of the list.
    struct Entry: Identifiable {
        let finding: PrivateFinding
        /// Whether it is to be hidden.
        var isChosen = true
        var id: UUID { finding.id }
    }

    struct Results {
        /// In the order in which they come into sight.
        fileprivate(set) var entries: [Entry]
        /// When something was on screen that nobody has read, or only roughly.
        let unread: [ClosedRange<Double>]
        /// The text recognition itself has failed.
        let isReaderFailing: Bool
        /// Only then "nothing found" is true.
        var isComplete: Bool { unread.isEmpty && !isReaderFailing }

        /// The kinds that were found, the most harmful ones first.
        var kinds: [Kind] {
            let found = Set(entries.map(\.finding.kind)), all = Kind.allCases.enumerated().filter { found.contains($0.element) }
            return all.sorted { ($1.element.severity, $0.offset) < ($0.element.severity, $1.offset) }.map(\.element)
        }

        func entries(of kind: Kind) -> [Entry] { entries.filter { $0.finding.kind == kind } }
    }

    enum Ending {
        case done(Results)
        case failed(String)
        case cancelled
    }

    /// Of the last search; nil before the first one, and while another one runs.
    private(set) var results: Results? { didSet { (knownHidden, version) = (nil, version + 1) } }
    /// Another one for every change of the list, and of what is chosen in it.
    private(set) var version = 0
    private(set) var progress = PrivateInfoSearch.Progress()
    var isSearching: Bool { work != nil }
    /// How it is hidden. Settings say how it starts.
    var style: VideoCensorSegment.Style
    /// How many entries of a kind the list shows, once the user has asked for more.
    var shownEntries: [Kind: Int] = [:]
    /// Tests have no text recognition.
    var readText = PrivateInfoSearch.readText

    /// The search has begun or ended, or there is another list.
    var onChange: () -> Void = {}
    var onProgress: () -> Void = {}
    var onFinish: (Ending) -> Void = { _ in }

    private unowned let document: VideoEditorDocument
    private var work: VideoUnfinishedCovers.Work?
    /// The list that was there when the search began. It comes back when that ends without one.
    private var resultsBefore: Results?

    init(document: VideoEditorDocument) {
        self.document = document
        switch RedactionPreferences.cover {
        case .blur: style = .blur
        case .pixelate: style = .pixelate
        default: style = .solid
        }
    }

    // MARK: Searching

    /// Looks through the whole recording, the parts that are cut out as well: they can
    /// come back.
    func start(kinds: Set<Kind> = RedactionPreferences.enabledKinds) {
        guard work == nil else { return }
        let cancellation = MediaExportCancellation()
        // Whoever has asked for this doesn't want a file that shows what it would find.
        let work = document.unfinishedCovers.begin(status: L("Looking for private information first..."), isQuestion: true, halt: { cancellation.cancel() }) { _ in true }
        self.work = work
        progress = .init()
        (resultsBefore, results) = (results, nil)
        onChange()

        let url = document.source.mediaURL, lease = document.source.lease, takeStarts = document.takeStarts, scale = document.pixelsPerPoint, readText = readText
        let report: @Sendable (PrivateInfoSearch.Progress) -> Void = { [weak self, weak work] value in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let work else { return }
                    work.report(value.share)
                    self?.show(value, of: work)
                }
            }
        }
        // Whoever needs what it finds holds the work: the editor, or a file that waits.
        Task { [weak self, weak work] in
            let result: Result<PrivateInfoSearch.Outcome, Error>
            do {
                let request = PrivateInfoSearch.Request(frames: try await MovieFrames.open(url, lease: lease), kinds: kinds, takeStarts: takeStarts, pixelsPerPoint: scale)
                result = .success(try await Self.run(request, readText: readText, cancellation: cancellation, progress: report))
            } catch { result = .failure(error) }
            guard let work else { return }
            switch result {
            case .success(let found): work.end(.success { try Self.check($0, showing: $1, for: found) })
            case .failure: work.end(.failure(VideoExportFailure(L("The recording couldn't be searched for private information. Export again to do without it."))))
            }
            self?.finish(result, of: work)
        }
    }

    private func finish(_ result: Result<PrivateInfoSearch.Outcome, Error>, of run: VideoUnfinishedCovers.Work) {
        guard work === run else { return }
        work = nil
        let before = resultsBefore
        resultsBefore = nil
        switch result {
        case .success(let outcome):
            let found = Results(entries: outcome.findings.map { Entry(finding: $0) }, unread: outcome.unread, isReaderFailing: outcome.isReaderFailing)
            (results, shownEntries) = (found, [:])
            onChange()
            onFinish(.done(found))
        case .failure(let error):
            results = before
            onChange()
            onFinish(.failed(error.localizedDescription))
        }
    }

    /// Nothing goes out as if all was well while somebody still has to choose.
    private static func check(_ project: VideoProject, showing shown: ClosedRange<Double>, for found: PrivateInfoSearch.Outcome) throws {
        let pieces = VideoRenderPlanner.pieces(project: project, from: shown.lowerBound, to: shown.upperBound)
        func isShown(_ span: ClosedRange<Double>) -> Bool { pieces.contains { $0.shows(span) } }
        if found.findings.lazy.flatMap(\.covers).contains(where: { isShown($0.span) && !isHidden($0, by: project.censors) }) {
            throw VideoExportFailure(L("Private information was found. Choose what to hide, then export again."))
        }
        if !found.isComplete, found.unread.isEmpty || found.unread.contains(where: isShown) {
            throw VideoExportFailure(L("Some of the video couldn't be searched for private information. Look at those places in the Privacy panel, then export again."))
        }
    }

    func cancel() {
        guard let work else { return }
        work.stop(because: L("The search for private information was stopped. Export again to do without it."))
        self.work = nil
        (results, resultsBefore) = (resultsBefore, nil)
        onChange()
        onFinish(.cancelled)
    }

    /// The window closes, and the list goes with it. A file that waits for the search
    /// still learns how it ends.
    func tearDown() {
        onChange = {}
        onProgress = {}
        onFinish = { _ in }
        (work, results, resultsBefore) = (nil, nil, nil)
    }

    private func show(_ value: PrivateInfoSearch.Progress, of run: VideoUnfinishedCovers.Work) {
        guard work === run, value.share - progress.share > 0.002 || value.found != progress.found || value.isWaiting != progress.isWaiting else { return }
        progress = value
        onProgress()
    }

    private nonisolated static let queue = DispatchQueue(label: "macshot.privacy-search", qos: .userInitiated)

    private nonisolated static func run(_ request: PrivateInfoSearch.Request, readText: @escaping PrivateInfoSearch.Reader, cancellation: MediaExportCancellation,
                                        progress: @escaping @Sendable (PrivateInfoSearch.Progress) -> Void) async throws -> PrivateInfoSearch.Outcome {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try PrivateInfoSearch.run(request, readText: readText, cancellation: cancellation, progress: progress) })
            }
        }
    }

    // MARK: Choosing

    func choose(_ isChosen: Bool, _ ids: Set<UUID>) {
        guard var results else { return }
        for index in results.entries.indices where ids.contains(results.entries[index].id) { results.entries[index].isChosen = isChosen }
        self.results = results
    }

    /// The entries that covers of the project hide everywhere. Undo takes them out of
    /// here again.
    var hidden: Set<UUID> {
        if let knownHidden, knownHidden.revision == document.revision { return knownHidden.ids }
        let covers = document.project.censors
        let ids = Set((results?.entries ?? []).lazy.filter { $0.finding.covers.allSatisfy { Self.isHidden($0, by: covers) } }.map(\.id))
        knownHidden = (document.revision, ids)
        return ids
    }
    private var knownHidden: (revision: UInt64, ids: Set<UUID>)?

    /// Whether there are covers over a text for as long as it is in sight. One that the
    /// user has cut in two still counts, but not one that fades in or out.
    private static func isHidden(_ place: CoverFollowing.Outcome, by covers: [VideoCensorSegment]) -> Bool {
        let parts = covers.compactMap { cover -> ClosedRange<Double>? in
            let start = max(cover.startTime, place.span.lowerBound), end = min(cover.endTime, place.span.upperBound)
            guard start <= end, cover.fadeIn == 0, cover.fadeOut == 0,
                  let way = cover.path ?? VideoCensorPath(keys: [.init(time: start, rect: cover.rect)]), way.isOver(place.path, in: start...end) else { return nil }
            return start...end
        }
        var reached = place.span.lowerBound
        for part in parts.sorted(by: { $0.lowerBound < $1.lowerBound }) where part.lowerBound <= reached + 0.001 { reached = max(reached, part.upperBound) }
        return !parts.isEmpty && reached >= place.span.upperBound - 0.001
    }

    /// The entries that would be hidden now.
    var chosen: [Entry] {
        let hidden = hidden
        return (results?.entries ?? []).filter { $0.isChosen && !hidden.contains($0.id) }
    }

    /// Where these are at a moment of the recording.
    func places(at time: Double) -> [CGRect] {
        chosen.lazy.flatMap(\.finding.covers).filter { $0.span.contains(time) }.map { $0.path.spot(at: time) }
    }

    /// Hides what is chosen for as long as it is in sight, in one step.
    func hide() {
        let group = UUID(), there = document.project.censors
        let covers = chosen.flatMap { entry in
            entry.finding.covers.filter { !Self.isHidden($0, by: there) }.map { place in
                let cover = VideoCensorSegment(startTime: place.span.lowerBound, endTime: place.span.upperBound, style: style)
                cover.path = place.path
                (cover.group, cover.finding) = (group, entry.finding.kind.rawValue)
                return cover
            }
        }
        guard !covers.isEmpty else { return }
        document.edit([.segments, .render]) { $0.censors += covers }
    }

    /// Forgets the list. What is hidden stays hidden.
    func clear() {
        guard work == nil, results != nil else { return }
        (results, shownEntries) = (nil, [:])
        onChange()
    }

    // MARK: Covers of a search

    /// Every cover that a search has added, or those of one search.
    func covers(of group: UUID? = nil) -> [VideoCensorSegment] {
        document.project.censors.filter { $0.group != nil && (group == nil || $0.group == group) }
    }

    /// Takes them off again, in one step.
    func removeCovers(of group: UUID? = nil) {
        let ids = Set(covers(of: group).map(\.id))
        guard !ids.isEmpty else { return }
        if case .censor(let id)? = document.selection, ids.contains(id) { document.select(nil) }
        document.edit([.segments, .render]) { $0.censors.removeAll { ids.contains($0.id) } }
    }
}

extension VideoSpeeds.Piece {
    /// Whether some of a stretch of the recording is in this part of the finished video.
    func shows(_ span: ClosedRange<Double>) -> Bool { kind != .insert && srcStart <= span.upperBound && srcEnd >= span.lowerBound }
}

extension PrivateFinding {
    /// Where to go to look at it, one moment for each time it is in sight. What the
    /// finished video doesn't show is left out, unless there is nothing else.
    func moments(in pieces: [VideoSpeeds.Piece]) -> [Double] {
        let all = covers.map(moment)
        let shown = all.filter { moment in pieces.contains { $0.shows(moment...moment) } }
        return shown.isEmpty ? all : shown
    }

    /// When the finished video first shows it; nil when it never does.
    func finishedTime(in pieces: [VideoSpeeds.Piece]) -> Double? {
        let starts = covers.compactMap { cover in pieces.first { $0.shows(cover.span) }.map { max($0.srcStart, cover.span.lowerBound) } }
        return starts.first.map { VideoOutputClock.time(forSource: $0, in: pieces) }
    }
}
