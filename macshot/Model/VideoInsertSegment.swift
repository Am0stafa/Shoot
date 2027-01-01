import CoreGraphics
import Foundation

/// Something shown between two moments of the recording: another clip, a
/// picture or a title card. Like a freeze it uses no source time: when the
/// edit reaches `atTime` the recording waits while the insert plays for
/// `duration` seconds of output. One inside or at the edge of a cut plays
/// where the cut was, so a cut never swallows it. One exactly at the trim's
/// start is an intro and plays first, one exactly at its end is an outro and
/// plays last, and moving a trim edge takes them along. Anything outside the
/// trim isn't played, like the footage around it.
final class VideoInsertSegment: Codable {

    enum Kind: String, Codable, CaseIterable {
        case clip, picture, card
    }

    enum Fit: String, Codable, CaseIterable {
        /// The whole picture, with the project's background around it.
        case fit
        /// Covers the frame; the edges may be cropped.
        case fill
    }

    /// Text of a title card.
    struct Card: Codable, Equatable {
        var title = ""
        var subtitle = ""
        /// Draws on the project's own background; else on `background`.
        var usesProjectBackground = true
        var background = VideoRGBA(0.07, 0.07, 0.08)
        var textColor = VideoRGBA.white

        init() {}

        private enum CodingKeys: String, CodingKey { case title, subtitle, usesProjectBackground, background, textColor }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.decode(.title, or: "")
            subtitle = c.decode(.subtitle, or: "")
            usesProjectBackground = c.decode(.usesProjectBackground, or: true)
            background = c.decode(.background, or: VideoRGBA(0.07, 0.07, 0.08))
            textColor = c.decode(.textColor, or: .white)
        }
    }

    static let minDuration: Double = 0.2
    static let maxStillDuration: Double = 60
    static let defaultStillDuration: Double = 3
    static let defaultTransition: Double = 0.3
    static let maxTransition: Double = 2

    var id: UUID
    var kind: Kind
    /// Source-clock moment the recording waits at.
    var atTime: Double
    /// Output-clock seconds it plays.
    var duration: Double
    /// File name inside the project folder; empty for a title card.
    var fileName: String
    var displayName: String
    /// Seconds skipped at the head of a clip.
    var mediaStart: Double
    /// Length of the clip's file (0 for pictures and cards).
    var mediaDuration: Double
    /// Upright pixel size of the media.
    var mediaSize: CGSize
    var fit: Fit
    /// Linear gain of a clip's own sound; 0 mutes it.
    var volume: Double
    /// Seconds it dissolves in from the recording and back out; 0 cuts hard.
    var transition: Double
    var card: Card
    /// Whether the clip has sound of its own.
    var hasAudio: Bool
    /// Average bits per second of an H.264 clip's picture, 0 when unknown or
    /// another codec: what an export's size estimate and bitrate go by.
    var mediaBitrate: Double

    init(id: UUID = UUID(), kind: Kind, atTime: Double, duration: Double, fileName: String = "", displayName: String = "",
         mediaStart: Double = 0, mediaDuration: Double = 0, mediaSize: CGSize = CGSize(width: 1, height: 1),
         fit: Fit = .fit, volume: Double = 1, transition: Double = VideoInsertSegment.defaultTransition,
         card: Card = Card(),
         hasAudio: Bool = false,
         mediaBitrate: Double = 0) {
        self.id = id
        self.kind = kind
        self.atTime = atTime
        self.duration = duration
        self.fileName = fileName
        self.displayName = displayName
        self.mediaStart = mediaStart
        self.mediaDuration = mediaDuration
        self.mediaSize = mediaSize
        self.fit = fit
        self.volume = volume
        self.transition = transition
        self.card = card
        self.hasAudio = hasAudio
        self.mediaBitrate = mediaBitrate
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, atTime, duration, fileName, displayName, mediaStart, mediaDuration, mediaSize, fit, volume, transition, card
        case hasAudio
        case mediaBitrate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        kind = c.decode(.kind, or: .card)
        atTime = c.decode(.atTime, or: 0)
        fileName = c.decode(.fileName, or: "")
        displayName = c.decode(.displayName, or: fileName)
        let media = c.decode(.mediaDuration, or: 0.0)
        mediaDuration = media.isFinite ? max(0, media) : 0
        let head = c.decode(.mediaStart, or: 0.0)
        mediaStart = head.isFinite ? max(0, head) : 0
        let length = c.decode(.duration, or: Self.defaultStillDuration)
        duration = length.isFinite ? max(Self.minDuration, length) : Self.defaultStillDuration
        let size = c.decode(.mediaSize, or: CGSize(width: 1, height: 1))
        mediaSize = size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
            ? size : CGSize(width: 1, height: 1)
        fit = c.decode(.fit, or: .fit)
        volume = VideoProjectLimits.clamp(c.decode(.volume, or: 1), VideoAudioClip.volumeRange, 1)
        transition = VideoProjectLimits.clamp(c.decode(.transition, or: Self.defaultTransition), 0...Self.maxTransition, Self.defaultTransition)
        card = c.decode(.card, or: Card())
        hasAudio = c.decode(.hasAudio, or: kind == .clip)
        let bitrate = c.decode(.mediaBitrate, or: 0.0)
        mediaBitrate = bitrate.isFinite ? max(0, bitrate) : 0
    }

    /// Longest the insert can play: a clip's own footage, or a minute for a still.
    var maxDuration: Double {
        kind == .clip ? max(Self.minDuration, mediaDuration - mediaStart) : Self.maxStillDuration
    }

    /// Whether the insert has what it needs to be shown.
    var isComplete: Bool { kind == .card || !fileName.isEmpty }

    // MARK: Trimming

    /// Sets how long it plays: to a twentieth of a second, as fine as anyone
    /// can set it, but a clip played to its end keeps every last frame.
    func setLength(_ seconds: Double) {
        let step = 0.05
        duration = seconds >= maxDuration - step / 2 ? maxDuration : max(Self.minDuration, (seconds / step).rounded() * step)
    }

    /// Lets a clip begin `seconds` into its file. Its end stays.
    /// - Parameter exactly: Not rounded to what a slider can set.
    func trimHead(to seconds: Double, exactly: Bool = false) {
        let end = mediaStart + duration
        mediaStart = min(max(0, exactly ? seconds : (seconds * 20).rounded() / 20), max(0, end - Self.minDuration))
        duration = end - mediaStart
    }

    /// Lets a clip end `seconds` into its file.
    func trimTail(to seconds: Double, exactly: Bool = false) {
        guard exactly else { return setLength(seconds - mediaStart) }
        duration = min(maxDuration, max(Self.minDuration, seconds - mediaStart))
    }
}
