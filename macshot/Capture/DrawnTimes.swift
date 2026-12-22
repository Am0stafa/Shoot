import CoreMedia
import Foundation

/// When the frames were that a compositor has drawn last, newest at the end.
///
/// A player that is paused keeps the picture it drew last. While it plays it
/// draws at the preview's own pace, and a little ahead, so neither the playhead
/// nor the last frame drawn says which one that is.
nonisolated final class DrawnTimes: @unchecked Sendable {
    /// More than a player draws ahead.
    private static let limit = 64
    private let lock = NSLock()
    private var times: [CMTime] = []

    func add(_ time: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        if times.count == Self.limit { times.removeFirst() }
        times.append(time)
    }

    /// The frame that was on screen at `now`, once playback has stopped there.
    func last(upTo now: CMTime) -> CMTime? {
        lock.lock()
        defer { lock.unlock() }
        return times.last { CMTimeCompare($0, now) <= 0 }
    }
}
