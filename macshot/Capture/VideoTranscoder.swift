import AVFoundation

enum VideoTranscoder {
    /// AAC bitrate when the export keeps a single source audio track.
    nonisolated static let audioBitrate = 128_000
    /// AAC bitrate of the one stereo track several sources are mixed into.
    nonisolated static let mixedAudioBitrate = 192_000

    /// Bitrate of the single audio track an MP4 export writes for a timeline
    /// with `trackCount` audio tracks (0 without audio).
    nonisolated static func outputAudioBitrate(trackCount: Int) -> Int {
        trackCount <= 0 ? 0 : trackCount == 1 ? audioBitrate : mixedAudioBitrate
    }

    /// The caller owns these media objects exclusively after constructing the
    /// request. Editor preferences and effects must already be snapshotted.
    struct Request: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let videoTrack: AVAssetTrack
        nonisolated(unsafe) let audioTracks: [AVAssetTrack]
        let composition: AVVideoComposition?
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

        nonisolated func writing(to url: URL) -> Request {
            var copy = self
            copy.outputURL = url
            return copy
        }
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
        let writer = try AVAssetWriter(outputURL: request.outputURL, fileType: .mp4)
        // Fast start: the index goes before the media, so an uploaded or
        // linked export starts playing before it has fully downloaded (#452).
        writer.shouldOptimizeForNetworkUse = true
        let cadence = request.composition?.frameDuration ?? request.sourceFrameDuration
            ?? VideoFrameCadence.declaredDuration(in: request.asset.metadata)
            ?? VideoFrameCadence.Inspection(track: request.videoTrack).duration()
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
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: [request.videoTrack] + request.additionalVideoTracks, videoSettings: [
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
            videoOutput = AVAssetReaderTrackOutput(track: request.videoTrack, outputSettings: settings)
        }
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        reader.add(videoOutput)
        writer.add(videoInput)
        var tracks = [MediaExportPump.Track(output: videoOutput, input: videoInput, requiresSamples: true)]
        // Browsers, Slack, Discord and most web players decode only the first
        // audio track, so an export always writes one: several sources (the
        // microphone and system audio) are mixed into one stereo track at the
        // unity balance the preview plays.
        let audioOutput: any MediaSampleSource
        let audioSettings: [String: Any]
        if request.audioTracks.count > 1 || (request.audioMix != nil && !request.audioTracks.isEmpty) {
            // A single source keeps its layout, its volume applied.
            let channels = request.audioTracks.count == 1 ? channelCount(of: request.audioTracks[0]) : 2
            audioOutput = try AudioMixdown(tracks: request.audioTracks, mix: request.audioMix, channels: channels,
                                           timeRange: request.timeRange, reader: reader)
            audioSettings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixdown.sampleRate,
                             AVNumberOfChannelsKey: channels,
                             AVEncoderBitRateKey: outputAudioBitrate(trackCount: request.audioTracks.count)]
        } else if let track = request.audioTracks.first {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaExportPump.ExportError.invalidSetup }
            reader.add(output)
            audioOutput = output
            audioSettings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                             AVNumberOfChannelsKey: channelCount(of: track), AVEncoderBitRateKey: audioBitrate]
        } else {
            return MediaExportPump(reader: reader, writer: writer, tracks: tracks,
                                   timeRange: request.timeRange, progress: progress)
        }
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false
        // Add a matched pair or fail; independently skipping input/output
        // used to pair different tracks and could leave one unconsumed.
        guard writer.canAdd(audioInput) else {
            throw MediaExportPump.ExportError.invalidSetup
        }
        writer.add(audioInput)
        tracks.append(.init(output: audioOutput, input: audioInput, requiresSamples: false))
        // startSession(atSourceTime:) makes the selected range start at zero in
        // the resulting file, preserving sample durations and decode timing.
        return MediaExportPump(reader: reader, writer: writer, tracks: tracks,
                               timeRange: request.timeRange, progress: progress)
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
