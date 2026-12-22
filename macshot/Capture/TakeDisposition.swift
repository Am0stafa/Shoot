import Foundation

/// What the user can do to the running take. The recording controls, the menu
/// bar, the take shortcuts and macshot:// links all end up here, so none of
/// them can behave differently.
nonisolated enum TakeAction: CaseIterable, Equatable, Sendable {
    case stop, pause, resume, togglePause, restart, discard

    /// Whether the action makes sense for the take right now. Until the first
    /// frame is recorded there is nothing to pause or start over; the take
    /// can only be called off.
    func isAvailable(hasStarted: Bool, isPaused: Bool) -> Bool {
        switch self {
        case .stop, .discard: return true
        case .togglePause, .restart: return hasStarted
        case .pause: return hasStarted && !isPaused
        case .resume: return hasStarted && isPaused
        }
    }

    /// The macshot:// link that asks for the action.
    var urlAction: String {
        switch self {
        case .stop: return "stop-recording"
        case .pause: return "pause-recording"
        case .resume: return "resume-recording"
        case .togglePause: return "toggle-pause-recording"
        case .restart: return "restart-recording"
        case .discard: return "discard-recording"
        }
    }

    init?(urlAction: String) {
        guard let action = Self.allCases.first(where: { $0.urlAction == urlAction }) else { return nil }
        self = action
    }
}

/// What becomes of a take once its movie is finalized. The latest request
/// decides: Stop pressed right after Discard keeps the take.
nonisolated enum TakeDisposition: Equatable, Sendable {
    /// Hand the movie to the user.
    case deliver
    /// Move the take to the Trash.
    case discard
    /// Move the take to the Trash and record the same area again.
    case restart

    /// What follows the end of the take.
    struct Ending: Equatable, Sendable {
        var delivers = false
        var movesToTrash = false
        var recordsAgain = false
    }

    /// Quitting never starts another take, and leaves a take the user didn't
    /// give up for the next launch to offer.
    func ending(quitting: Bool) -> Ending {
        switch self {
        case .deliver: return Ending(delivers: !quitting)
        case .discard: return Ending(movesToTrash: true)
        case .restart: return Ending(movesToTrash: true, recordsAgain: !quitting)
        }
    }

    /// Recorded seconds after which a click on Discard in the recording
    /// controls asks for a second one: past this, a slip costs real work.
    static let longTakeSeconds = 30

    static func discardNeedsConfirmation(recordedSeconds: Int) -> Bool {
        recordedSeconds > longTakeSeconds
    }
}

/// When the finished movie of a take reaches the user. Until it does, every
/// launch offers the take (`RecordingSessionStore.Status.undelivered`).
nonisolated enum TakeDelivery: Equatable, Sendable {
    case now
    /// Something has to be done with it first, such as merging its audio, and
    /// `RecordingEngine.confirmDelivery` says when it is over.
    case onceConfirmed
    /// There is no finished movie, or macshot is quitting and hands nothing
    /// over any more, whatever the take was waiting for.
    case never

    init(isFinished: Bool, isQuitting: Bool, awaitsConfirmation: Bool) {
        if !isFinished || isQuitting {
            self = .never
        } else {
            self = awaitsConfirmation ? .onceConfirmed : .now
        }
    }
}

/// The one way a take leaves the recording library: the user discarded or
/// restarted it, and its whole folder goes to the Trash, where it can be put
/// back. Nothing here deletes.
nonisolated enum RecordingTrash {
    enum TrashError: LocalizedError {
        case notATake
        var errorDescription: String? { "It is not a take in the recordings folder." }
    }

    /// Moves the take in `folder` to the Trash. False when there is no folder
    /// to move: a take that recorded nothing leaves none.
    static func moveTake(at folder: URL, root: URL = RecordingSessionStore.rootURL,
                         trash: (URL) throws -> Void = {
                             try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                         }) throws -> Bool {
        guard isTake(folder, root: root) else { throw TrashError.notATake }
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        try trash(folder)
        return true
    }

    /// A take's folder sits directly in the recording library and is named by
    /// a UUID. The library itself, anything deeper, anything elsewhere and a
    /// link that leads elsewhere are never a take.
    static func isTake(_ folder: URL, root: URL = RecordingSessionStore.rootURL) -> Bool {
        guard RecordingSessionStore.owns(folder, root: root),
              UUID(uuidString: folder.lastPathComponent) != nil else { return false }
        let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
        return resolved.lastPathComponent == folder.lastPathComponent
            && resolved.deletingLastPathComponent().path == root.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
