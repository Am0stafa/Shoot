import CoreMedia

extension CMTime {
    /// The tick closest to `seconds`. `CMTime(seconds:preferredTimescale:)` cuts off,
    /// and a hair before a frame starts the one before it is up.
    nonisolated static func nearest(_ seconds: Double, timescale: CMTimeScale) -> CMTime {
        guard let ticks = CMTimeValue(exactly: (seconds * Double(timescale)).rounded()) else {
            return CMTime(seconds: seconds, preferredTimescale: timescale)
        }
        return CMTime(value: ticks, timescale: timescale)
    }
}
