import Foundation

/// Turns host times into times on the take's movie, for everything that is
/// recorded beside it. Zero is the movie's first frame, and a pause is
/// removed with the length the movie's writer removes, so what is kept on
/// this clock can't drift from the picture.
nonisolated struct RecordingMediaClock: Equatable, Sendable {
    private var firstFrame: Double?
    private var pausedTotal = 0.0
    /// Where the movie stands still during a pause.
    private var pausePoint: Double?
    private(set) var isPaused = false

    var hasStarted: Bool { firstFrame != nil }

    /// - Parameter host: The host time of the movie's first frame.
    mutating func start(at host: Double) {
        guard firstFrame == nil, host.isFinite else { return }
        firstFrame = host
        // Nothing before the first frame is in the movie, pauses included.
        pausedTotal = 0
        if isPaused { pausePoint = 0 }
    }

    mutating func pause(at host: Double) {
        guard !isPaused else { return }
        pausePoint = mediaTime(at: host)
        isPaused = true
    }

    mutating func resume(pausedDuration: Double) {
        guard isPaused else { return }
        isPaused = false
        pausePoint = nil
        if pausedDuration.isFinite, pausedDuration > 0 { pausedTotal += pausedDuration }
    }

    /// Nil before the movie's first frame. During a pause, the time at which
    /// the movie goes on.
    func mediaTime(at host: Double) -> Double? {
        if isPaused { return pausePoint }
        guard let firstFrame, host.isFinite else { return nil }
        let time = host - firstFrame - pausedTotal
        return time >= 0 ? time : nil
    }
}
