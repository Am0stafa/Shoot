import Foundation

/// A sound on the timeline that isn't part of the recording: a voice-over
/// spoken over the edit, or music and effects from a file. The media lives in
/// the project folder, like an overlay's.
///
/// Timing is an overlay's too: the clip starts when the edit reaches source
/// time `startTime`, then plays in real time for `duration` seconds of output.
/// Cuts, speed changes and freezes under it never chop it or change its pitch.
/// A clip whose start is cut out or trimmed away starts at the next moment
/// the edit keeps, so removing the silence at the head of a take doesn't take
/// the music with it.
final class VideoAudioClip: Codable {

    enum Kind: String, Codable, CaseIterable {
        case voiceover, music
    }

    static let minDuration: Double = 0.2
    /// Linear gain; 1 plays the file as it is.
    nonisolated static let volumeRange: ClosedRange<Double> = 0...2
    static let maxFade: Double = 10

    var id: UUID
    var kind: Kind
    /// File name inside the project folder.
    var fileName: String
    /// Name of the file the user picked, for display.
    var displayName: String
    /// Source-clock time at which the clip starts.
    var startTime: Double
    /// Output-clock seconds it plays.
    var duration: Double
    /// Seconds skipped at the head of the file.
    var mediaStart: Double
    /// Length of the file.
    var mediaDuration: Double
    var volume: Double
    var fadeIn: Double
    var fadeOut: Double
    /// Starts over when the file ends, so a short track can fill a long video.
    var loops: Bool
    /// Plays quieter while someone speaks.
    var ducks: Bool

    init(id: UUID = UUID(), kind: Kind, fileName: String, displayName: String, startTime: Double, duration: Double,
         mediaStart: Double = 0, mediaDuration: Double, volume: Double = 1, fadeIn: Double = 0, fadeOut: Double = 0,
         loops: Bool = false, ducks: Bool = false) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.displayName = displayName
        self.startTime = startTime
        self.duration = duration
        self.mediaStart = mediaStart
        self.mediaDuration = mediaDuration
        self.volume = VideoProjectLimits.clamp(volume, Self.volumeRange, 1)
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.loops = loops
        self.ducks = ducks
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, fileName, displayName, startTime, duration, mediaStart, mediaDuration
        case volume, fadeIn, fadeOut, loops, ducks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        kind = c.decode(.kind, or: .music)
        fileName = c.decode(.fileName, or: "")
        displayName = c.decode(.displayName, or: fileName)
        startTime = c.decode(.startTime, or: 0)
        let media = c.decode(.mediaDuration, or: 0.0)
        mediaDuration = media.isFinite ? max(0, media) : 0
        let head = c.decode(.mediaStart, or: 0.0)
        mediaStart = head.isFinite ? max(0, head) : 0
        let length = c.decode(.duration, or: mediaDuration)
        duration = length.isFinite ? max(Self.minDuration, length) : max(Self.minDuration, mediaDuration)
        volume = VideoProjectLimits.clamp(c.decode(.volume, or: 1), Self.volumeRange, 1)
        fadeIn = VideoProjectLimits.clamp(c.decode(.fadeIn, or: 0), 0...Self.maxFade, 0)
        fadeOut = VideoProjectLimits.clamp(c.decode(.fadeOut, or: 0), 0...Self.maxFade, 0)
        loops = c.decode(.loops, or: false)
        ducks = c.decode(.ducks, or: false)
    }

    /// Whether it plays quieter while someone speaks. A voice-over is someone
    /// speaking.
    var makesWay: Bool { ducks && kind != .voiceover }

    /// Longest the clip can play: to the end of its file, or as long as the
    /// video when it loops.
    var maxDuration: Double {
        loops ? .greatestFiniteMagnitude : max(Self.minDuration, mediaDuration - mediaStart)
    }
}

/// How the recording's own sound plays in one edit. Kept per project, not in
/// the remembered look: a quiet microphone in one take says nothing about the
/// next one.
nonisolated struct VideoAudioSettings: Codable, Equatable, Sendable {
    /// Linear gains, 1 = as recorded.
    var microphoneVolume: Double = 1
    var systemVolume: Double = 1
    /// Reduces steady background noise in the microphone and evens out its level.
    var cleansMicrophone = false
    /// 0…1: how far ducking clips drop while someone speaks.
    var duckAmount: Double = 0.7

    static let volumeRange: ClosedRange<Double> = 0...2

    init() {}

    /// Whether the recording doesn't simply play as it was recorded.
    var changesSound: Bool { microphoneVolume != 1 || systemVolume != 1 || cleansMicrophone }

    private enum CodingKeys: String, CodingKey { case microphoneVolume, systemVolume, cleansMicrophone, duckAmount }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        microphoneVolume = VideoProjectLimits.clamp(c.decode(.microphoneVolume, or: 1), Self.volumeRange, 1)
        systemVolume = VideoProjectLimits.clamp(c.decode(.systemVolume, or: 1), Self.volumeRange, 1)
        cleansMicrophone = c.decode(.cleansMicrophone, or: false)
        duckAmount = VideoProjectLimits.clamp(c.decode(.duckAmount, or: 0.7), 0...1, 0.7)
    }
}
