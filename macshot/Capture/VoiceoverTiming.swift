import Foundation

/// Where a voice-over belongs in the edit, worked out from the clocks that ran
/// while it was spoken.
///
/// The microphone's samples carry the host's clock. The preview runs on its
/// own, and starts a moment after it is told to. What lies between the two
/// tells which sample was spoken at which moment of the edit, so that moment
/// needs no guess about how long either of them took to get going.
nonisolated struct VoiceoverTiming {
    /// Moment of the preview's clock at which the voice-over starts.
    let start: Double
    /// Host time of the file's first sample.
    var fileStart: Double?
    /// The preview's clock minus the host's, each time both were read.
    private var offsets: [Double] = []
    /// Ten seconds of readings: a player settles within its first one, and
    /// what comes later only tells how far apart two crystals drift.
    private static let mostReadings = 300

    init(start: Double) { self.start = start }

    /// Takes a reading of both clocks at one moment.
    mutating func note(preview: Double, atHost host: Double) {
        guard preview.isFinite, host.isFinite, offsets.count < Self.mostReadings else { return }
        offsets.append(preview - host)
    }

    /// The middle reading. The first ones can be off: a player sets its clock
    /// going before the sound card has taken it over.
    private var offset: Double? {
        guard !offsets.isEmpty else { return nil }
        return offsets.sorted()[offsets.count / 2]
    }

    /// Host time at which the preview was where the voice-over starts.
    var hostStart: Double? { offset.map { start - $0 } }

    /// Seconds of the file from before that: the microphone listens a little
    /// longer than the preview plays.
    var head: Double? {
        guard let hostStart, let fileStart else { return nil }
        return max(0, hostStart - fileStart)
    }

    /// The key or button that ends a recording is heard in it.
    static let stopNoise = 0.06

    /// How long the voice-over is.
    /// - Parameters:
    ///   - fileLength: Seconds in the file.
    ///   - stop: Host time at which it was stopped by hand; nil when it ended
    ///     by itself.
    ///   - end: Where the edit ends, on the preview's clock.
    func length(fileLength: Double, stop: Double?, end: Double) -> Double {
        guard let head, let hostStart else { return 0 }
        var length = min(fileLength - head, end - start)
        if let stop { length = min(length, stop - Self.stopNoise - hostStart) }
        return max(0, length)
    }
}
