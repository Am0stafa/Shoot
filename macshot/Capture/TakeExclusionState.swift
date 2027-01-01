import Foundation

/// What a take keeps out, as its controls tell it.
nonisolated struct TakeExclusionState: Equatable, Sendable {
    /// Something that should stay out of the take can't be left out of it.
    nonisolated enum Warning: Equatable, Sendable {
        /// These apps are in the recorded area, so the take is paused
        /// (`BlockedTake`).
        case blocked([String])
        /// A window of macshot's that opened during the take. It isn't shown.
        case withheldWindow
        /// Never-recorded apps that run without being listed among what can be
        /// recorded. `RecordingFrameGate` keeps their windows out of the
        /// picture, but no sound can be told from another.
        case audible([String])
        /// Banners. macOS doesn't run the app that is known to show them.
        case notifications

        /// For the recording bar, which no recording shows.
        @MainActor var text: String {
            switch self {
            case .blocked(let apps):
                return String(format: L("Paused: %@ can't be left out of the recording. Hide it, then resume."),
                              TakeExclusionState.quoted(apps))
            case .withheldWindow:
                return L("The new window can't be left out of the recording. It opens when the recording ends.")
            case .audible(let apps):
                return String(format: L("The sound of %@ can be in this recording."), TakeExclusionState.quoted(apps))
            case .notifications:
                return L("Notification banners can be in this recording.")
            }
        }

        /// For the menu bar, which a recording can show: an app that should
        /// stay out isn't named there, unless the take is paused.
        @MainActor var menuBarText: String {
            if case .audible = self { return L("The sound of a hidden app can be in this recording.") }
            return text
        }

        /// It waits for the user to do something about it.
        var isPending: Bool {
            if case .blocked = self { return true }
            return false
        }
    }

    /// The never-recorded apps that run, by name.
    var hiddenApps: [String] = []
    /// The most urgent one, if there is any.
    var warning: Warning?

    /// “Mail”, “Messages”, in the quotation marks of the app's language.
    @MainActor
    static func quoted(_ apps: [String]) -> String {
        apps.map { String(format: L("“%@”"), $0) }.joined(separator: ", ")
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
        let errorDescription: String?

        @MainActor
        init(apps: [String]) {
            errorDescription = String(format: L("%@ can't be left out of the recording. Quit it or try again."),
                                      TakeExclusionState.quoted(apps))
        }
    }
}
