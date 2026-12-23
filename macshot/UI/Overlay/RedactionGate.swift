import Cocoa

/// Automatic redactions that are still being searched for, and the output that
/// waits for them.
///
/// Reading a capture takes a second or more, and a lot can happen meanwhile:
/// ⌘C, another selection, another image, the end of the capture. A result
/// counts only while its search is still pending here, and nothing leaves
/// macshot in between. The output the user asked for waits and goes ahead once
/// every search has covered something. When one has not, the output is dropped:
/// what the user gets then is a notice, not an uncovered image on the clipboard.
@MainActor
final class RedactionGate {

    deinit {}  // as in Annotation: goes with the overlay

    typealias Redactor = (AutoRedactor.Request, @escaping (AutoRedactor.Outcome) -> Void) -> Task<Void, Never>?

    /// Replaced in tests.
    var redactor: Redactor = { AutoRedactor.run($0, completion: $1) }
    /// Called when the first search starts and when the last one ends.
    var onChange: (() -> Void)?

    private struct Search {
        let id: Int
        let subject: AutoRedactor.Subject
        let area: NSRect
        var task: Task<Void, Never>?
    }

    private var searches: [Search] = []
    private var lastID = 0
    private var heldOutput: (() -> Void)?

    var isBusy: Bool { !searches.isEmpty }
    var holdsOutput: Bool { heldOutput != nil }

    /// `apply` gets the outcome, unless the search is cancelled first. It
    /// returns whether the capture is now covered as the user asked.
    func search(for request: AutoRedactor.Request, apply: @escaping (AutoRedactor.Outcome) -> Bool) {
        // A second click on the button of a search that is still running.
        guard !searches.contains(where: { $0.subject == request.subject && $0.area == request.area }) else { return }
        lastID += 1
        let id = lastID
        searches.append(Search(id: id, subject: request.subject, area: request.area))
        if searches.count == 1 { onChange?() }
        let task = redactor(request) { [weak self] outcome in
            guard let self, let index = self.searches.firstIndex(where: { $0.id == id }) else { return }
            self.searches.remove(at: index)
            if !apply(outcome) { self.heldOutput = nil }
            guard !self.isBusy else { return }
            self.onChange?()
            let output = self.heldOutput
            self.heldOutput = nil
            output?()
        }
        if let index = searches.firstIndex(where: { $0.id == id }) { searches[index].task = task }
    }

    /// True when `output` has to wait. It then runs by itself, or never. Of two
    /// outputs the later one counts.
    func hold(_ output: @escaping () -> Void) -> Bool {
        guard isBusy else { return false }
        heldOutput = output
        return true
    }

    /// Ends every search without a result, and the output waiting for them.
    /// False when there was nothing to end.
    @discardableResult
    func cancel() -> Bool {
        guard isBusy else { return false }
        let ended = searches
        searches = []
        heldOutput = nil
        ended.forEach { $0.task?.cancel() }
        onChange?()
        return true
    }
}
