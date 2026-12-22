import Foundation

/// Sounds that Studio adds to the clicks and key presses of a recording. Off
/// until someone turns them on.
nonisolated struct VideoSoundEffectsStyle: Codable, Equatable, Sendable {
    var clicks = false
    /// Only when keys were pressed counts, never which ones.
    var keys = false
    /// 1 is as loud as they are made.
    var volume = 1.0

    init() {}

    private enum CodingKeys: String, CodingKey { case clicks, keys, volume }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clicks = c.decode(.clicks, or: false)
        keys = c.decode(.keys, or: false)
        volume = VideoProjectLimits.clamp(c.decode(.volume, or: 1), VideoAudioClip.volumeRange, 1)
    }
}
