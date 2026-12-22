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
    private let request: VideoTranscoder.Request
    private let sourceLease: TemporaryMediaLease?
    private var started = false

    init(request: VideoTranscoder.Request, sourceLease: TemporaryMediaLease? = nil) {
        self.request = request
        self.sourceLease = sourceLease
    }

    func export(to outputURL: URL, progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in }) async throws {
        guard !started else { throw MediaExportPump.ExportError.invalidSetup }
        started = true
        defer { withExtendedLifetime(sourceLease) {} }
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try await VideoTranscoder.export(request.writing(to: outputURL)) { fraction in
            DispatchQueue.main.async { progress(fraction) }
        }
        progress(1)
    }
}
