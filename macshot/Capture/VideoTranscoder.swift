import AVFoundation

enum VideoTranscoder {
    /// AAC bitrate when the export keeps a single source audio track.
    nonisolated static let audioBitrate = 128_000
    /// AAC bitrate of the one stereo track several sources are mixed into.
    nonisolated static let mixedAudioBitrate = 192_000
    /// Uncompressed stereo (`SoundFormat.pcm`): 24 bits, 48,000 times a second.
    nonisolated static let pcmBitrate = 2 * 24 * 48_000

    /// Bitrate of the single audio track an MP4 export writes for a timeline
    /// with `trackCount` audio tracks (0 without audio).
    nonisolated static func outputAudioBitrate(trackCount: Int) -> Int {
        trackCount <= 0 ? 0 : trackCount == 1 ? audioBitrate : mixedAudioBitrate
    }

    /// How the sound is written.
    nonisolated enum SoundFormat: Sendable {
        /// AAC, which every player takes.
        case aac
        /// Uncompressed 24-bit stereo, which editing apps work with.
        case pcm
    }

    /// The caller owns these media objects exclusively after constructing the
    /// request. Editor preferences and effects must already be snapshotted.
    struct Request: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        /// Nil writes the sound alone.
        nonisolated(unsafe) let videoTrack: AVAssetTrack?
        nonisolated(unsafe) let audioTracks: [AVAssetTrack]
        nonisolated(unsafe) private(set) var composition: AVVideoComposition?
        let timeRange: CMTimeRange
        private(set) var outputURL: URL
        nonisolated(unsafe) let videoSettings: [String: Any]
        let decodedSize: CGSize?
        let outputTransform: CGAffineTransform
        var sourceFrameDuration: CMTime? = nil
        /// Extra video tracks the composition reads (a separately recorded camera).
        nonisolated(unsafe) var additionalVideoTracks: [AVAssetTrack] = []
        /// Volumes of `audioTracks`; nil mixes them at unity.
        nonisolated(unsafe) var audioMix: AVAudioMix? = nil
        /// Encodes with this plan instead of `videoSettings`: which of its settings
        /// apply depends on the Mac's encoder, asked when the export starts.
        var encodingPlan: VideoExportEncodingPlan? = nil
        var fileType: AVFileType = .mp4
        var soundFormat: SoundFormat = .aac
        /// AAC bitrate; nil picks `outputAudioBitrate(trackCount:)`.
        var audioBitrate: Int? = nil
        /// Longest it goes without a sample.
        var stallLimit: TimeInterval = MediaExportPump.stallLimit

        nonisolated func writing(to url: URL) -> Request {
            var copy = self
            copy.outputURL = url
            return copy
        }

        /// The same movie within what `plan` leaves it. The frames are rendered
        /// as before and the writer makes them smaller.
        nonisolated func limited(to plan: VideoExportSizePlan, of goal: VideoExportSizePlan.Goal) -> Request {
            var copy = self
            let encoding = plan.encodingPlan(for: goal)
            copy.encodingPlan = encoding
            copy.audioBitrate = plan.audioBitrate > 0 ? plan.audioBitrate : nil
            if let composition = composition?.mutableCopy() as? AVMutableVideoComposition {
                composition.frameDuration = plan.frameDuration
                copy.composition = composition
            }
            return copy
        }

        /// What the finished file has to be.
        nonisolated var checkPlan: VideoExportCheck.Plan {
            let settings = encodingPlan?.outputSettings ?? videoSettings
            var picture: VideoExportCheck.Picture?
            if videoTrack != nil, let width = settings[AVVideoWidthKey] as? Int, let height = settings[AVVideoHeightKey] as? Int {
                let codec = (settings[AVVideoCodecKey] as? AVVideoCodecType) ?? (settings[AVVideoCodecKey] as? String).map(AVVideoCodecType.init(rawValue:))
                picture = .init(size: CGSize(width: width, height: height), frameDuration: composition?.frameDuration.seconds,
                                codec: codec.flatMap { VideoTranscoder.codecType($0) })
            }
            return .init(duration: timeRange.duration.seconds, picture: picture, soundTracks: audioTracks.isEmpty ? 0 : 1)
        }
    }

    nonisolated private static func codecType(_ codec: AVVideoCodecType) -> CMVideoCodecType? {
        let bytes = Array(codec.rawValue.utf8)
        return bytes.count == 4 ? bytes.reduce(0) { $0 << 8 | CMVideoCodecType($1) } : nil
    }

    nonisolated static func export(_ request: Request,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let pump: MediaExportPump = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try prepare(request, progress: progress) })
            }
        }
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            try await pump.run()
        }, onCancel: { pump.cancel() })
    }

    nonisolated private static func prepare(_ request: Request,
                                            progress: @escaping @Sendable (Double) -> Void) throws -> MediaExportPump {
        let reader = try AVAssetReader(asset: request.asset)
        reader.timeRange = request.timeRange
        let writer = try AVAssetWriter(outputURL: request.outputURL, fileType: request.fileType)
        // Fast start: the index goes before the media, so an uploaded or
        // linked export starts playing before it has fully downloaded (#452).
        // It copies the whole file once more, which a ProRes movie, tens of
        // gigabytes for an editing app on this Mac, has no use for.
        writer.shouldOptimizeForNetworkUse = request.fileType != .mov
        var tracks: [MediaExportPump.Track] = []
        if let videoTrack = request.videoTrack {
            tracks.append(try pictureTrack(videoTrack, of: request, reader: reader, writer: writer))
        }
        if let sound = try soundTrack(of: request, reader: reader, writer: writer) { tracks.append(sound) }
        // startSession(atSourceTime:) makes the selected range start at zero in
        // the resulting file, preserving sample durations and decode timing.
        return MediaExportPump(reader: reader, writer: writer, tracks: tracks,
                               timeRange: request.timeRange, stallLimit: request.stallLimit, progress: progress)
    }

    nonisolated private static func pictureTrack(_ videoTrack: AVAssetTrack, of request: Request, reader: AVAssetReader,
                                                 writer: AVAssetWriter) throws -> MediaExportPump.Track {
        let cadence = request.composition?.frameDuration ?? request.sourceFrameDuration
            ?? VideoFrameCadence.declaredDuration(in: request.asset.metadata)
            ?? VideoFrameCadence.Inspection(track: videoTrack).duration()
        writer.metadata = VideoFrameCadence.metadata(for: cadence)
        // An input raises an exception for settings it can't apply.
        let accepts: ([String: Any]) -> Bool = { writer.canApply(outputSettings: $0, forMediaType: .video) }
        let videoSettings = request.encodingPlan?.outputSettings(accepts: accepts) ?? request.videoSettings
        guard accepts(videoSettings) else { throw MediaExportPump.ExportError.invalidSetup }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.mediaTimeScale = VideoFrameCadence.mediaTimeScale(
            frameDuration: cadence,
            duration: request.timeRange.duration)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = request.outputTransform
        let videoOutput: AVAssetReaderOutput
        if let composition = request.composition {
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack] + request.additionalVideoTracks, videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            output.videoComposition = composition
            videoOutput = output
        } else {
            var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            if let size = request.decodedSize {
                settings[kCVPixelBufferWidthKey as String] = Int(size.width)
                settings[kCVPixelBufferHeightKey as String] = Int(size.height)
            }
            videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: settings)
        }
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        reader.add(videoOutput)
        writer.add(videoInput)
        return MediaExportPump.Track(output: videoOutput, input: videoInput, requiresSamples: true)
    }

    /// Browsers, Slack, Discord and most web players decode only the first
    /// audio track, so an export always writes one: several sources (the
    /// microphone and system audio) are mixed into one stereo track at the
    /// unity balance the preview plays. Nil without a sound.
    nonisolated private static func soundTrack(of request: Request, reader: AVAssetReader,
                                               writer: AVAssetWriter) throws -> MediaExportPump.Track? {
        guard let track = request.audioTracks.first else { return nil }
        let soundAlone = request.videoTrack == nil
        let audioOutput: any MediaSampleSource
        // A single source keeps its layout, its volume applied.
        let channels = request.soundFormat == .pcm || request.audioTracks.count > 1 ? 2 : channelCount(of: track)
        if request.audioTracks.count > 1 || request.audioMix != nil || request.soundFormat == .pcm || soundAlone {
            let mixdown = try AudioMixdown(tracks: request.audioTracks, mix: request.audioMix, channels: channels,
                                           timeRange: request.timeRange, reader: reader)
            // A picture gives a movie its length; without one the sound does.
            audioOutput = soundAlone ? AudioTail(mixdown, timeRange: request.timeRange) : mixdown
        } else {
            // The writer converts the sample rate. A reader that does it loses
            // count of silence, by 1 to 4 ms for every second of a freeze.
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
            reader.add(output)
            audioOutput = output
        }
        let settings: [String: Any]
        switch request.soundFormat {
        case .aac:
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixdown.sampleRate,
                        AVNumberOfChannelsKey: channels,
                        AVEncoderBitRateKey: request.audioBitrate ?? outputAudioBitrate(trackCount: request.audioTracks.count)]
        case .pcm:
            settings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioMixdown.sampleRate,
                        AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        audioInput.expectsMediaDataInRealTime = false
        // Add a matched pair or fail; independently skipping input/output
        // used to pair different tracks and could leave one unconsumed.
        guard writer.canAdd(audioInput) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        writer.add(audioInput)
        return .init(output: audioOutput, input: audioInput, requiresSamples: soundAlone)
    }

    /// Channels an export of `track` alone writes. A mono microphone stays
    /// mono; stereo and mixed-format sources are written as stereo instead of
    /// guessing a layout.
    nonisolated private static func channelCount(of track: AVAssetTrack) -> Int {
        let formats = track.formatDescriptions as? [CMAudioFormatDescription] ?? []
        let counts = formats.compactMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
        return !counts.isEmpty && counts.allSatisfy { $0 == 1 } ? 1 : 2
    }
}
