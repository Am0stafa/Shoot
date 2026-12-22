import AVFoundation
import Foundation

/// The movie of a take, as it goes into a joined one. It reads the file, so
/// make it on a worker queue.
nonisolated struct TakeJoinClip: @unchecked Sendable {
    let asset: AVURLAsset
    let picture: AVAssetTrack
    let formats: [CMFormatDescription]
    let geometry: VideoRenderGeometry.Layout
    /// From the start of the movie to the end of its picture.
    let duration: CMTime
    /// The frame rate it was recorded at, as the time from frame to frame.
    let frameDuration: CMTime
    let microphone: AVAssetTrack?
    let systemAudio: [AVAssetTrack]
    let byteCount: Int64

    init(movie: URL) throws {
        asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let picture = asset.tracks(withMediaType: .video).first,
              let formats = picture.formatDescriptions as? [CMFormatDescription], !formats.isEmpty,
              let geometry = VideoRenderGeometry.layout(sourceSize: picture.naturalSize,
                                                        preferredTransform: picture.preferredTransform),
              picture.timeRange.end.isNumeric, picture.timeRange.end > .zero else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: movie])
        }
        self.picture = picture
        self.formats = formats
        self.geometry = geometry
        duration = picture.timeRange.end
        frameDuration = VideoFrameCadence.declaredDuration(in: asset.metadata) ?? VideoFrameCadence.Inspection(track: picture).duration()
        let sounds = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: \.isEnabled)
        let roles = Self.soundRoles(channels: sounds.map(Self.channelCount))
        microphone = roles.microphone.map { sounds[$0] }
        systemAudio = roles.system.map { sounds[$0] }
        byteCount = ((try? FileManager.default.attributesOfItem(atPath: movie.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The size of its picture, upright.
    var size: CGSize {
        CGSize(width: geometry.uprightSize.width.rounded(), height: geometry.uprightSize.height.rounded())
    }

    /// Whether its frames can stand beside `other`'s in one movie as they are.
    func sharesFormat(with other: TakeJoinClip) -> Bool {
        // The frames of a stream that isn't in playing order can't be cut
        // without looking at their neighbors.
        guard formats.count == 1, other.formats.count == 1, !picture.requiresFrameReordering else { return false }
        return CMFormatDescriptionEqual(formats[0], otherFormatDescription: other.formats[0])
            && picture.naturalSize == other.picture.naturalSize && picture.preferredTransform == other.picture.preferredTransform
    }

    /// Which sound of a take is the microphone. The recorder writes it first,
    /// in mono, and the system's audio after it, in stereo.
    static func soundRoles(channels: [Int]) -> (microphone: Int?, system: [Int]) {
        guard channels.count == 1 else { return channels.isEmpty ? (nil, []) : (0, Array(1..<channels.count)) }
        return channels[0] == 1 ? (0, []) : (nil, [0])
    }

    private static func channelCount(of track: AVAssetTrack) -> Int {
        guard let format = (track.formatDescriptions as? [CMFormatDescription])?.first,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return 2 }
        return Int(description.pointee.mChannelsPerFrame)
    }
}
