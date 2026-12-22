import Foundation

/// What a take keeps out, as its controls tell it.
nonisolated struct TakeExclusionState: Equatable, Sendable {
    /// The never-recorded apps that run, by name.
    var hiddenApps: [String] = []
    /// Something that should stay out can't be left out.
    var warning: String?

    /// - Parameters:
    ///   - blockingApps: See `BlockedTake`.
    ///   - withholdsWindow: A window of macshot's that opened during the take
    ///     can't be left out of it, so it isn't shown.
    ///   - audibleApps: Never-recorded apps that run without being listed among
    ///     what can be recorded. `RecordingFrameGate` keeps their windows out
    ///     of the picture, but no sound can be told from another.
    ///   - showsNotifications: Banners should be hidden, but macOS doesn't run
    ///     the app that is known to show them.
    init(hiddenApps: [String] = [], blockingApps: [String] = [], withholdsWindow: Bool = false,
         audibleApps: [String] = [], showsNotifications: Bool = false) {
        self.hiddenApps = hiddenApps
        if !blockingApps.isEmpty {
            warning = String(format: L("Paused: %@ can't be left out of the recording. Hide it, then resume."), Self.quoted(blockingApps))
        } else if withholdsWindow {
            warning = L("The new window can't be left out of the recording. It opens when the recording ends.")
        } else if !audibleApps.isEmpty {
            warning = String(format: L("The sound of %@ can be in this recording."), Self.quoted(audibleApps))
        } else if showsNotifications {
            warning = L("Notification banners can be in this recording.")
        }
    }

    /// “Mail”, “Messages”
    static func quoted(_ apps: [String]) -> String {
        apps.map { "“\($0)”" }.joined(separator: ", ")
    }
}

/// A never-recorded app is in the recorded area and no filter leaves it out.
/// `RecordingFrameGate` has held every frame back since, so a take that went
/// on would be a still picture.
nonisolated enum BlockedTake: Equatable, Sendable {
    /// What was recorded is kept. The user hides the app and goes on.
    case pause
    /// Nothing was recorded, so there is nothing to go on with.
    case end
    /// The user has paused the take: nothing is being recorded anyway.
    case wait

    static func next(hasStarted: Bool, isPaused: Bool) -> BlockedTake {
        if isPaused { return .wait }
        return hasStarted ? .pause : .end
    }

    nonisolated struct NeverStarted: LocalizedError, Equatable {
        let apps: [String]
        var errorDescription: String? {
            String(format: L("%@ can't be left out of the recording. Quit it or try again."), TakeExclusionState.quoted(apps))
        }
    }
}
