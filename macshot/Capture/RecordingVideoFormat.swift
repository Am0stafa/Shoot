import AVFoundation
import VideoToolbox

/// How the picture of a take is recorded, as the user set it. Whatever reads a
/// take afterwards works with any of these choices.
nonisolated enum RecordingVideoFormat {
    static let codecKey = "recordingVideoCodec"
    static let recordsAt1xKey = "recordRetinaAt1x"

    // MARK: Codec

    /// H.264 unless the user chose HEVC, which some browsers and apps can't play.
    static func codec(in defaults: UserDefaults = .standard) -> VideoCodec {
        defaults.string(forKey: codecKey) == "hevc" ? .hevc : .h264
    }

    static func store(_ codec: VideoCodec, in defaults: UserDefaults = .standard) {
        switch codec {
        case .h264: defaults.removeObject(forKey: codecKey)
        case .hevc: defaults.set("hevc", forKey: codecKey)
        }
    }

    /// What the writer tells its encoder: HEVC when it is wanted and the
    /// encoder takes every setting, else the H.264 that takes always had.
    /// - Parameter accepts: Whether an encoder can work with these settings.
    ///   It has to be asked first: `AVAssetWriterInput` raises an exception,
    ///   which nothing can catch, for a setting its encoder doesn't know.
    static func encoding(preferring codec: VideoCodec, width: Int, height: Int, fps: Int,
                         accepts: ([String: Any]) -> Bool) -> (codec: VideoCodec, settings: [String: Any]) {
        if codec == .hevc {
            let settings = hevcSettings(width: width, height: height, fps: fps)
            if accepts(settings) { return (.hevc, settings) }
        }
        return (.h264, VideoEncodingSettings.outputSettings(width: width, height: height, fps: fps,
                                                            codec: .h264, quality: .high))
    }

    /// HEVC at a constant quality instead of a bitrate: a still screen costs
    /// next to nothing, and one that moves gets what it needs.
    ///
    /// Measured on an M1 Max at 1920×1200 and 60 fps against the H.264 above:
    /// a page that is read, typed into and scrolled for 20 s takes 6 MB
    /// instead of 49 and looks the same at five times its size. Pictures that
    /// move all the time take 60% of the bitrate for nearly the same quality.
    /// From 0.78 on they would take as much as with H.264, or more. A limit on the
    /// data rate is no way around that: the encoder ignores the quality then.
    ///
    /// Key frames are most of what a still screen costs, so one every 4 s has
    /// to do. On average, finding a frame between them took no longer than with
    /// H.264.
    private static func hevcSettings(width: Int, height: Int, fps: Int) -> [String: Any] {
        var settings = VideoEncodingSettings.outputSettings(width: width, height: height, fps: fps,
                                                            codec: .hevc, quality: .high)
        settings[AVVideoCompressionPropertiesKey] = [
            AVVideoQualityKey: 0.75,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: max(fps, 1) * 4,
            AVVideoMaxKeyFrameIntervalDurationKey: 4.0,
            AVVideoAllowFrameReorderingKey: false,
        ] as [String: Any]
        return settings
    }

    /// Whether this Mac encodes HEVC in hardware. Software can't keep up with
    /// a screen.
    static func hasHardwareHEVCEncoder(width: Int, height: Int) -> Bool {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        if let session { VTCompressionSessionInvalidate(session) }
        return status == noErr
    }

    // MARK: Scale

    static func recordsAt1x(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: recordsAt1xKey)
    }

    /// The movie's pixels per point of a display: all it has, or one. The
    /// recorded area stays the same, and pointer data and the camera's place
    /// are measured against that area, so only the picture gets smaller.
    static func pixelsPerPoint(backingScale: CGFloat, in defaults: UserDefaults = .standard) -> CGFloat {
        recordsAt1x(in: defaults) ? min(1, backingScale) : backingScale
    }
}
