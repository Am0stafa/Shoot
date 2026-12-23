import AVFoundation
import os

/// Exports a prepared timeline at the video composition's explicit cadence.
/// The reader supplies real presentation times; neither nominal source FPS nor
/// source frame counts determine animation timing. The encoder bounds its frame queue.
enum GIFExporter {
    struct Request: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let videoTrack: AVAssetTrack
        let composition: AVVideoComposition
        let timeRange: CMTimeRange
        let outputURL: URL
        let sourceLease: TemporaryMediaLease?
        /// Extra video tracks the composition reads (a separately recorded camera).
        nonisolated(unsafe) var additionalVideoTracks: [AVAssetTrack] = []
        var loop: GIFLoop = .forever
        /// Longest the film may take for one frame, in each of two tries.
        var stallLimits = MediaExportPump.stallLimits

        nonisolated var checkPlan: VideoExportCheck.Plan {
            .init(duration: timeRange.duration.seconds,
                  picture: .init(size: composition.renderSize, frameDuration: composition.frameDuration.seconds))
        }
    }

    /// The finished file isn't what was planned. `export` words it for the
    /// user, on the main actor.
    private struct FailedCheck: Error { let problem: VideoExportCheck.Problem }

    enum ExportError: LocalizedError {
        case invalidSetup, incompleteRead
        nonisolated var errorDescription: String? {
            switch self {
            case .invalidSetup: return "The recording cannot be prepared for GIF export."
            case .incompleteRead: return "The recording could not be read completely."
            }
        }
    }

    /// - Parameter onRestart: Reading the film got stuck, and the file is
    ///   written again from the start. Progress starts over.
    nonisolated static func export(_ request: Request,
                                  cancellation: MediaExportCancellation = MediaExportCancellation(),
                                  progress: @escaping @Sendable (Double) -> Void = { _ in },
                                  onRestart: @escaping @Sendable () -> Void = {}) async throws {
        try Task.checkCancellation()
        // Before anything is read: a reader that waits looks stuck.
        try await CameraMatte.needed(by: request.composition)?.warmUp()
        do {
            try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(with: Result {
                            do {
                                try run(request, stallLimit: request.stallLimits.first, cancellation: cancellation, progress: progress)
                            } catch MediaExportPump.ExportError.stalled {
                                Log.export.notice("Reading the film for a GIF got stuck, starting over")
                                onRestart()
                                try run(request, stallLimit: request.stallLimits.second, cancellation: cancellation, progress: progress)
                            }
                        })
                    }
                }
            }, onCancel: { cancellation.cancel() })
        } catch let failed as FailedCheck {
            throw VideoExportFailure(failed.problem)
        }
    }

    nonisolated private static func run(_ request: Request, stallLimit: TimeInterval, cancellation: MediaExportCancellation,
                                        progress: @escaping @Sendable (Double) -> Void) throws {
        defer { withExtendedLifetime(request.sourceLease) {} }
        try cancellation.check()
        guard request.timeRange.isValid, request.timeRange.start.isNumeric,
              request.timeRange.duration.isNumeric, request.timeRange.duration.value > 0,
              request.timeRange.duration.seconds < 9_000_000_000,
              request.composition.frameDuration.isNumeric,
              request.composition.frameDuration.seconds >= 1.0 / 30 else {
            throw ExportError.invalidSetup
        }
        let save = try AtomicMediaSave(destinationURL: request.outputURL)
        let encoder = try GIFEncoder(url: save.stagingURL, loop: request.loop)
        let reader = try AVAssetReader(asset: request.asset)
        reader.timeRange = request.timeRange
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [request.videoTrack] + request.additionalVideoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = request.composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError.invalidSetup }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ExportError.incompleteRead }
        let samples = WatchedReads(output, of: reader, limit: stallLimit, isCancelled: { cancellation.isCancelled })
        var lastReport = -Double.infinity
        while true {
            try cancellation.check()
            let time: CMTime? = try autoreleasepool {
                guard let sample = try samples.next() else { return nil }
                guard let pixels = sample.imageBuffer else { throw GIFEncoder.EncodingError.invalidFrame }
                let relative = CMTimeSubtract(sample.presentationTimeStamp, request.timeRange.start)
                try encoder.addFrame(pixels, at: relative)
                return relative
            }
            guard let time else { break }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastReport >= 0.2 {
                lastReport = now
                progress(min(0.999, max(0, time.seconds / request.timeRange.duration.seconds)))
            }
        }
        try cancellation.check()
        guard reader.status == .completed else { throw reader.error ?? ExportError.incompleteRead }
        // Everything is rendered; what is left has no progress of its own.
        progress(1)
        try encoder.finish(at: request.timeRange.duration)
        try cancellation.check()
        if let problem = VideoExportCheck.problem(inGIF: save.stagingURL, plan: request.checkPlan) {
            throw FailedCheck(problem: problem)
        }
        try save.commit(beforePublish: { try cancellation.beginPublication() })
    }

}
