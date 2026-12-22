import AVFoundation
import UniformTypeIdentifiers
import VideoToolbox

/// A kind of file Studio exports. Its extension, file type, encoder and what
/// the export panel offers for it all follow from this one value.
///
/// The raw values are stored with the settings and in presets: never rename one.
nonisolated enum VideoExportFormat: String, CaseIterable, Sendable {
    /// H.264, which plays everywhere.
    case mp4
    /// Smaller files for the same quality, on Apple devices and in recent browsers.
    case hevc
    /// Large files for editing apps.
    case prores422
    /// The same with transparency.
    case prores4444
    case gif
    /// The sound alone.
    case audio

    var fileExtension: String {
        switch self {
        case .mp4, .hevc: return "mp4"
        case .prores422, .prores4444: return "mov"
        case .gif: return "gif"
        case .audio: return "m4a"
        }
    }

    var contentType: UTType {
        switch self {
        case .mp4, .hevc: return .mpeg4Movie
        case .prores422, .prores4444: return .quickTimeMovie
        case .gif: return .gif
        // `.mpeg4Audio` belongs to "mp4": a save panel would name the sound so.
        case .audio: return UTType(AVFileType.m4a.rawValue) ?? .mpeg4Audio
        }
    }

    /// The file AVFoundation writes; nil for a GIF, which it can't.
    var fileType: AVFileType? {
        switch self {
        case .mp4, .hevc: return .mp4
        case .prores422, .prores4444: return .mov
        case .gif: return nil
        case .audio: return .m4a
        }
    }

    /// The picture's encoding, as its files name it; nil without a picture
    /// and for a GIF. HEVC is tagged `hvc1`, the tag QuickTime and Safari open.
    var codecType: CMVideoCodecType? {
        switch self {
        case .mp4: return kCMVideoCodecType_H264
        case .hevc: return kCMVideoCodecType_HEVC
        case .prores422: return kCMVideoCodecType_AppleProRes422
        case .prores4444: return kCMVideoCodecType_AppleProRes4444
        case .gif, .audio: return nil
        }
    }

    /// The encoder whose bitrate the quality and size limit choose. ProRes
    /// spends whatever a picture needs.
    var compression: VideoCodec? {
        switch self {
        case .mp4: return .h264
        case .hevc: return .hevc
        case .prores422, .prores4444, .gif, .audio: return nil
        }
    }

    var isProRes: Bool { self == .prores422 || self == .prores4444 }
    var hasPicture: Bool { self != .audio }
    var hasSound: Bool { self != .gif }
    /// Whether transparent parts of the canvas stay transparent in the file.
    var keepsTransparency: Bool { self == .prores4444 }

    /// The largest canvas side it is rendered at. H.264 encoders are reliable
    /// up to 4096 pixels; the others take a 5K or 6K screen as it is.
    var maximumDimension: CGFloat {
        switch self {
        case .hevc, .prores422, .prores4444: return 8192
        case .mp4, .gif, .audio: return VideoSceneGeometry.maxDimension
        }
    }

    /// Writer settings of a ProRes picture. Its encoder has no bitrate to
    /// choose and refuses every compression setting.
    func proResSettings(size: CGSize) -> [String: Any] {
        [
            AVVideoCodecKey: self == .prores4444 ? AVVideoCodecType.proRes4444 : .proRes422,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: VideoEncodingSettings.colorProperties,
        ]
    }

    /// The most a ProRes picture takes. Nil for other formats.
    ///
    /// What the encoder allows a picture goes up in steps with its size.
    /// Measured on dense text, large text and noise, plus a twentieth; the
    /// data rates Apple publishes (147 and 330 Mbit/s at 1080p 29.97) are
    /// what it aims at, and text goes over them.
    func proResBitrate(size: CGSize, frameDuration: Double) -> Double? {
        guard isProRes, frameDuration > 0 else { return nil }
        let pixels = size.width * size.height
        let megabits: (prores422: Double, prores4444: Double)
        switch pixels {
        case ...(640 * 360): megabits = (1.6, 3.4)
        case ...(1280 * 720): megabits = (2.6, 5.8)
        case ...(1920 * 1080): megabits = (5.6, 11.6)
        default: megabits = (pixels / 1_000_000 * 2.65, pixels / 1_000_000 * 5.6)
        }
        return (self == .prores4444 ? megabits.prores4444 : megabits.prores422) * 1_000_000 / frameDuration
    }

    /// Name in the format menu.
    @MainActor var title: String {
        switch self {
        case .mp4: return "MP4"
        case .hevc: return "MP4 (HEVC)"
        case .prores422: return "ProRes 422"
        case .prores4444: return "ProRes 4444"
        case .gif: return "GIF"
        case .audio: return L("Audio only")
        }
    }

    /// What it is good for, under the format menu.
    @MainActor var hint: String {
        switch self {
        case .mp4: return L("Plays everywhere.")
        case .hevc: return L("Smaller files. Older apps and browsers may not play them.")
        case .prores422: return L("Large files for editing apps.")
        case .prores4444: return L("Large files for editing apps. The background can be transparent.")
        case .gif: return L("Plays by itself in documents and chats, without sound.")
        case .audio: return L("The sound of the video, without a picture.")
        }
    }

    /// The formats this Mac can encode, in menu order.
    static let available: [VideoExportFormat] = {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr, let encoders = list as? [[String: Any]] else {
            return [.mp4, .gif, .audio]
        }
        let types = Set(encoders.compactMap { ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value })
        return allCases.filter { format in format.codecType.map(types.contains) ?? true }
    }()
}
