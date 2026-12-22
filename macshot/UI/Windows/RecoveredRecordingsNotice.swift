import AppKit

/// Offers the takes that never reached the user (see `RecordingRecovery`):
/// one non-activating notice with Open and Show in Finder. The takes stay
/// where they are in the recording library.
///
/// The notice is never in a capture: it hides while macshot captures or
/// records (`setHidden`), and a scan that finishes meanwhile waits for the
/// capture to end. It hides the same way while the failure toast is up, so it
/// never covers a failure. It leaves after `visibleDuration` on screen. Only
/// an answer (Open, Show in Finder, or a click on the notice) retires its
/// takes, so an unanswered notice returns at the next launch.
@MainActor
enum RecoveredRecordingsNotice {
    /// Seconds on screen before an unanswered notice leaves. The GUI probe
    /// shortens it.
    static var visibleDuration: TimeInterval = 60

    private static var toast: UploadToastController?
    /// What the notice on screen offers.
    private static var shownTakes: [RecordingRecovery.Take] = []
    /// Takes found while the notice was hidden, shown once it may appear.
    private static var waitingTakes: [RecordingRecovery.Take]?
    private(set) static var isHidden = false

    /// The notice's panel while it is up.
    static var panel: NSPanel? { toast?.panel }

    /// Scans the recording library off the main thread and offers whatever
    /// was found.
    ///
    /// - Parameters:
    ///   - cutoff: This launch's time: takes started since are never touched.
    ///   - otherInstances: Instances still running. A replacement started by
    ///     Restart overlaps the outgoing instance, which may still be finishing
    ///     a take of its own; the scan waits for it to exit.
    static func offer(createdBefore cutoff: Date, afterExitOf otherInstances: [pid_t]) {
        Task {
            guard await waitForExit(of: otherInstances) else { return }
            let takes = await Task.detached(priority: .utility) {
                await RecordingRecovery.scan(createdBefore: cutoff)
            }.value
            present(takes)
        }
    }

    /// Shows the notice for `takes` now, or once it may appear (see `setHidden`).
    static func present(_ takes: [RecordingRecovery.Take]) {
        guard !takes.isEmpty else { return }
        if isHidden { waitingTakes = takes } else { show(takes) }
    }

    /// Hides the notice while macshot captures the screen or records, or while
    /// the failure toast is up, and brings it back (or shows one that waited)
    /// once that is over.
    static func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        toast?.setTemporarilyHidden(hidden)
        if !hidden, let takes = waitingTakes {
            waitingTakes = nil
            show(takes)
        }
    }

    /// The user opened the take in `folder` from the Recordings window, which
    /// answers for it like the notice's own buttons.
    static func takeWasOpened(_ folder: URL) {
        withdraw(folder)
        Task.detached(priority: .utility) { RecordingRecovery.acknowledge(takeIn: folder) }
    }

    /// Takes the take in `folder` off the notice: it was opened, or it is in
    /// the Trash and Open would lead nowhere. The others stay on offer.
    static func withdraw(_ folder: URL) {
        let offered = offered
        let left = offered.filter { $0.directoryURL.lastPathComponent != folder.lastPathComponent }
        guard left.count < offered.count else { return }
        (waitingTakes, shownTakes) = (nil, [])
        toast?.dismiss()
        // Again hidden while macshot captures or records.
        present(left)
    }

    /// What is on offer: on screen, or waiting until the notice may appear.
    static var offered: [RecordingRecovery.Take] { waitingTakes ?? (toast == nil ? [] : shownTakes) }

    /// "Recovered an unfinished recording from <date>." For several takes it
    /// gives the count and the newest one's date, which Open opens.
    static func message(for takes: [RecordingRecovery.Take], locale: Locale? = nil) -> String? {
        guard let newest = takes.max(by: { $0.createdAt < $1.createdAt }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale ?? appLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let date = formatter.string(from: newest.createdAt)
        return takes.count == 1
            ? String(format: L("Recovered an unfinished recording from %@."), date)
            : String(format: L("Recovered %d unfinished recordings. The newest is from %@."), takes.count, date)
    }

    /// What Show in Finder selects: a single take's movie, or else the take
    /// folders. Those share the library folder, so Finder opens one window
    /// for them instead of one per take.
    static func finderSelection(for takes: [RecordingRecovery.Take]) -> [URL] {
        takes.count == 1 ? takes.map(\.mediaURL) : takes.map(\.directoryURL)
    }

    private static func show(_ takes: [RecordingRecovery.Take]) {
        guard let newest = takes.max(by: { $0.createdAt < $1.createdAt }),
              let message = message(for: takes) else { return }
        toast?.dismiss()
        let notice = UploadToastController()
        toast = notice
        shownTakes = takes
        notice.onDismiss = { [weak notice] in
            if let notice, toast === notice { toast = nil }
        }
        let selection = finderSelection(for: takes)
        notice.showNotice(message, actions: [
            .init(title: L("Open")) {
                acknowledge(takes)
                VideoEditorWindowController.open(url: newest.mediaURL, deleteOnClose: false)
            },
            .init(title: L("Show in Finder")) {
                acknowledge(takes)
                NSWorkspace.shared.activateFileViewerSelecting(selection)
            },
        ], dismissAfter: visibleDuration, onClickAway: { acknowledge(takes) })
    }

    /// The user answered the notice: its takes are not offered again.
    private static func acknowledge(_ takes: [RecordingRecovery.Take]) {
        Task.detached(priority: .utility) { RecordingRecovery.acknowledge(takes) }
    }

    /// Dates follow the language macshot is shown in.
    private static var appLocale: Locale {
        let manager = LanguageManager.shared
        return manager.currentLanguage == "system" ? .autoupdatingCurrent : Locale(identifier: manager.resolvedLanguage)
    }

    private static func waitForExit(of instances: [pid_t], timeout: TimeInterval = 60) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while instances.contains(where: isRunning) {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return true
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !app.isTerminated
    }
}
