import Foundation

/// The failure toast is one slot shared by failures and notices.
///
/// A failure (a capture that wasn't saved, a recording that produced nothing,
/// an export that failed) goes up at once and replaces whatever is showing, as
/// it always has. A notice (a macshot:// link that was ignored, a shortcut
/// macOS refused) costs the user nothing, so it never covers a failure: it
/// waits until the toast is gone, and a notice a failure pushes off the screen
/// waits to come back. A waiting notice is worded when it goes up, so it can
/// say nothing (nil) once what it was about has been fixed.
struct FailureToastQueue {
    enum Kind: Equatable { case failure, notice }

    /// A notice's text, asked for when it goes up; nil drops it.
    typealias Notice = () -> String?

    /// What the toast shows now, if anything.
    private(set) var showing: Kind?
    private var showingNotice: Notice?
    private var waiting: [Notice] = []

    /// Notices waiting for the toast.
    var waitingCount: Int { waiting.count }

    /// A failure goes up now, replacing whatever is showing.
    mutating func postFailure() {
        if showing == .notice, let notice = showingNotice {
            waiting.insert(notice, at: 0)
        }
        showing = .failure
        showingNotice = nil
    }

    /// The text to put up for `notice` now, or nil when it waits behind the
    /// toast that is showing (or has nothing to say).
    mutating func postNotice(_ notice: @escaping Notice) -> String? {
        guard showing == nil else {
            waiting.append(notice)
            return nil
        }
        return putUp(notice)
    }

    /// The toast went away (it timed out or was clicked). Returns the text of
    /// the next waiting notice to put up, if any.
    mutating func toastDidGoAway() -> String? {
        showing = nil
        showingNotice = nil
        while !waiting.isEmpty {
            if let text = putUp(waiting.removeFirst()) { return text }
        }
        return nil
    }

    private mutating func putUp(_ notice: @escaping Notice) -> String? {
        guard let text = notice() else { return nil }
        showing = .notice
        showingNotice = notice
        return text
    }
}

/// Which toasts are off screen for now. Every toast sits at the top centre
/// of the screen, so they take turns:
/// - nothing macshot shows is ever in its own screenshot or recording;
/// - a toast that loses nothing (a Studio result or upload, an image upload)
///   never covers the failure toast: it waits while that one is up;
/// - the recovered-recordings notice, the tallest, also waits for every
///   other toast, so it never hides an upload's error.
struct ToastVisibility: Equatable {
    var failureToastHidden: Bool
    var otherToastsHidden: Bool
    var recoveredNoticeHidden: Bool

    init(capturing: Bool, failureToastUp: Bool, otherToastUp: Bool) {
        failureToastHidden = capturing
        otherToastsHidden = capturing || failureToastUp
        recoveredNoticeHidden = capturing || failureToastUp || otherToastUp
    }
}
