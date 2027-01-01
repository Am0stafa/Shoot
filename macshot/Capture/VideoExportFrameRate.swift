import CoreMedia

/// The frame rate the user picked for a movie.
nonisolated enum VideoExportFrameRate: Equatable, Sendable {
    /// As many frames as the recording has.
    case source
    case fixed(Int)

    static let rates = [60, 30, 25, 24]

    /// "source" or the frames per second.
    var storedValue: String {
        switch self {
        case .source: return "source"
        case .fixed(let rate): return String(rate)
        }
    }

    init?(storedValue: String) {
        if storedValue == "source" { self = .source; return }
        guard let rate = Int(storedValue), Self.rates.contains(rate) else { return nil }
        self = .fixed(rate)
    }

    /// How long every exported frame shows.
    ///
    /// A rate above the recording's would only repeat its frames, so it is
    /// taken only when something moves between them: zooms, the pointer and
    /// overlays are drawn at any moment, not just when a frame was recorded.
    func frameDuration(source: CMTime, somethingMoves: Bool) -> CMTime {
        guard case .fixed(let rate) = self, rate > 0 else { return source }
        let wanted = CMTime(value: 1, timescale: CMTimeScale(rate))
        return somethingMoves || CMTimeCompare(wanted, source) >= 0 ? wanted : source
    }
}
