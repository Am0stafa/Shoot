import AVFoundation
import VideoToolbox

/// Offline compression has a source bitrate to consult; live capture does not.
/// These are encoder targets, not guarantees about file size or visual quality.
nonisolated struct VideoExportEncodingPlan: Sendable {
    struct Source: Sendable {
        let size: CGSize
        let averageBitrate: Double
        let codec: CMVideoCodecType?
        let nominalFPS: Double
        let minimumFrameDuration: Double
        var frameDuration: CMTime = .invalid
    }

    let width: Int
    let height: Int
    let fps: Int
    let videoBitrate: Int
    let quality: VideoQuality
    let codec: VideoCodec
    let supportsSizeEstimate: Bool
    /// The bitrate is what a size limit leaves, whatever the encoder.
    var isLimited = false

    /// A plan that spends exactly `bitrate`, for a movie that has to fit
    /// under a size (`VideoExportSizePlan`).
    static func limited(width: Int, height: Int, frameDuration: CMTime, bitrate: Int, codec: VideoCodec) -> VideoExportEncodingPlan {
        VideoExportEncodingPlan(width: width, height: height,
                                fps: SafeNumerics.frameRate(Float(1 / frameDuration.seconds)), videoBitrate: bitrate,
                                quality: .high, codec: codec, supportsSizeEstimate: false, isLimited: true)
    }

    static func make(source: Source, scale: Double, quality: VideoQuality,
                     sourceDuration: Double, outputDuration: Double,
                     codec: VideoCodec = .h264) -> VideoExportEncodingPlan? {
        guard source.size.width.isFinite, source.size.height.isFinite,
              source.size.width >= 2, source.size.height >= 2,
              source.size.width <= 32_768, source.size.height <= 32_768,
              scale.isFinite, scale > 0, scale <= 1,
              sourceDuration.isFinite, sourceDuration > 0,
              outputDuration.isFinite, outputDuration > 0 else { return nil }
        let (width, height) = VideoEncodingSettings.evenDimensions(
            width: source.size.width * scale, height: source.size.height * scale)
        let minimum = source.minimumFrameDuration.isFinite && (0.001...1).contains(source.minimumFrameDuration)
            ? CMTime(seconds: source.minimumFrameDuration, preferredTimescale: 1_000_000_000) : .invalid
        let cadence = VideoFrameCadence.isUsable(source.frameDuration) ? source.frameDuration
            : VideoFrameCadence.duration(minimum: minimum, nominalRate: Float(source.nominalFPS))
        let fps = SafeNumerics.frameRate(Float(1 / cadence.seconds))
        let floor: Double
        let sourceRatio: Double
        switch quality {
        case .low: floor = 64_000; sourceRatio = 0.5
        case .medium: floor = 128_000; sourceRatio = 0.8
        case .high: floor = 256_000; sourceRatio = 1
        }
        // No multi-megabit live-capture minimum for an already compressed clip.
        var target = quality == .high ? highBitrate(width: width, height: height, fps: Double(fps))
            : Double(width) * Double(height) * Double(fps) * quality.bitsPerPixelPerFrame
        // An average across long idle gaps is not a useful active-frame budget.
        // Only cap against comparable H.264 sources with a near-uniform cadence.
        // HEVC/other codecs use the pixel budget rather than an assumed codec ratio.
        let cadenceCoverage = source.nominalFPS * source.minimumFrameDuration
        let comparableSource = source.codec == kCMVideoCodecType_H264
            && source.averageBitrate.isFinite && source.averageBitrate > 0
            && cadenceCoverage.isFinite && (0.9...1.1).contains(cadenceCoverage)
        // High is not capped: a zoom or a background needs many times the
        // bits of the still screen it is drawn over, and pictures that need
        // less stop at `lowestQuantizer` by themselves.
        if comparableSource, quality != .high {
            let areaRatio = Double(width) * Double(height) / (source.size.width * source.size.height)
            let speedAllowance = min(10, max(1, sourceDuration / outputDuration))
            // Fewer frames than the source has take fewer bits.
            let kept = min(1, 1 / (cadence.seconds * source.nominalFPS))
            target = min(target, source.averageBitrate * sourceRatio * pow(areaRatio, 0.75) * speedAllowance * pow(kept, 0.8))
        }
        if codec == .hevc { target *= hevcShare }
        let bitrate = Int(min(Double(quality.maxBitrate), max(floor, target)).rounded())
        return VideoExportEncodingPlan(width: width, height: height, fps: fps,
                                       videoBitrate: bitrate, quality: quality, codec: codec,
                                       supportsSizeEstimate: comparableSource && quality != .high && codec == .h264)
    }

    // MARK: Encoder settings

    /// High's average bitrate for an encoder that looks ahead.
    ///
    /// About 1.25 times what AVFoundation's best-quality preset, which High
    /// used to be, spends on the same picture. Measured on scrolling text and
    /// on moving photos from 1080p30 to 4K60: there the color is as good as
    /// the preset's and the picture 3 to 6 dB better. More pixels or frames
    /// need fewer bits each, hence the powers.
    private static func highBitrate(width: Int, height: Int, fps: Double) -> Double {
        13_400_000 * pow(Double(width) * Double(height) / (1920 * 1080), 0.7) * pow(fps / 30, 0.8)
    }

    /// What High spends on a picture: more is never of use.
    static func bestBitrate(width: Int, height: Int, fps: Double, codec: VideoCodec) -> Double {
        min(Double(VideoQuality.high.maxBitrate),
            highBitrate(width: width, height: height, fps: fps) * (codec == .hevc ? hevcShare : 1))
    }

    /// HEVC's share of the H.264 bitrate for about the same quality. Apple's
    /// hardware encoder gains less on screens than HEVC is known for.
    private static let hevcShare = 0.75

    /// Frames the encoder sees before it decides on one. Screens change all
    /// at once and then hold still, which a rate control that only looks back
    /// pays for with a blurry second after every change.
    private static let lookAheadFrames = 16
    /// What an encoder without look-ahead needs of High's bitrate to stay
    /// clear of the preset's quality.
    private static let withoutLookAhead = 1.6
    /// The finest quantizer, around 50 dB: no difference is visible below it,
    /// and a still screen would otherwise fill its whole bitrate with noise.
    private static let lowestQuantizer = 18

    /// Settings every encoder of `codec` takes.
    var outputSettings: [String: Any] {
        var settings = VideoEncodingSettings.outputSettings(
            width: width, height: height, fps: fps, codec: codec, quality: quality)
        var compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        compression[AVVideoAverageBitRateKey] = videoBitrate
        // Nobody waits for a file's frames one by one: referring to later
        // frames and fewer key frames make the same bits go further.
        compression[AVVideoAllowFrameReorderingKey] = true
        compression[AVVideoMaxKeyFrameIntervalKey] = max(fps, 1) * 2
        compression[AVVideoMaxKeyFrameIntervalDurationKey] = 2.0
        settings[AVVideoCompressionPropertiesKey] = compression
        return settings
    }

    /// The best settings the encoder at hand takes. Look-ahead and the
    /// quantizer limit are missing before macOS 15 and 13, on some Intel Macs
    /// and in the software encoder large pictures get, and
    /// `AVAssetWriterInput` raises an exception, which nothing can catch, for
    /// a setting its encoder doesn't know. So each one is asked about first.
    /// - Parameter accepts: `AVAssetWriter.canApply(outputSettings:forMediaType:)`
    ///   of the writer. The first question loads the encoder (a quarter of a
    ///   second): ask off the main thread.
    func outputSettings(accepts: ([String: Any]) -> Bool) -> [String: Any] {
        var settings = outputSettings
        func adopt(_ key: CFString, _ value: Int) -> Bool {
            var candidate = settings
            var compression = candidate[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
            compression[key as String] = value
            candidate[AVVideoCompressionPropertiesKey] = compression
            guard accepts(candidate) else { return false }
            settings = candidate
            return true
        }
        var looksAhead = false
        if #available(macOS 15.0, *) {
            looksAhead = adopt(kVTCompressionPropertyKey_SuggestedLookAheadFrameCount, Self.lookAheadFrames)
        }
        if !looksAhead, quality == .high, !isLimited {
            let bitrate = min(Double(quality.maxBitrate), Double(videoBitrate) * Self.withoutLookAhead)
            _ = adopt(AVVideoAverageBitRateKey as CFString, Int(bitrate.rounded()))
        }
        if #available(macOS 13.0, *) {
            _ = adopt(kVTCompressionPropertyKey_MinAllowedFrameQP, Self.lowestQuantizer)
        }
        return settings
    }

    /// A source-informed approximation including the export's one audio track
    /// (`audioBitrate` 0 without audio; several sources are mixed into one).
    /// Sparse/unknown/different-codec sources use a pixel-based encoder budget,
    /// which can exceed actual output by orders of magnitude. Do not present
    /// that fallback budget as a file-size prediction.
    func estimatedBytes(duration: Double, audioBitrate: Int) -> Int64? {
        guard supportsSizeEstimate, duration.isFinite, duration > 0, audioBitrate >= 0 else { return nil }
        let rate = Double(videoBitrate) + Double(audioBitrate)
        let bytes = rate * duration / 8 * 1.03 + 16_384
        guard bytes.isFinite, bytes > 0, bytes < Double(Int64.max) else { return nil }
        return Int64(bytes.rounded(.up))
    }
}
