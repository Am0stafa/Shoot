import Foundation

/// Where a request about the running take came from. It makes a difference
/// only when the request would throw a long take away.
nonisolated enum TakeActionSource: CaseIterable, Equatable, Sendable {
    /// A button of the recording controls, or a row of the menu bar's menu.
    case click
    /// The row that menu keeps behind Restart and Discard once the take is
    /// long: the second click, on words that say what it does.
    case secondClick
    case shortcut
    /// A macshot:// link. Any app can open one, and so can any web page the
    /// user allows to, so it never counts as the user's word.
    case link
}

/// Restart and Discard move the take to the Trash. Past `longTakeSeconds` a
/// slip costs real work, so they ask first and wait a moment for an answer
/// that only the user can give.
nonisolated struct TakeConfirmation: Equatable, Sendable {
    /// Recorded seconds up to which a take is given up at once.
    static let longTakeSeconds = 30

    struct Question: Equatable, Sendable {
        /// `.restart` or `.discard`.
        let action: TakeAction
        let source: TakeActionSource
        fileprivate let expires: TimeInterval
    }

    enum Decision: Equatable, Sendable { case perform, ask, ignore }

    private(set) var question: Question?
    /// How long a question waits for its answer.
    let patience: TimeInterval

    init(patience: TimeInterval = 4) { self.patience = patience }

    static func isNeeded(for action: TakeAction, recordedSeconds: TimeInterval) -> Bool {
        action.givesUpTake && recordedSeconds > TimeInterval(longTakeSeconds)
    }

    /// What a request comes to, and the question it leaves or takes back.
    /// - Parameter showsControls: Whether the recording controls are on
    ///   screen. They are the only place where a link may ask.
    mutating func decide(_ action: TakeAction, from source: TakeActionSource, recordedSeconds: TimeInterval,
                         showsControls: Bool, at now: TimeInterval) -> Decision {
        if let pending = question, now >= pending.expires { question = nil }
        guard Self.isNeeded(for: action, recordedSeconds: recordedSeconds), !answers(source, for: action) else {
            // Doing anything else takes the question back.
            question = nil
            return .perform
        }
        // A link leaves a question that is already up alone, and its time too:
        // a page that keeps opening links must not hold it there.
        if source == .link, question != nil || !showsControls { return .ignore }
        question = Question(action: action, source: source, expires: now + patience)
        return .ask
    }

    mutating func withdraw() { question = nil }

    private func answers(_ source: TakeActionSource, for action: TakeAction) -> Bool {
        let asked = question.flatMap { $0.action == action ? $0.source : nil }
        switch source {
        case .secondClick: return true
        case .click: return asked != nil
        // After a link asked, the user has pressed the shortcut only once.
        case .shortcut: return asked != nil && asked != .link
        case .link: return false
        }
    }
}

extension TakeConfirmation.Question {
    /// Stands in for the elapsed time while the question is up.
    @MainActor var title: String { action == .restart ? L("Restart?") : L("Discard?") }

    /// How to answer it.
    @MainActor var instruction: String {
        switch (source, action) {
        case (.shortcut, .restart): return L("Press the shortcut again to move this recording to the Trash and start over.")
        case (.shortcut, _): return L("Press the shortcut again to move this recording to the Trash.")
        case (_, .restart): return L("Click again to move this recording to the Trash and start over.")
        default: return L("Click again to move this recording to the Trash.")
        }
    }
}

/// Lets requests about the take through, or puts a question up and takes it
/// back when nobody answers.
@MainActor
final class TakeGuard {
    private var confirmation: TakeConfirmation
    private var timer: Timer?
    private let show: (TakeConfirmation.Question?) -> Void

    init(patience: TimeInterval = 4, show: @escaping (TakeConfirmation.Question?) -> Void) {
        confirmation = TakeConfirmation(patience: patience)
        self.show = show
    }

    /// Whether to carry the request out now.
    func allows(_ action: TakeAction, from source: TakeActionSource, recordedSeconds: TimeInterval,
                showsControls: Bool) -> Bool {
        let before = confirmation.question
        let decision = confirmation.decide(action, from: source, recordedSeconds: recordedSeconds,
                                           showsControls: showsControls, at: ProcessInfo.processInfo.systemUptime)
        if confirmation.question != before { questionChanged() }
        return decision == .perform
    }

    private func questionChanged() {
        timer?.invalidate()
        timer = nil
        show(confirmation.question)
        guard confirmation.question != nil else { return }
        let timer = Timer(timeInterval: confirmation.patience, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.confirmation.withdraw()
                self?.questionChanged()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
