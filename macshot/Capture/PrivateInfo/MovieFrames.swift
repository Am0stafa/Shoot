import AVFoundation

/// The frames of a recording one after the other, upright, as the decoder
/// gives them. Nothing is kept: an hour-long take needs as much memory as a
/// short one.
nonisolated struct MovieFrames: @unchecked Sendable {
    /// A reader of its own: the editor's preview never shares its track.
    nonisolated(unsafe) private let asset: AVAsset
    nonisolated(unsafe) private let track: AVAssetTrack
    /// Turns a video that is stored on its side. Recordings never are.
    private let turn: AVVideoComposition?
    let duration: Double
    private let lease: TemporaryMediaLease?

    enum ReadError: LocalizedError {
        case unreadable
        var errorDescription: String? { CocoaError(.fileReadCorruptFile).localizedDescription }
    }

    static func open(_ url: URL, lease: TemporaryMediaLease? = nil) async throws -> MovieFrames {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ReadError.unreadable }
        let (transform, size) = try await track.load(.preferredTransform, .naturalSize)
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds > 0 else { throw ReadError.unreadable }
        var turn: AVVideoComposition?
        if !transform.isIdentity {
            guard let layout = VideoRenderGeometry.layout(sourceSize: size, preferredTransform: transform) else { throw ReadError.unreadable }
            let composition = try await VideoCompositionRendering.scaleComposition(track: track, renderSize: layout.uprightSize, duration: duration)
            // Its frames, not one every 60th of a second.
            composition.sourceTrackIDForFrameTiming = track.trackID
            turn = composition
        }
        return MovieFrames(asset: asset, track: track, turn: turn, duration: duration.seconds, lease: lease)
    }

    private init(asset: AVAsset, track: AVAssetTrack, turn: AVVideoComposition?, duration: Double, lease: TemporaryMediaLease?) {
        self.asset = asset
        self.track = track
        self.turn = turn
        self.duration = duration
        self.lease = lease
    }

    /// To the nearest tick. `CMTime(seconds:)` cuts off, and a hair before a
    /// frame starts, the one before it is up.
    private static func moment(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * 600_000).rounded()), timescale: 600_000)
    }

    /// Reads what is on screen from `start` until `end`, beginning with the
    /// frame that is up at `start`, however long before it came.
    /// - Parameter body: Gets a frame and the moment it comes up, in seconds of
    ///   the recording; false ends the reading. The frame is the decoder's:
    ///   whoever keeps it holds up the next ones.
    /// - Throws: Also when the movie can't be read to the end, so that nobody
    ///   takes the rest of it for empty.
    func read(from start: Double, to end: Double, cancellation: MediaExportCancellation,
              _ body: (CVPixelBuffer, Double) throws -> Bool) throws {
        defer { withExtendedLifetime(lease) {} }
        guard end > start else { return }
        try cancellation.check()
        let reader = try AVAssetReader(asset: asset)
        // A composition can't be read past its end, and at the very end the last
        // frame is up.
        let from = max(0, min(start, duration - 0.002)), to = min(max(end, from + 0.001), duration)
        reader.timeRange = CMTimeRange(start: Self.moment(from), end: Self.moment(to))
        let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let output: AVAssetReaderOutput
        if let turn {
            let turned = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: settings)
            turned.videoComposition = turn
            output = turned
        } else {
            output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ReadError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ReadError.unreadable }
        let samples = WatchedReads(output, of: reader, limit: MediaExportPump.stallLimit, isCancelled: { cancellation.isCancelled })
        while true {
            try cancellation.check()
            let goesOn: Bool? = try autoreleasepool {
                guard let sample = try samples.next() else { return nil }
                let time = sample.presentationTimeStamp.seconds
                guard time.isFinite, let pixels = sample.imageBuffer else { return true }
                return try body(pixels, time)
            }
            guard let goesOn else { break }
            guard goesOn else { return }
        }
        try cancellation.check()
        guard reader.status == .completed else { throw reader.error ?? ReadError.unreadable }
    }
}
