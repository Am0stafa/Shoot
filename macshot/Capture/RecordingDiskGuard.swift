import Foundation

/// Watches the space on the disk a take is written to. The take has to end
/// while there is still room to finish its movie.
nonisolated final class RecordingDiskGuard: @unchecked Sendable {
    /// With less than this left, a take ends.
    static let minimum: Int64 = 256 * 1024 * 1024

    private let timer: DispatchSourceTimer

    /// - Parameters:
    ///   - folder: Where the take is written.
    ///   - freeBytes: Asked at every look, nil when nobody can tell.
    ///   - onShortage: Called on a queue of its own for every look that finds
    ///     too little.
    init(folder: URL, interval: TimeInterval = 2, freeBytes: @escaping @Sendable (URL) -> Int64? = { FreeDiskSpace.now(at: $0) },
         onShortage: @escaping @Sendable () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "macshot.recording.disk"))
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler {
            guard let free = freeBytes(folder), free < Self.minimum else { return }
            onShortage()
        }
        timer.resume()
    }

    deinit { timer.cancel() }
}
