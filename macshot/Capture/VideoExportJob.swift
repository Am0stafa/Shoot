import AVFoundation

/// A prepared, single-use export. The caller transfers ownership of its media
/// objects here before doing asynchronous destination setup. Running it reads
/// no editor state, and does not require the editor window to remain open.
@MainActor
final class VideoExportJob {
    private enum Backend {
        case session(AVAssetExportSession)
        case timeline(Timeline)
        case transcode(VideoTranscoder.Request)
        /// Built once what it needs is there.
        case later(Preparation)
    }

    /// Waits, reporting how far along it is, and makes the job.
    typealias Preparation = @MainActor (_ progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> VideoExportJob

    /// An edited timeline for AVFoundation's best-quality preset.
    struct Timeline {
        let composition: AVMutableComposition
        /// Every audio track of `composition`.
        let sounds: [AVMutableCompositionTrack]
        /// Volumes of `sounds`; nil plays them as they are.
        let audioMix: AVAudioMix?
        let videoComposition: AVVideoComposition
        let metadata: [AVMetadataItem]
        /// Where several sounds are mixed into one file for the session.
        var mixDirectory = FileManager.default.temporaryDirectory
    }

    private let backend: Backend
    private let sourceLease: TemporaryMediaLease?
    private var started = false

    init(session: AVAssetExportSession, sourceLease: TemporaryMediaLease? = nil) {
        backend = .session(session)
        self.sourceLease = sourceLease
    }
    init(timeline: Timeline, sourceLease: TemporaryMediaLease? = nil) {
        backend = .timeline(timeline)
        self.sourceLease = sourceLease
    }
    /// For an edit whose sound is still being worked out: the file waits for
    /// it. `preparation` must hold everything it needs, as the editor may be
    /// closed or changed by then.
    init(after preparation: @escaping Preparation) {
        backend = .later(preparation)
        sourceLease = nil
    }
    init(request: VideoTranscoder.Request, sourceLease: TemporaryMediaLease? = nil) {
        backend = .transcode(request)
        self.sourceLease = sourceLease
    }

    func export(to outputURL: URL, progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in }) async throws {
        guard !started else { throw MediaExportPump.ExportError.invalidSetup }
        started = true
        defer { withExtendedLifetime(sourceLease) {} }
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        // Before anything is read: a reader that waits looks stuck.
        try await CameraMatte.needed(by: videoComposition)?.warmUp()
        switch backend {
        case .transcode(let request):
            try await VideoTranscoder.export(request.writing(to: outputURL)) { fraction in
                DispatchQueue.main.async { progress(fraction) }
            }
        case .session(let session):
            try await Self.run(session, to: outputURL, progress: progress)
        case .timeline(let timeline):
            try await Self.run(timeline, to: outputURL, progress: progress)
        case .later(let preparation):
            let job = try await preparation { progress($0 * Self.waitShare) }
            try Task.checkCancellation()
            try await job.export(to: outputURL) { progress(Self.waitShare + (1 - Self.waitShare) * $0) }
        }
        progress(1)
    }

    /// What renders the pictures; nil while the job itself is still to be made.
    private var videoComposition: AVVideoComposition? {
        switch backend {
        case .session(let session): return session.videoComposition
        case .timeline(let timeline): return timeline.videoComposition
        case .transcode(let request): return request.composition
        case .later: return nil
        }
    }

    /// Share of the progress given to waiting for a sound to be ready.
    private static let waitShare = 0.2

    // MARK: Best-quality preset

    /// Share of the progress spent on mixing the sound, which takes seconds
    /// even for an hour of video.
    private static let mixShare = 0.03

    private static func run(_ timeline: Timeline, to outputURL: URL,
                            progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        // An export session can hang mixing several sounds (see
        // `AudioMixdown`), and without a mix it writes a track for each. It
        // gets them as one plain track instead, and so does a sound that it
        // would put in the wrong place.
        var audioMix = timeline.audioMix
        var mixedSound: URL?
        defer { if let mixedSound { try? FileManager.default.removeItem(at: mixedSound) } }
        if timeline.sounds.count > 1 || (audioMix != nil && !timeline.sounds.isEmpty)
            || timeline.sounds.contains(where: SoundReader.isMisplacedByAVFoundation) {
            // Swept at launch by its name if macshot goes down meanwhile.
            let url = timeline.mixDirectory.appendingPathComponent("macshot_mix_\(UUID().uuidString).caf")
            mixedSound = url
            try await mixSounds(of: timeline, into: url) { fraction in
                DispatchQueue.main.async { progress(fraction * mixShare) }
            }
            audioMix = nil
        }
        guard let session = AVAssetExportSession(asset: timeline.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        session.metadata = timeline.metadata
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true   // fast start (#452)
        session.videoComposition = timeline.videoComposition
        session.audioMix = audioMix
        let before = mixedSound == nil ? 0 : mixShare
        try await run(session, to: outputURL) { progress(before + (1 - before) * $0) }
    }

    /// Mixes the timeline's sounds into a file and puts it in their place.
    private static func mixSounds(of timeline: Timeline, into url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let composition = timeline.composition
        let duration = composition.duration
        // A single source keeps its layout.
        let channels = timeline.sounds.count == 1 ? VideoTranscoder.channelCount(of: timeline.sounds[0]) : 2
        try await AudioMixdown.write(.init(asset: composition, tracks: timeline.sounds, mix: timeline.audioMix, channels: channels,
                                           timeRange: CMTimeRange(start: .zero, duration: duration)), to: url, progress: progress)
        let mixed = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let source = try await mixed.loadTracks(withMediaType: .audio).first else { throw MediaExportPump.ExportError.emptyTrack }
        let length = CMTimeMinimum(try await source.load(.timeRange).duration, duration)
        for sound in timeline.sounds { composition.removeTrack(sound) }
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        track.naturalTimeScale = CMTimeScale(AudioMixdown.sampleRate)
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
    }

    private static func run(_ session: AVAssetExportSession, to outputURL: URL,
                            progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        session.outputURL = outputURL
        let cancellation = SessionCancellation(session: session)
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { progress(Double(cancellation.session.progress)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            await session.export()
            try Task.checkCancellation()
            guard session.status == .completed else {
                throw session.error ?? MediaExportPump.ExportError.invalidSetup
            }
        }, onCancel: { cancellation.cancel() })
    }

    /// AVFoundation permits cancelExport from another queue. This immutable
    /// reference is the only session access made by the cancellation handler.
    private struct SessionCancellation: @unchecked Sendable {
        nonisolated(unsafe) let session: AVAssetExportSession
        nonisolated func cancel() { session.cancelExport() }
    }
}
