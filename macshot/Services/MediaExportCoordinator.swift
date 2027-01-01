import Foundation
import os

/// A cancellation request and publication compete for one lock. Once atomic
/// publication begins, Cancel cannot report a saved file as cancelled.
final class MediaExportCancellation: @unchecked Sendable {
    private enum State: Sendable { case running, cancelled, publishing, finished }
    private let lock = NSLock()
    nonisolated(unsafe) private var state: State = .running

    nonisolated init() {}
    nonisolated var canCancel: Bool {
        lock.lock(); defer { lock.unlock() }
        if case .running = state { return true }
        return false
    }
    nonisolated var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        if case .cancelled = state { return true }
        return false
    }
    @discardableResult nonisolated func cancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard case .running = state else { return false }
        state = .cancelled
        return true
    }
    nonisolated func check() throws {
        if isCancelled { throw CancellationError() }
    }
    nonisolated func beginPublication() throws {
        lock.lock(); defer { lock.unlock() }
        if case .cancelled = state { throw CancellationError() }
        guard case .running = state else { throw CocoaError(.fileWriteUnknown) }
        state = .publishing
    }
    nonisolated fileprivate func finish() {
        lock.lock(); state = .finished; lock.unlock()
    }
}

/// Where a running job says how far it is, from any queue.
struct MediaExportReport: Sendable {
    fileprivate enum Event: Sendable { case progress(Double), restart(status: String, frames: Int?) }
    fileprivate let send: @Sendable (Event) -> Void

    /// - Parameter fraction: The share that is done. 1 means only finishing
    ///   and publishing the file is left.
    nonisolated func callAsFunction(_ fraction: Double) { send(.progress(fraction)) }
    /// The work starts over, for the reason `status` gives.
    nonisolated func restart(status: String, frames: Int?) { send(.restart(status: status, frames: frames)) }
}

/// App-owned tasks outlive their editor. Completion runs before an idle waiter
/// is resumed, so a completion that starts follow-up work cannot create a false
/// idle interval during application termination.
@MainActor
final class MediaExportCoordinator {
    static let shared = MediaExportCoordinator()

    final class Job {
        let id = UUID()
        let title: String
        private(set) var status: String
        let cancellation = MediaExportCancellation()
        private(set) var progress: Double?
        private var pace: MediaExportPace
        private(set) var isCancelling = false
        private(set) var isFinished = false
        private var observers: [() -> Void] = []
        fileprivate var task: Task<Void, Never>?

        fileprivate init(title: String, status: String, frames: Int?) {
            self.title = title
            self.status = status
            pace = MediaExportPace(frames: frames)
        }
        var canCancel: Bool { !isFinished && cancellation.canCancel }

        /// What the job is doing, for every place that shows it. It never
        /// says 100%: the file isn't in place before the job has finished,
        /// and the last step has a name.
        var statusText: String {
            if isCancelling { return L("Cancelling...") }
            guard let progress else { return status }
            return progress < 1 ? status + " \(min(99, Int(progress * 100)))%" : L("Finishing file…")
        }
        /// "118 fps  ·  About 25 s left", once that is known.
        var paceText: String? { isRendering ? pace.text : nil }
        /// "About 25 s left" alone, where there is less room.
        var timeLeftText: String? { isRendering ? pace.secondsLeft.map(MediaExportPace.timeLeft) : nil }
        private var isRendering: Bool { !isCancelling && !isFinished && (progress ?? 1) < 1 }

        /// Calls `change` whenever something above changed, for the last time
        /// when the job has finished. It must hold its owner weakly.
        func observe(_ change: @escaping () -> Void) { observers.append(change) }
        private func changed() { for observer in observers { observer() } }

        func cancel() {
            guard cancellation.cancel() else { changed(); return }
            isCancelling = true
            task?.cancel()
            changed()
        }

        fileprivate func receive(_ event: MediaExportReport.Event, at time: TimeInterval) {
            guard !isFinished, !isCancelling else { return }
            switch event {
            case .progress(let value):
                guard value.isFinite else { return }
                let reached = max(progress ?? 0, max(0, min(1, value)))
                progress = reached
                pace.record(reached, at: time)
            case .restart(let status, let frames):
                self.status = status
                progress = 0
                pace = MediaExportPace(frames: frames)
            }
            changed()
        }

        fileprivate func finish() {
            isFinished = true
            task = nil
            cancellation.finish()
            changed()
            observers = []
        }
    }

    private var jobs: [UUID: Job] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    var hasActiveJobs: Bool { !jobs.isEmpty }
    var activeCount: Int { jobs.count }

    @discardableResult
    func start(title: String, status: String,
               operation: @escaping @MainActor (MediaExportCancellation, @escaping @Sendable (Double) -> Void) async throws -> Void,
               completion: @escaping @MainActor (Result<Void, Error>) -> Void) -> Job {
        start(title: title, status: status, frames: nil,
              operation: { cancellation, report in try await operation(cancellation) { report($0) } }, completion: completion)
    }

    /// - Parameter frames: How many frames the file gets, to show how many are
    ///   written per second; nil when nothing counts them.
    @discardableResult
    func start(title: String, status: String, frames: Int?,
               operation: @escaping @MainActor (MediaExportCancellation, MediaExportReport) async throws -> Void,
               completion: @escaping @MainActor (Result<Void, Error>) -> Void) -> Job {
        let job = Job(title: title, status: status, frames: frames)
        jobs[job.id] = job
        let report = MediaExportReport { [weak job] event in
            let time = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { job?.receive(event, at: time) }
        }
        job.task = Task {
            let result: Result<Void, Error>
            do {
                try job.cancellation.check()
                try await operation(job.cancellation, report)
                result = .success(())
            } catch {
                result = .failure(job.cancellation.isCancelled ? CancellationError() : error)
                if !job.cancellation.isCancelled { Log.export.error("A file was not written: \(Log.describe(error), privacy: .public)") }
            }
            job.finish()
            completion(result)
            jobs.removeValue(forKey: job.id)
            if jobs.isEmpty {
                let waiters = idleWaiters
                idleWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
        return job
    }

    func waitUntilIdle() async {
        guard !jobs.isEmpty else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }
}

/// Await actual completion of worker I/O even after cancellation. Returning
/// early would release file/directory leases while that worker still uses them.
enum MediaExportIO {
    nonisolated static func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
