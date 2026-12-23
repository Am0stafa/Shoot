import CoreGraphics
import CoreMedia
import Foundation

/// Stands between the stream and the movie. A never-recorded app can be
/// running without the take's filter leaving it out: it launched a moment ago,
/// or macOS doesn't list it before it has a window. Its processes are watched
/// here until a filter names them, and nothing gets into the movie while one
/// of their windows could be seen in it. The writer repeats the last frame
/// meanwhile, so the take goes on.
nonisolated final class RecordingFrameGate: @unchecked Sendable {
    /// A frame's time is when it goes on screen, slightly after it was
    /// composed.
    static let displayLatency: TimeInterval = 0.05

    /// Called when frames start being held back, on the queue they arrive on.
    /// Set it before the first frame.
    var onHold: (() -> Void)?

    private let region: CGRect?
    private let windowList: () -> NSArray
    private let now: () -> TimeInterval

    private let lock = NSLock()
    private var watched: Set<pid_t> = []
    private var isHolding = false
    /// Frames from before this can still show what is only just left out.
    private var opensAfter = -TimeInterval.infinity

    /// - Parameters:
    ///   - region: The recorded area in global Core Graphics coordinates. All
    ///     of the screen when that isn't known.
    ///   - windowList: What is on screen, as the window server lists it.
    ///   - now: The clock the frames' times come from.
    init(region: CGRect?, windowList: @escaping () -> NSArray = RecordingFrameGate.windowsOnScreen,
         now: @escaping () -> TimeInterval = { CMClockGetTime(CMClockGetHostTimeClock()).seconds }) {
        self.region = region
        self.windowList = windowList
        self.now = now
    }

    static func windowsOnScreen() -> NSArray {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as NSArray? ?? []
    }

    /// Whether a frame may go into the movie. It costs nothing while no
    /// process is watched, which is nearly always, and a millisecond else.
    func admits(frameAt time: TimeInterval) -> Bool {
        // Looked at after the frame was made: a window it shows is listed.
        let blocking = blockingProcesses()
        let (startsHolding, isOpen) = withLock { () -> (Bool, Bool) in
            // The filter can have changed in the meantime.
            let isBlocked = !blocking.isDisjoint(with: watched)
            let startsHolding = isBlocked && !isHolding
            if !isBlocked, isHolding { letFramesThroughSoon() }
            isHolding = isBlocked
            return (startsHolding, !isBlocked && time > opensAfter)
        }
        if startsHolding { onHold?() }
        return isOpen
    }

    /// Whether sound may go into the movie: an app whose window isn't left out
    /// can be heard too.
    func admitsSound(at time: TimeInterval) -> Bool {
        withLock { !isHolding && time > opensAfter }
    }

    /// The watched processes that can be seen in the recorded area now.
    func blockingProcesses() -> Set<pid_t> {
        onScreen(withLock { watched })
    }

    /// Watches the never-recorded processes that the filter in place doesn't
    /// name, and no others.
    func watch(_ processes: Set<pid_t>) {
        // The filter leaves out the ones that are gone from the list, but
        // frames that show them can still be on their way.
        let wereOnScreen = !onScreen(withLock { watched.subtracting(processes) }).isEmpty
        withLock {
            watched = processes
            guard wereOnScreen else { return }
            letFramesThroughSoon()
            // Not again at the next frame: it can be the only one for a while.
            isHolding = false
        }
    }

    private func letFramesThroughSoon() {
        opensAfter = now() + Self.displayLatency
    }

    private func withLock<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Which of `processes` have something to see in the recorded area.
    private func onScreen(_ processes: Set<pid_t>) -> Set<pid_t> {
        guard !processes.isEmpty else { return [] }
        var found: Set<pid_t> = []
        for case let window as NSDictionary in windowList() {
            guard let pid = window[kCGWindowOwnerPID as NSString] as? pid_t, processes.contains(pid),
                  (window[kCGWindowAlpha as NSString] as? Double ?? 1) > 0 else { continue }
            if let bounds = window[kCGWindowBounds as NSString] as? NSDictionary,
               let frame = CGRect(dictionaryRepresentation: bounds) {
                // Apps keep windows of a point or less on screen for themselves.
                guard frame.width > 1, frame.height > 1, region.map(frame.intersects) ?? true else { continue }
            }
            found.insert(pid)
        }
        return found
    }
}
