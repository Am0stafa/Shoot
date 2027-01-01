import Foundation

/// How far the speaker notes have scrolled by themselves. Times come in from
/// outside, so nothing in here waits for a clock.
nonisolated struct SpeakerNotesScroller: Equatable, Sendable {
    /// How long the text rests after the presenter scrolled or typed.
    static let rest: TimeInterval = 1.5
    /// The most that counts between two frames. While the Mac slept or macshot
    /// was busy, nobody read on.
    static let longestStep: TimeInterval = 0.25

    /// Points of text above the visible part. Slow text moves by less than a
    /// pixel per frame, so the fractions count.
    private(set) var position: Double = 0
    /// The position that shows the last line.
    private(set) var end: Double = 0
    /// The presenter wants the text to move. It can still be held or at rest.
    private(set) var isPlaying = false
    var pointsPerSecond: Double = 0

    private var isHeld = false
    private var restsUntil: TimeInterval = 0
    /// Nil after a break: the time before the next frame doesn't count.
    private var lastFrame: TimeInterval?

    /// There is nothing to scroll while all of the text can be seen.
    var canPlay: Bool { end > 0 }

    /// Whether frames can move the text. Without them nothing has to run.
    var needsFrames: Bool { isPlaying && !isHeld }

    /// From the end, or as good as there, it starts over.
    mutating func play() {
        guard canPlay else { return }
        if position > end - 1 { position = 0 }
        isPlaying = true
        restsUntil = 0
        lastFrame = nil
    }

    mutating func pause() {
        isPlaying = false
    }

    /// Held for as long as the pointer is over the text: someone reads that
    /// part, or is about to click into it.
    mutating func hold(_ isHeld: Bool) {
        self.isHeld = isHeld
        lastFrame = nil
    }

    /// The presenter scrolled or typed. The text goes on from there after a
    /// rest.
    mutating func wasMoved(to position: Double, at time: TimeInterval) {
        self.position = min(max(position, 0), end)
        restsUntil = time + Self.rest
    }

    /// The text or the window changed its size.
    mutating func setEnd(_ end: Double) {
        self.end = max(0, end)
        position = min(position, self.end)
    }

    /// Moves on to where the text is in a frame shown at `time`.
    mutating func advance(to time: TimeInterval) {
        defer { lastFrame = time }
        guard needsFrames, let lastFrame else { return }
        let start = max(lastFrame, restsUntil)
        guard time > start else { return }
        position = min(end, position + min(time - start, Self.longestStep) * pointsPerSecond)
        if position >= end { isPlaying = false }
    }
}
