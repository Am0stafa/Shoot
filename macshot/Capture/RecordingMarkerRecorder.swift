import Foundation
import os

/// Collects the moments the user marks while recording.
///
/// It is told what the pointer recorder is told: the host time of the movie's
/// first frame, and every pause with its length. Markers are few, so their
/// file is written whole after each one. A crash loses none of them, and a
/// file that can't be written costs markers, never the take.
nonisolated final class RecordingMarkerRecorder: @unchecked Sendable {
    /// Presses closer together than this mark one moment.
    static let shortestGap = 0.25

    private let queue = DispatchQueue(label: "macshot.recording-markers", qos: .userInitiated)
    private let url: URL
    // Queue-confined state.
    private var clock = RecordingMediaClock()
    private var recorded = RecordingMarkers()
    private var isSaved = true

    /// - Parameter url: Where the markers go: `RecordingMarkers.url(forMovie:)`.
    init(url: URL) { self.url = url }

    func markStart(hostTime: Double) {
        queue.async { self.clock.start(at: hostTime) }
    }

    func pause(hostTime: Double = CursorTelemetryRecorder.hostNow()) {
        queue.async { self.clock.pause(at: hostTime) }
    }

    func resume(pausedDuration: Double) {
        queue.async { self.clock.resume(pausedDuration: pausedDuration) }
    }

    /// Marks this moment. During a pause it is the one where the take goes on.
    func mark(hostTime: Double = CursorTelemetryRecorder.hostNow()) {
        queue.async {
            guard let time = self.clock.mediaTime(at: hostTime) else { return }
            if let last = self.recorded.markers.last, time - last.time < Self.shortestGap { return }
            self.recorded.markers.append(.init(time: time))
            self.save()
        }
    }

    /// Returns once every marker is on disk, so the editor that opens next
    /// can read them.
    func finish() {
        queue.sync { if !isSaved { save() } }
    }

    private func save() {
        do {
            try JSONEncoder().encode(recorded).write(to: url, options: .atomic)
            isSaved = true
        } catch {
            // Tried again with the next marker and when the take ends.
            isSaved = false
            Log.recording.error("The recording's markers could not be written: \(Log.describe(error), privacy: .public)")
        }
    }
}
