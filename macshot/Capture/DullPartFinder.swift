import Foundation

/// Finds the parts of a recording that are worth playing faster: where nothing
/// happens, and where somebody only types. Pure: the editor collects what must
/// play at its own pace (speech, the screen changing, everything the user
/// placed) and applies the result as speed segments of its own.
///
/// Times are seconds on the movie's clock, spans are (start, end).
nonisolated enum DullPartFinder {
    typealias Span = (Double, Double)

    /// Shorter waits give a demo its rhythm, and a change of speed that is
    /// over at once only looks like a mistake.
    static let shortestIdle = 3.0
    static let shortestTyping = 2.0
    /// Kept around speech: a word begins before it is loud enough to be found.
    static let speechLead = 0.3, speechTail = 0.4

    // MARK: Nothing happens

    /// The stretches of `trim` that nothing in `busy` touches.
    /// - Parameter joins: Where one take ends and the next begins in a joined
    ///   recording. Like a cut, nothing reaches across.
    static func idle(in trim: ClosedRange<Double>, busy: [Span], joins: [Double] = []) -> [Span] {
        let edges = [trim.lowerBound] + joins.filter { trim.contains($0) }.sorted() + [trim.upperBound]
        return free(of: busy, in: Array(zip(edges, edges.dropFirst())), shortest: shortestIdle)
    }

    /// Where something visible happens. Asked take by take: in a joined
    /// recording the pointer is elsewhere when the next one begins, but nobody
    /// moved it there.
    static func activity(in recording: CursorRecording) -> [Span] {
        recording.stretches.flatMap { stretch in
            PauseTrimmer.activityRanges(in: recording.recorded(in: stretch)).map { (max($0.0, stretch.start), min($0.1, stretch.end)) }
        }
    }

    static func joins(in recording: CursorRecording) -> [Double] { recording.stretches.dropFirst().map(\.start) }

    static func ranges(aroundSpeech speech: [ClosedRange<Double>]) -> [Span] {
        speech.map { ($0.lowerBound - speechLead, $0.upperBound + speechTail) }
    }

    // MARK: Only typing happens

    /// Presses further apart than this belong to different thoughts.
    static let typingGap = 1.5
    /// Fewer presses are an answer to a prompt, not something to wait for.
    static let fewestPresses = 6
    /// The first presses play at their own pace, so that one sees typing begin.
    static let typingLead = 0.4

    /// The stretches in which somebody types and does nothing else.
    static func typing(in recording: CursorRecording) -> [Span] {
        recording.stretches.flatMap { stretch -> [Span] in
            let take = recording.recorded(in: stretch)
            let actions = take.clicks.map { ($0.time, max($0.time, $0.upTime ?? $0.time)) }
                + take.keys.filter { !isTyping($0) }.map { ($0.time, $0.time) }
            return free(of: actions.map { ($0.0 - PauseTrimmer.activityLead, $0.1 + PauseTrimmer.activityTail) },
                        in: runs(of: take.keys), shortest: shortestTyping)
        }
    }

    private static func runs(of keys: [CursorRecording.Key]) -> [Span] {
        var result: [Span] = []
        var run: (start: Double, last: Double, presses: Int)?
        func close() {
            if let run, run.presses >= fewestPresses, run.last > run.start + typingLead {
                result.append((run.start + typingLead, run.last))
            }
            run = nil
        }
        for key in keys.filter({ $0.time.isFinite && isTyping($0) }).sorted(by: { $0.time < $1.time }) {
            if let current = run, key.time - current.last <= typingGap {
                run = (current.start, key.time, current.presses + 1)
            } else {
                close()
                run = (key.time, key.time, 1)
            }
        }
        close()
        return result
    }

    /// Whether a press writes text. Arrow and function keys move through a
    /// page or a presentation, and key combinations do something: both are
    /// what a demo shows. A press recorded without its text (Shortcuts Only)
    /// was typing.
    static func isTyping(_ key: CursorRecording.Key) -> Bool {
        if KeystrokeTimeline.isShortcut(modifiers: key.modifiers, key: key.characters) { return false }
        return !KeystrokeTimeline.commandSymbols.contains(key.characters) || writingKeys.contains(key.characters)
    }

    /// Named keys one presses while writing.
    private static let writingKeys: Set<String> = ["↩", "⌤", "⇥", "⌫", "⌦"]

    // MARK: What is left

    /// `spans`, which don't overlap, without the parts `busy` touches: what is
    /// left as far as it is long enough.
    static func free(of busy: [Span], in spans: [Span], shortest: Double) -> [Span] {
        let busy = PauseTrimmer.merged(busy.filter { $0.0.isFinite && $0.1.isFinite })
        var result: [Span] = []
        // Both are in order, so each is walked once: an hour of clicks times
        // hundreds of stretches would take a moment to compare.
        var next = 0
        for (start, end) in spans.sorted(by: { $0.0 < $1.0 }) {
            while next < busy.count, busy[next].1 <= start { next += 1 }
            var from = start, index = next
            while index < busy.count, busy[index].0 < end {
                if busy[index].0 - from >= shortest { result.append((from, busy[index].0)) }
                from = max(from, busy[index].1)
                index += 1
            }
            if end - from >= shortest { result.append((from, end)) }
        }
        return result
    }
}
