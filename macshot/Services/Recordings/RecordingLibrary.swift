import Foundation

/// The takes in the recordings folder, for the window that lists them. It
/// reads the folder on a queue of its own and follows its changes, such as a
/// take that ends while the window is open.
@MainActor
final class RecordingLibrary {
    private(set) var takes: [RecordedTake] = []
    /// Whether the folder was read at least once.
    private(set) var isLoaded = false
    /// Why the folder can't be read.
    private(set) var problem: Error?
    var onChange: () -> Void = {}

    let root: URL
    private let launch: Date
    private let queue = DispatchQueue(label: "macshot.recordings-library", qos: .userInitiated)
    private var watcher: FolderWatcher?
    private var isReading = false
    private var needsAnotherLook = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameter launch: When this macshot started (`RecordingLibraryScan`).
    init(root: URL = RecordingSessionStore.rootURL, launchedAt launch: Date) {
        self.root = root
        self.launch = launch
    }

    var byteCount: Int64 { takes.reduce(0) { $0 + $1.byteCount } }

    func take(_ id: RecordedTake.ID) -> RecordedTake? { takes.first { $0.id == id } }

    /// Follows the folder from now on. Called again, it only takes a look.
    func start() {
        // Every second at most: the folder of a running take changes all the time.
        if watcher == nil {
            watcher = FolderWatcher(root) { [weak self] in Task { @MainActor [weak self] in self?.refresh() } }
        }
        refresh()
    }

    func stop() { watcher = nil }

    /// Reads the folder again. Changes during a look lead to one more.
    func refresh() {
        guard !isReading else {
            needsAnotherLook = true
            return
        }
        isReading = true
        let root = root, launch = launch
        queue.async { [weak self] in
            TakeReadingJournal.settle(in: root)
            let result = Result { try RecordingLibraryScan.takes(in: root, launchedAt: launch) }
            Task { @MainActor [weak self] in self?.finish(result) }
        }
    }

    /// Returns when everything that changed until now is in `takes`.
    func refreshed() async {
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            refresh()
        }
    }

    private func finish(_ result: Result<[RecordedTake], Error>) {
        isReading = false
        let before = (takes, isLoaded, problem?.localizedDescription)
        switch result {
        case .success(let takes): (self.takes, problem) = (takes, nil)
        // What was there a moment ago may be gone: an old list would lie.
        case .failure(let error): (takes, problem) = ([], error)
        }
        isLoaded = true
        if before != (takes, isLoaded, problem?.localizedDescription) { onChange() }
        guard !needsAnotherLook else {
            needsAnotherLook = false
            refresh()
            return
        }
        let waiters = waiters
        self.waiters = []
        waiters.forEach { $0.resume() }
    }
}
