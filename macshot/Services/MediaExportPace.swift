import Foundation

/// How fast an export goes and how long it still takes, worked out from the
/// share it says is done and when it said so.
nonisolated struct MediaExportPace: Sendable, Equatable {
    /// The speed is the one of the last seconds: a part of the video that is
    /// slower to draw changes it, a single frame doesn't.
    static let window: TimeInterval = 8
    /// An export starts in a burst while its queues fill, so nothing is said
    /// before this much of it was seen.
    static let settling: TimeInterval = 2
    /// Steps of the time left while it is under a minute.
    static let step: TimeInterval = 5

    private struct Sample: Equatable { let time: TimeInterval, fraction: Double }

    /// Frames the file gets; nil when nothing counts them.
    let frames: Int?
    private var samples: [Sample] = []
    private var latest: Sample?
    /// Seconds left as they are shown: rounded, and never moving back and
    /// forth between two steps.
    private(set) var secondsLeft: TimeInterval?

    init(frames: Int? = nil) { self.frames = frames }

    /// - Parameter fraction: The share that is done, 0 through 1. It must not fall.
    mutating func record(_ fraction: Double, at time: TimeInterval) {
        guard fraction.isFinite, time.isFinite, time >= latest?.time ?? time else { return }
        let sample = Sample(time: time, fraction: fraction)
        latest = sample
        // Hundreds of reports a second say no more than four.
        if samples.last.map({ time - $0.time >= 0.25 }) ?? true { samples.append(sample) }
        // The one before the window starts it, so a slow export keeps two.
        while samples.count > 2, time - samples[1].time >= Self.window { samples.removeFirst() }
        secondsLeft = shown(speed.map { max(0, 1 - fraction) / $0 })
    }

    /// Share done per second.
    private var speed: Double? {
        guard let first = samples.first, let latest, latest.time - first.time >= Self.settling,
              latest.fraction > first.fraction else { return nil }
        return (latest.fraction - first.fraction) / (latest.time - first.time)
    }

    /// Frames written per second.
    var framesPerSecond: Double? {
        guard let frames, frames > 0 else { return nil }
        return speed.map { $0 * Double(frames) }
    }

    /// Rounded up, so an export is never late by its own word. The estimate
    /// wavers; what is shown grows only once it is clearly longer.
    private func shown(_ estimate: TimeInterval?) -> TimeInterval? {
        guard let estimate, estimate.isFinite else { return nil }
        let next = Self.rounded(estimate)
        guard let current = secondsLeft, next > current else { return next }
        return estimate > current + (current >= 60 ? 20 : Self.step / 2) ? next : current
    }

    static func rounded(_ seconds: TimeInterval) -> TimeInterval {
        let unit: TimeInterval = seconds > 55 ? 60 : step
        return max(step, (seconds / unit).rounded(.up) * unit)
    }

    // MARK: Text

    /// "118 fps  ·  About 25 s left"; nil until there is something to say.
    @MainActor var text: String? {
        let parts = [framesPerSecond.map { String(format: L("%@ fps"), String(Int($0.rounded()))) },
                     secondsLeft.map(Self.timeLeft)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    @MainActor static func timeLeft(_ seconds: TimeInterval) -> String {
        let seconds = Int(min(seconds, 1e6)), minutes = seconds / 60
        if minutes == 0 { return String(format: L("About %d s left"), seconds) }
        if minutes < 60 { return String(format: L("About %d min left"), minutes) }
        return String(format: L("About %d h %d min left"), minutes / 60, minutes % 60)
    }
}
