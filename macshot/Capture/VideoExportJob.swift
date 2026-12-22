import AVFoundation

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

    private let request: VideoTranscoder.Request
    private let limit: Limit?
    private let sourceLease: TemporaryMediaLease?
    private let write: Writer
    private var started = false

    /// - Parameter write: Tests put a writer here that loses part of the file.
    init(request: VideoTranscoder.Request, limit: Limit? = nil, sourceLease: TemporaryMediaLease? = nil,
         write: @escaping Writer = { try await VideoTranscoder.export($0, progress: $1) }) {
        self.request = request
        self.limit = limit
        self.sourceLease = sourceLease
        self.write = write
    }

    /// Frames the file gets; nil for a sound alone.
    var frames: Int? { request.checkPlan.frames }

    /// Writes the file and compares it with what was planned. A file that is
    /// not what it should be is removed and the export fails.
    /// - Parameters:
    ///   - progress: Reaches 1 when everything is rendered; the file is done
    ///     when this returns.
    ///   - onRetry: The file came out over its limit, and a smaller one with
    ///     this many frames is written now. Progress starts over.
    func export(to outputURL: URL, progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
                onRetry: @MainActor (_ frames: Int?) -> Void = { _ in }) async throws {
        guard !started else { throw MediaExportPump.ExportError.invalidSetup }
        started = true
        defer { withExtendedLifetime(sourceLease) {} }
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        do {
            let first = try await run(request.writing(to: outputURL), progress: progress)
            guard let limit, first > limit.goal.limit else { return }
            guard let smaller = limit.plan.retry(after: first, goal: limit.goal) else { throw tooLarge(first, limit.goal.limit) }
            try FileManager.default.removeItem(at: outputURL)
            let retry = request.writing(to: outputURL).limited(to: smaller, of: limit.goal)
            onRetry(retry.checkPlan.frames)
            let second = try await run(retry, progress: progress)
            guard second <= limit.goal.limit else { throw tooLarge(second, limit.goal.limit) }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    /// Returns the size of the finished file.
    private func run(_ request: VideoTranscoder.Request,
                     progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> Int64 {
        try await write(request) { fraction in
            DispatchQueue.main.async { progress(fraction) }
        }
        let plan = request.checkPlan
        let url = request.outputURL
        let (problem, bytes) = try await MediaExportIO.perform { () -> (VideoExportCheck.Problem?, Int64) in
            (VideoExportCheck.problem(inMovie: url, plan: plan), Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
        }
        try Task.checkCancellation()
        if let problem { throw VideoExportFailure(problem) }
        return bytes
    }

    private func tooLarge(_ bytes: Int64, _ limit: Int64) -> VideoExportFailure {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
        return VideoExportFailure(String(format: L("The video still takes %@, more than %@. Shorten it or allow a larger file."),
                                         size(bytes), size(limit)))
    }
}
