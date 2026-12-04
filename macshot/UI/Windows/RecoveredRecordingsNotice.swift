import AppKit

/// Offers, once, the takes that a crash, a force quit or a power loss cut
/// short (see `RecordingRecovery`): one non-activating notice with Open and
/// Show in Finder. The takes stay where they are in the recording library.
@MainActor
enum RecoveredRecordingsNotice {
    private static var toast: UploadToastController?

    /// Scans the recording library off the main thread and shows the notice
    /// if anything was recovered.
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
            guard !takes.isEmpty else { return }
            show(takes)
        }
    }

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

    private static func show(_ takes: [RecordingRecovery.Take]) {
        guard let newest = takes.max(by: { $0.createdAt < $1.createdAt }),
              let message = message(for: takes) else { return }
        toast?.dismiss()
        let notice = UploadToastController()
        toast = notice
        notice.onDismiss = { [weak notice] in
            if let notice, toast === notice { toast = nil }
        }
        let movies = takes.map(\.mediaURL)
        notice.showNotice(message, actions: [
            .init(title: L("Open")) {
                VideoEditorWindowController.open(url: newest.mediaURL, deleteOnClose: false)
            },
            .init(title: L("Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting(movies)
            },
        ])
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
