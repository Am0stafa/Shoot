import AVFoundation
import os

/// A prepared, single-use export. The caller transfers ownership of its media
/// objects here before doing asynchronous destination setup. Running it reads
/// no editor state, and does not require the editor window to remain open.
///
/// Every movie goes through `VideoTranscoder`. AVFoundation's export session
/// hung for good in two of 4,000 exports of a timeline with speed changes,
/// where nothing outside it could tell or stop it, and its best-quality
/// preset dropped every other frame of a 60 fps take above 1080p.
@MainActor
final class VideoExportJob {
    /// A number of bytes the file has to stay under, and how the first try
    /// means to.
    struct Limit: Sendable {
        let goal: VideoExportSizePlan.Goal
        let plan: VideoExportSizePlan
    }

    typealias Writer = @Sendable (VideoTranscoder.Request, @escaping @Sendable (Double) -> Void) async throws -> Void
    /// Waits for what the file needs, reporting how far along that is, and
    /// makes the job that writes it.
    typealias Preparation = @MainActor (_ progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> VideoExportJob

    private enum Work {
        case ready(VideoTranscoder.Request, Limit?)
        case later(String, Preparation)
    }

    private let work: Work
    private let sourceLease: TemporaryMediaLease?
    /// Tests replace it with one that spoils the file it wrote.
    var write: Writer = { try await VideoTranscoder.export($0, progress: $1) }
    /// Longest the film may take for one frame, in each of two tries.
    var stallLimits = MediaExportPump.stallLimits
    private var started = false

    init(request: VideoTranscoder.Request, limit: Limit? = nil, sourceLease: TemporaryMediaLease? = nil) {
        work = .ready(request, limit)
        self.sourceLease = sourceLease
    }

    /// For an edit of which something is still being worked out: the preview
    /// starts without it, a file waits. `preparation` must hold everything it
    /// needs, as the editor may be closed or changed by then.
    /// - Parameter status: What it waits for, in words for the user.
    init(after status: String, _ preparation: @escaping Preparation) {
        work = .later(status, preparation)
        sourceLease = nil
    }

    /// What the file has to wait for before it is written; nil when that is
    /// nothing.
    var waitsFor: String? {
        if case .later(let status, _) = work { return status }
        return nil
    }

    /// Frames the file gets; nil for a sound alone, and while the job waits.
    var frames: Int? {
        if case .ready(let request, _) = work { return request.checkPlan.frames }
        return nil
    }

    /// Writes the file and compares it with what was planned. A file that is
    /// not what it should be is removed and the export fails.
    /// - Parameters:
    ///   - progress: Reaches 1 when everything is rendered; the file is done
    ///     when this returns.
    ///   - onWait: The first thing it waited for is there, and it waits for this
    ///     now. Progress starts over.
    ///   - onStart: All that it waited for is there, and a file with this
    ///     many frames is written now. Progress starts over.
    ///   - onRetry: The file came out over its limit, and a smaller one with
    ///     this many frames is written now. Progress starts over.
    ///   - onRestart: Reading the film got stuck, and the file, with this many
    ///     frames, is written again from the start. Progress starts over.
    func export(to outputURL: URL, progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
                onWait: @MainActor (_ status: String) -> Void = { _ in },
                onStart: @MainActor (_ frames: Int?) -> Void = { _ in },
                onRetry: @MainActor (_ frames: Int?) -> Void = { _ in },
                onRestart: @MainActor (_ frames: Int?) -> Void = { _ in }) async throws {
        guard !started else { throw MediaExportPump.ExportError.invalidSetup }
        started = true
        defer { withExtendedLifetime(sourceLease) {} }
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        switch work {
        case .later(_, let preparation):
            // Only the file itself is ever done.
            let job = try await preparation { progress(min(0.99, $0)) }
            try Task.checkCancellation()
            (job.write, job.stallLimits) = (write, stallLimits)
            if let next = job.waitsFor { onWait(next) } else { onStart(job.frames) }
            try await job.export(to: outputURL, progress: progress, onWait: onWait, onStart: onStart, onRetry: onRetry, onRestart: onRestart)
        case .ready(let request, let limit):
            try await render(request, within: limit, to: outputURL, progress: progress, onRetry: onRetry, onRestart: onRestart)
        }
    }

    private func render(_ request: VideoTranscoder.Request, within limit: Limit?, to outputURL: URL,
                        progress: @escaping @MainActor @Sendable (Double) -> Void,
                        onRetry: @MainActor (_ frames: Int?) -> Void,
                        onRestart: @MainActor (_ frames: Int?) -> Void) async throws {
        // Before anything is read: a reader that waits looks stuck.
        try await CameraMatte.needed(by: request.composition)?.warmUp()
        do {
            let first = try await run(request.writing(to: outputURL), progress: progress, onRestart: onRestart)
            guard let limit, first > limit.goal.limit else { return }
            guard let smaller = limit.plan.retry(after: first, goal: limit.goal) else { throw tooLarge(first, limit.goal.limit) }
            try FileManager.default.removeItem(at: outputURL)
            let retry = request.writing(to: outputURL).limited(to: smaller, of: limit.goal)
            onRetry(retry.checkPlan.frames)
            let second = try await run(retry, progress: progress, onRestart: onRestart)
            guard second <= limit.goal.limit else { throw tooLarge(second, limit.goal.limit) }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    /// Returns the size of the finished file.
    private func run(_ request: VideoTranscoder.Request, progress: @escaping @MainActor @Sendable (Double) -> Void,
                     onRestart: @MainActor (_ frames: Int?) -> Void) async throws -> Int64 {
        let report: @Sendable (Double) -> Void = { fraction in DispatchQueue.main.async { progress(fraction) } }
        var request = request
        do {
            request.stallLimit = stallLimits.first
            try await write(request, report)
        } catch MediaExportPump.ExportError.stalled {
            try Task.checkCancellation()
            Log.export.notice("Reading the film for a movie got stuck, starting over")
            try? FileManager.default.removeItem(at: request.outputURL)
            onRestart(request.checkPlan.frames)
            request.stallLimit = stallLimits.second
            try await write(request, report)
        }
        let plan = request.checkPlan
        let url = request.outputURL
        let (problem, bytes) = try await MediaExportIO.perform {
            (VideoExportCheck.problem(inMovie: url, plan: plan), FileManager.default.currentSize(ofFileAt: url))
        }
        try Task.checkCancellation()
        if let problem { throw VideoExportFailure(problem) }
        guard let bytes else { throw VideoExportFailure(VideoExportCheck.Problem.unreadable) }
        return bytes
    }

    private func tooLarge(_ bytes: Int64, _ limit: Int64) -> VideoExportFailure {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
        return VideoExportFailure(String(format: L("The video still takes %@, more than %@. Shorten it or allow a larger file."),
                                         size(bytes), size(limit)))
    }
}
