import Foundation

/// The optional clean-up: takes older than the user says go to the Trash. It
/// is off until the user turns it on in Settings, and the Trash is all it
/// ever uses.
nonisolated enum RecordingCleanup {
    struct Settings: Equatable, Sendable {
        var isOn = false
        var days = 30
        /// Whether takes with edits made in Studio may go too.
        var includesEdited = false

        static let isOnKey = "recordingCleanupEnabled"
        static let daysKey = "recordingCleanupDays"
        static let includesEditedKey = "recordingCleanupIncludesEdited"
        static let keys = [isOnKey, daysKey, includesEditedKey]
        static let dayChoices = [7, 14, 30, 60, 90, 180, 365]

        static func stored(in defaults: UserDefaults = .standard) -> Settings {
            var settings = Settings()
            settings.isOn = defaults.bool(forKey: isOnKey)
            // Anything unexpected means the longer wait, never a shorter one.
            let days = defaults.object(forKey: daysKey) as? Int ?? settings.days
            settings.days = dayChoices.contains(days) ? days : max(settings.days, min(days, 3650))
            settings.includesEdited = defaults.bool(forKey: includesEditedKey)
            return settings
        }

        func store(in defaults: UserDefaults = .standard) {
            defaults.set(isOn, forKey: Self.isOnKey)
            defaults.set(days, forKey: Self.daysKey)
            defaults.set(includesEdited, forKey: Self.includesEditedKey)
        }
    }

    /// The takes the clean-up would move now. Only a take that ended as it
    /// should, that the user never named and that nothing uses is ever among
    /// them, and never one it moved before: the user put that one back. The
    /// days count from the last edit when there is one.
    static func due(_ takes: [RecordedTake], now: Date, settings: Settings, isInUse: (RecordedTake) -> Bool = { _ in false }) -> [RecordedTake] {
        guard settings.isOn, settings.days > 0 else { return [] }
        let limit = now.addingTimeInterval(-Double(settings.days) * 24 * 60 * 60)
        return takes.filter { take in
            guard take.state == .ready, take.status == RecordingSessionStore.Status.complete, !take.isNamed, take.cleanedUpAt == nil,
                  let recorded = take.createdAt, settings.includesEdited || !take.hasEdits else { return false }
            return max(recorded, take.editedAt ?? recorded) < limit && !isInUse(take)
        }
    }

    /// What a run did.
    struct Outcome: Equatable, Sendable {
        var moved = 0
        var byteCount: Int64 = 0
        /// Takes that couldn't be moved, and why the last of them couldn't.
        var failed = 0
        var problem: String?
    }
}

/// Runs the clean-up after launch and once a day while macshot stays open.
@MainActor
final class RecordingCleanupRunner {
    static let shared = RecordingCleanupRunner()

    /// Tells the user what was moved.
    var report: (RecordingCleanup.Outcome) -> Void = { _ in }

    private let root: URL
    private let defaults: UserDefaults
    private let trash: TakeRemoval.Trash?
    private var lastRun: Date?
    private var isRunning = false
    private var timer: Timer?

    init(root: URL = RecordingSessionStore.rootURL, defaults: UserDefaults = .standard, trash: TakeRemoval.Trash? = nil) {
        self.root = root
        self.defaults = defaults
        self.trash = trash
    }

    /// The first look comes a little after launch: unfinished takes are
    /// recovered first, and starting up shouldn't wait for this.
    func start() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runIfDue() }
        }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.runIfDue() }
    }

    private func runIfDue() {
        // The clock may have been set back.
        if let lastRun, abs(lastRun.timeIntervalSinceNow) < 24 * 60 * 60 - 60 { return }
        Task { await run() }
    }

    /// What it would move with `settings`, without moving anything.
    func preview(_ settings: RecordingCleanup.Settings) async -> [RecordedTake] {
        let takes = await takes()
        return RecordingCleanup.due(takes, now: Date(), settings: settings, isInUse: Self.isInUse)
    }

    func run() async {
        guard RecordingCleanup.Settings.stored(in: defaults).isOn, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        lastRun = Date()
        var outcome = RecordingCleanup.Outcome()
        for take in await preview(.stored(in: defaults)) {
            // The user may have turned it off while it runs, or named, edited
            // or opened a take that is next.
            guard RecordingCleanup.Settings.stored(in: defaults).isOn else { break }
            let current = RecordingLibraryScan.take(in: take.folder)
            guard !RecordingCleanup.due([current], now: Date(), settings: .stored(in: defaults), isInUse: Self.isInUse).isEmpty else { continue }
            do {
                try move(take.folder)
                outcome.moved += 1
                outcome.byteCount += take.byteCount
            } catch is TakeRemoval.InUse { continue } catch {
                outcome.failed += 1
                outcome.problem = error.localizedDescription
            }
            await Task.yield()
        }
        if outcome != RecordingCleanup.Outcome() { report(outcome) }
    }

    /// Writes into the take that the clean-up moved it, and then does. It is
    /// what keeps the take from being moved again after the user put it back,
    /// so without it the take stays.
    private func move(_ folder: URL) throws {
        try RecordingSessionStore.setCleanedUp(Date(), in: folder)
        do { try TakeRemoval.moveToTrash(folder, root: root, trash: trash) } catch {
            try? RecordingSessionStore.setCleanedUp(nil, in: folder)
            throw error
        }
    }

    private func takes() async -> [RecordedTake] {
        let root = root
        return (try? await MediaExportIO.perform {
            TakeReadingJournal.settle(in: root)
            return try RecordingLibraryScan.takes(in: root)
        }) ?? []
    }

    /// Unlike the user, it also leaves a take alone whose movie is on the
    /// clipboard: it wouldn't paste any more.
    private static func isInUse(_ take: RecordedTake) -> Bool {
        TakeRemoval.use(of: take.folder) != nil || ClipboardFile.isIn(take.folder)
    }
}
