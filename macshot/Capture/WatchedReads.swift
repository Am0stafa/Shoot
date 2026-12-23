import AVFoundation

/// Reads samples for a loop that would otherwise wait as long as AVFoundation
/// does.
///
/// Reading an edited film, AVFoundation now and then stops for good (macOS
/// 27.2: one film in several hundred on a busy Mac, with nothing wrong in any
/// file). `copyNextSampleBuffer` then never returns, and whoever called it
/// notices neither Cancel nor a time limit. So it is called on a queue of its
/// own, and a read that never returns is left behind there with its reader,
/// until macshot quits. Nothing may end it from outside: `cancelReading` takes
/// a reader apart under a read in progress, and the app can crash.
nonisolated final class WatchedReads: @unchecked Sendable {
    private let read: () -> CMSampleBuffer?
    private let end: () -> Void
    private let limit: TimeInterval
    private let isCancelled: () -> Bool
    private let queue = DispatchQueue(label: "macshot.watched-reads", qos: .userInitiated, autoreleaseFrequency: .workItem)
    /// Why nobody waits for the last read any more.
    private var failure: Error?

    /// - Parameters:
    ///   - limit: Longest a single read may take.
    ///   - isCancelled: Whether nobody wants the samples any more.
    ///   - end: Ends the reading, once no read is in progress.
    init(limit: TimeInterval, isCancelled: @escaping () -> Bool = { false },
         read: @escaping () -> CMSampleBuffer?, end: @escaping () -> Void) {
        self.read = read
        self.end = end
        self.limit = limit
        self.isCancelled = isCancelled
    }

    convenience init(_ output: AVAssetReaderOutput, of reader: AVAssetReader, limit: TimeInterval,
                     isCancelled: @escaping () -> Bool = { false }) {
        self.init(limit: limit, isCancelled: isCancelled, read: { output.copyNextSampleBuffer() }, end: { reader.cancelReading() })
    }

    deinit {
        let work = Work(run: end)
        queue.async { work.run() }
    }

    /// The next sample. Nil after the last one and when the reader failed,
    /// which its `status` tells apart.
    func next() throws -> CMSampleBuffer? {
        if let failure { throw failure }
        let sample = Sample(), work = Work(run: { [read] in sample.buffer = read() })
        let done = DispatchSemaphore(value: 0), start = ProcessInfo.processInfo.systemUptime
        queue.async {
            work.run()
            done.signal()
        }
        while done.wait(timeout: .now() + 0.25) == .timedOut {
            let waited = ProcessInfo.processInfo.systemUptime - start
            // Cancelled, a read that gets somewhere has the time to end.
            if waited > MediaExportPump.stuckReadLimit, isCancelled() {
                failure = CancellationError()
            } else if waited > limit {
                failure = MediaExportPump.ExportError.stalled
            }
            if let failure { throw failure }
        }
        return sample.buffer
    }

    /// Handed from the queue to whoever waits, never used by both at once.
    private final class Sample: @unchecked Sendable { var buffer: CMSampleBuffer? }
    private struct Work: @unchecked Sendable { let run: () -> Void }
}
