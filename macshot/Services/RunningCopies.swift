import AppKit

/// Other copies of this app that run beside this one. "Restart macshot"
/// starts the next copy before the last one is gone, and that one may still
/// end a take, read movies or finish an export, for minutes.
nonisolated struct RunningCopies: Sendable {
    /// Their process ids at this moment, without this one's.
    let others: @Sendable () -> Set<pid_t>

    static let system = RunningCopies(bundleID: Log.subsystem)

    init(others: @escaping @Sendable () -> Set<pid_t>) { self.others = others }

    /// The bundle id is part of the question: sooner or later the process id
    /// of a copy that is gone belongs to some other program.
    init(bundleID: String, except own: pid_t = getpid()) {
        self.init {
            Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }.map(\.processIdentifier))
                .subtracting([own])
        }
    }

    func isRunning(_ process: pid_t) -> Bool { others().contains(process) }

    /// Returns when none of `copies` runs any more, however long that takes:
    /// an export can hold one of them as long as it likes.
    func waitForExit(of copies: [pid_t], pause: @Sendable () async -> Void = { try? await Task.sleep(nanoseconds: 500_000_000) }) async {
        while !others().isDisjoint(with: copies) { await pause() }
    }
}
