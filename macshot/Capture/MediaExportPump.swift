import AVFoundation

/// Copies samples from an asset reader to an asset writer until every track is
/// done, and delivers one result for success, failure or cancellation. The
/// prepared inputs and outputs must not be used elsewhere.
///
/// Every track is read on its own queue. `copyNextSampleBuffer` blocks until
/// the reader has the next sample, and a reader can hold one output back until
/// another is drained: read on a single queue, the pump then waits for itself
/// forever. Shared state lives on a control queue that never blocks on media,
/// so Cancel and the watchdog work even while a read hangs.
final class MediaExportPump: @unchecked Sendable {
    struct Track: @unchecked Sendable {
        nonisolated(unsafe) let output: any MediaSampleSource
        nonisolated(unsafe) let input: AVAssetWriterInput
        let requiresSamples: Bool
    }

    /// Longest an export goes without a single sample before it fails.
    nonisolated static let stallLimit: TimeInterval = 60
    /// The same for the two tries an edited film gets: reading one,
    /// AVFoundation now and then stops for good (`WatchedReads`); started
    /// over, it gets through.
    typealias StallLimits = (first: TimeInterval, second: TimeInterval)
    nonisolated static let stallLimits: StallLimits = (first: 30, second: stallLimit)
    /// Longest the writer may take to finish. Putting a movie's index first
    /// copies the whole file, which on a slow disk takes far longer than any
    /// single read, but not longer than the movie plays.
    nonisolated static func finishLimit(duration: TimeInterval) -> TimeInterval {
        max(stallLimit, duration.isFinite ? duration : 0)
    }
    /// Longest a failed or cancelled export waits for reads in progress. A
    /// read that never returns is left behind with its reader.
    nonisolated static let stuckReadLimit: TimeInterval = 5
    /// Longest it then waits for the writer to give up the file.
    nonisolated static let giveUpLimit: TimeInterval = 2

    private let control = DispatchQueue(label: "macshot.media-export", qos: .userInitiated)
    private let trackQueues: [DispatchQueue]
    nonisolated(unsafe) private let reader: AVAssetReader
    nonisolated(unsafe) private let writer: AVAssetWriter
    private let tracks: [Track]
    /// The track progress is measured on: the picture, if there is one.
    private let progressTrack: Int
    private let timeRange: CMTimeRange
    private let progress: @Sendable (Double) -> Void

    // Control queue only.
    nonisolated(unsafe) private var completedTracks: Set<Int> = []
    nonisolated(unsafe) private var result: Result<Void, Error>?
    nonisolated(unsafe) private var delivered = false
    nonisolated(unsafe) private var waiters: [CheckedContinuation<Void, Error>] = []
    nonisolated(unsafe) private var started = false
    nonisolated(unsafe) private var finishing = false
    nonisolated(unsafe) private var givesUpFile = false
    nonisolated(unsafe) private var activityLimit: TimeInterval
    nonisolated(unsafe) private var watchdog: DispatchSourceTimer?

    /// What the track queues share with the control queue.
    private let shared = NSLock()
    nonisolated(unsafe) private var stopped = false
    /// For each track, whether its input is being used right now.
    nonisolated(unsafe) private var isAppending: [Bool]
    nonisolated(unsafe) private var lastActivity = ProcessInfo.processInfo.systemUptime

    /// One track's progress. Only its own queue touches it.
    private final class TrackState: @unchecked Sendable {
        nonisolated(unsafe) var ended = false
        nonisolated(unsafe) var hasSamples = false
        nonisolated init() {}
    }
    private let states: [TrackState]
    /// On the queue of `progressTrack`.
    nonisolated(unsafe) private var lastProgress = -Double.infinity

    enum ExportError: LocalizedError {
        /// `stalled`: no sample came for too long, and nothing of the export
        /// is left running. Started over, it may well get through.
        /// `timedOut`: finishing the file took too long, or a read never ended.
        case invalidSetup, emptyTrack, readerFailed, writerFailed, stalled, timedOut
        var errorDescription: String? {
            switch self {
            case .invalidSetup: return "The media export could not be configured."
            case .emptyTrack: return "The media export did not receive the required media samples."
            case .readerFailed: return "The source recording could not be read."
            case .writerFailed: return "The exported recording could not be written."
            case .stalled, .timedOut: return "The media export stopped making progress. The original recording is unchanged."
            }
        }
    }

    nonisolated init(reader: AVAssetReader, writer: AVAssetWriter, tracks: [Track],
         timeRange: CMTimeRange, stallLimit: TimeInterval = MediaExportPump.stallLimit,
         progress: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.reader = reader
        self.writer = writer
        self.tracks = tracks
        progressTrack = tracks.firstIndex { $0.input.mediaType == .video } ?? 0
        self.timeRange = timeRange
        self.progress = progress
        activityLimit = stallLimit
        states = tracks.map { _ in TrackState() }
        isAppending = tracks.map { _ in false }
        trackQueues = tracks.enumerated().map { index, track in
            DispatchQueue(label: "macshot.media-export.\(track.input.mediaType.rawValue)-\(index)", qos: .userInitiated)
        }
    }

    nonisolated func run() async throws {
        try await withCheckedThrowingContinuation { continuation in
            control.async {
                if self.delivered, let result = self.result { continuation.resume(with: result); return }
                self.waiters.append(continuation)
                guard !self.started, self.result == nil else { return }
                self.started = true
                self.start()
            }
        }
    }

    nonisolated func cancel() {
        control.async { self.complete(.failure(CancellationError())) }
    }

    // MARK: Control queue

    nonisolated private func start() {
        dispatchPrecondition(condition: .onQueue(control))
        guard !tracks.isEmpty, reader.status == .unknown, writer.status == .unknown,
              timeRange.start.isNumeric, timeRange.duration.isNumeric,
              CMTimeCompare(timeRange.duration, .zero) > 0,
              tracks.allSatisfy({ track in
                  writer.inputs.contains { $0 === track.input }
                      && track.output.readerOutputs.allSatisfy { output in reader.outputs.contains { $0 === output } }
              }) else { complete(.failure(ExportError.invalidSetup)); return }
        guard writer.startWriting() else { complete(.failure(writer.error ?? ExportError.writerFailed)); return }
        guard reader.startReading() else { complete(.failure(reader.error ?? ExportError.readerFailed)); return }
        writer.startSession(atSourceTime: timeRange.start)
        noteActivity()
        progress(0)
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
        timer.setEventHandler { [weak self] in self?.checkForStall() }
        watchdog = timer
        timer.resume()
        for index in tracks.indices {
            tracks[index].input.requestMediaDataWhenReady(on: trackQueues[index]) { [weak self] in self?.drain(index) }
        }
    }

    nonisolated private func checkForStall() {
        dispatchPrecondition(condition: .onQueue(control))
        guard result == nil else { return }
        if reader.status == .failed {
            complete(.failure(reader.error ?? ExportError.readerFailed))
        } else if writer.status == .failed {
            complete(.failure(writer.error ?? ExportError.writerFailed))
        } else if ProcessInfo.processInfo.systemUptime - activityTime > activityLimit {
            complete(.failure(finishing ? ExportError.timedOut : ExportError.stalled))
        }
    }

    nonisolated private func trackFinished(_ index: Int) {
        dispatchPrecondition(condition: .onQueue(control))
        guard result == nil else { return }
        completedTracks.insert(index)
        guard completedTracks.count == tracks.count, !finishing else { return }
        finishing = true
        activityLimit = Self.finishLimit(duration: timeRange.duration.seconds)
        noteActivity()
        // Everything is rendered. Finishing the file has no progress of its
        // own and takes a while for a long movie.
        progress(1)
        writer.endSession(atSourceTime: CMTimeRangeGetEnd(timeRange))
        writer.finishWriting { [weak self] in
            guard let self else { return }
            self.control.async {
                if self.writer.status == .completed {
                    self.complete(.success(()))
                } else {
                    self.complete(.failure(self.writer.error ?? ExportError.writerFailed))
                }
            }
        }
    }

    nonisolated private func complete(_ result: Result<Void, Error>) {
        dispatchPrecondition(condition: .onQueue(control))
        guard self.result == nil else { return }
        self.result = result
        watchdog?.cancel()
        watchdog = nil
        shared.withLock { stopped = true }
        guard case .failure = result, started else { deliver(); return }
        // `cancelReading` must not run during a `copyNextSampleBuffer`, so
        // the reads in progress end first. The result doesn't wait for one
        // that never returns; its reader is then never touched from another
        // queue, and this closure keeps it alive (`WatchedReads`).
        let reads = DispatchGroup()
        for queue in trackQueues { queue.async(group: reads) {} }
        reads.notify(queue: control) {
            if self.reader.status == .reading { self.reader.cancelReading() }
            self.giveUpFile()
        }
        control.asyncAfter(deadline: .now() + Self.stuckReadLimit) { self.giveUpFile() }
    }

    /// Takes the file away from the writer, so that it can be written again,
    /// and delivers the result.
    nonisolated private func giveUpFile() {
        dispatchPrecondition(condition: .onQueue(control))
        guard !givesUpFile else { return }
        givesUpFile = true
        // Nothing is appended any more, also when a read ends after all. Not
        // on this queue, which never blocks on media.
        if shared.withLock({ !isAppending.contains(true) }) {
            DispatchQueue.global(qos: .userInitiated).async {
                if self.writer.status == .writing { self.writer.cancelWriting() }
                self.control.async { self.deliver() }
            }
        }
        control.asyncAfter(deadline: .now() + Self.giveUpLimit) {
            guard !self.delivered else { return }
            // The writer still has the file: nobody may start over.
            if case .failure(ExportError.stalled) = self.result { self.result = .failure(ExportError.timedOut) }
            self.deliver()
        }
    }

    nonisolated private func deliver() {
        dispatchPrecondition(condition: .onQueue(control))
        guard !delivered, let result else { return }
        delivered = true
        let callbacks = waiters
        waiters.removeAll()
        for callback in callbacks { callback.resume(with: result) }
    }

    // MARK: Track queues

    nonisolated private func drain(_ index: Int) {
        dispatchPrecondition(condition: .onQueue(trackQueues[index]))
        let track = tracks[index]
        guard !states[index].ended else { return }
        while track.input.isReadyForMoreMediaData, !isStopped {
            let step: Result<Bool, Error> = autoreleasepool {
                guard let sample = track.output.copyNextSampleBuffer() else { return .success(false) }
                var appended = false
                // Stopped during a long read: the writer may be on its way out.
                guard use(track.input, of: index, { appended = $0.append(sample) }) else { return .success(true) }
                guard appended else { return .failure(writer.error ?? ExportError.writerFailed) }
                noteActivity()
                if sample.numSamples > 0 { states[index].hasSamples = true }
                // A copied frame keeps the time it has in its own file.
                if index == progressTrack { reportProgress(at: sample.outputPresentationTimeStamp) }
                return .success(true)
            }
            switch step {
            case .success(true): continue
            case .success(false): end(index)
            case .failure(let error): control.async { self.complete(.failure(error)) }
            }
            return
        }
    }

    /// The output has no more samples: its track is complete, or the reader
    /// gave up.
    nonisolated private func end(_ index: Int) {
        states[index].ended = true
        if reader.status == .failed || reader.status == .cancelled {
            let error = reader.error ?? ExportError.readerFailed
            control.async { self.complete(.failure(error)) }
            return
        }
        guard !tracks[index].requiresSamples || states[index].hasSamples else {
            control.async { self.complete(.failure(ExportError.emptyTrack)) }
            return
        }
        guard use(tracks[index].input, of: index, { $0.markAsFinished() }) else { return }
        control.async { self.trackFinished(index) }
    }

    /// On the queue of `progressTrack`.
    nonisolated private func reportProgress(at time: CMTime) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProgress >= 0.2 else { return }
        lastProgress = now
        let elapsed = CMTimeSubtract(time, timeRange.start).seconds
        if elapsed.isFinite { progress(min(0.999, max(0, elapsed / timeRange.duration.seconds))) }
    }

    // MARK: Any queue

    nonisolated private var isStopped: Bool { shared.withLock { stopped } }
    /// Says no when the export has stopped: the writer may be on its way out.
    nonisolated private func use(_ input: AVAssetWriterInput, of index: Int, _ body: (AVAssetWriterInput) -> Void) -> Bool {
        let isAllowed = shared.withLock { () -> Bool in
            isAppending[index] = !stopped
            return !stopped
        }
        guard isAllowed else { return false }
        body(input)
        shared.withLock { isAppending[index] = false }
        return true
    }
    nonisolated private var activityTime: TimeInterval { shared.withLock { lastActivity } }
    nonisolated private func noteActivity() {
        let now = ProcessInfo.processInfo.systemUptime
        shared.withLock { lastActivity = now }
    }
}
