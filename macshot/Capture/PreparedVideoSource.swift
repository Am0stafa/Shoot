import AVFoundation
import ObjectiveC

/// Source metadata is loaded once, before constructing the editor window.
/// The same asset instance then supplies playback, compositions and exports.
@MainActor
struct PreparedVideoSource {
    private static var leaseKey: UInt8 = 0
    let snapshot: VideoSourceSnapshot
    let asset: AVAsset?
    let pixelSize: CGSize?
    let duration: Double
    let fileSize: Int64
    let encodingSource: VideoExportEncodingPlan.Source?
    /// Source time range of each audio track a player plays
    /// (`playedAudioTracks`), in track order.
    let audioTimeRanges: [CMTimeRange]
    /// The audio tracks the preview plays and every export takes.
    var audioTrackCount: Int { audioTimeRanges.count }

    struct Metadata {
        let size: CGSize
        let duration: Double
        let encodingSource: VideoExportEncodingPlan.Source
        /// Source time range of each audio track a player plays, in track order.
        let audioTimeRanges: [CMTimeRange]
        var audioTrackCount: Int { audioTimeRanges.count }
    }

    /// The audio tracks a player plays, and so the ones the preview, every
    /// export (`VideoCompositionBuilder`) and the editor's track count take:
    /// the enabled tracks, or the first when none is enabled. The others are
    /// alternates, such as another language of a movie, or the separate
    /// sources an OBS recording keeps beside its full mix; summing them would
    /// play every language at once or every source twice. A macshot take
    /// enables both its tracks.
    nonisolated static func playedAudioTracks<Track>(_ tracks: [Track], isEnabled: (Track) -> Bool) -> [Track] {
        let enabled = tracks.filter(isEnabled)
        return enabled.isEmpty ? Array(tracks.prefix(1)) : enabled
    }

    /// Where an audio track has sound to read. Its time range also covers the
    /// quiet before a sound that starts late, as recorded system audio does:
    /// an empty edit. A video trimmed to that quiet was promised a sound that
    /// nothing could fill, and its export failed.
    nonisolated static func soundStretches(_ segments: [AVAssetTrackSegment], of range: CMTimeRange) -> [CMTimeRange] {
        segments.isEmpty ? [range] : segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
    }

    static func load(_ snapshot: VideoSourceSnapshot) async throws -> PreparedVideoSource {
        try Task.checkCancellation()
        let fileSize = try await MediaExportIO.perform {
            let attributes = try FileManager.default.attributesOfItem(atPath: snapshot.mediaURL.path)
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        try Task.checkCancellation()
        if snapshot.mediaURL.pathExtension.lowercased() == "gif" {
            return PreparedVideoSource(snapshot: snapshot, asset: nil, pixelSize: nil, duration: 0,
                                       fileSize: fileSize, encodingSource: nil, audioTimeRanges: [])
        }
        let asset = AVURLAsset(url: snapshot.mediaURL)
        // AVPlayer/AVAssetImageGenerator can finish reads after the editor has
        // released its own reference. The asset keeps its backing file alive.
        objc_setAssociatedObject(asset, &leaseKey, snapshot.lease, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let metadata = try await loadMetadata(for: asset)
        return PreparedVideoSource(snapshot: snapshot, asset: asset,
                                   pixelSize: metadata.size, duration: metadata.duration,
                                   fileSize: fileSize, encodingSource: metadata.encodingSource,
                                   audioTimeRanges: metadata.audioTimeRanges)
    }

    /// Cancel AVFoundation's property loading as well as the Swift task. The
    /// asset retains its backing-file lease while its readers finish unwinding.
    static func loadMetadata(for asset: AVURLAsset) async throws -> Metadata {
        let cancellation = LoadingCancellation(asset: asset)
        return try await withTaskCancellationHandler(operation: {
            do {
                try Task.checkCancellation()
                let tracks = try await asset.load(.tracks)
                guard let video = tracks.first(where: { $0.mediaType == .video }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let size = try await video.load(.naturalSize)
                let transform = try await video.load(.preferredTransform)
                let range = try await video.load(.timeRange)
                let bitrate = (try? await video.load(.estimatedDataRate)) ?? 0
                let fps = (try? await video.load(.nominalFrameRate)) ?? 0
                let frameDuration = (try? await video.load(.minFrameDuration)) ?? .invalid
                let formats = (try? await video.load(.formatDescriptions)) ?? []
                let metadata = (try? await asset.load(.metadata)) ?? []
                let cadence: CMTime
                if let declared = VideoFrameCadence.declaredDuration(in: metadata) {
                    cadence = declared
                } else {
                    let inspection = VideoFrameCadence.Inspection(track: video)
                    cadence = try await MediaExportIO.perform { inspection.duration() }
                }
                // Only the audio a player plays counts, as every export takes
                // only that; each track's range lets the size estimate leave
                // out a track the trimmed timeline has no sound from.
                var audio: [(track: AVAssetTrack, enabled: Bool)] = []
                for track in tracks where track.mediaType == .audio {
                    let enabled = (try? await track.load(.isEnabled)) ?? true
                    audio.append((track: track, enabled: enabled))
                }
                var audioTimeRanges: [CMTimeRange] = []
                for played in PreparedVideoSource.playedAudioTracks(audio, isEnabled: { $0.enabled }) {
                    let range = (try? await played.track.load(.timeRange)) ?? .invalid
                    let sound = PreparedVideoSource.soundStretches((try? await played.track.load(.segments)) ?? [], of: range)
                    audioTimeRanges.append(sound.dropFirst().reduce(sound.first ?? .invalid) { CMTimeRangeGetUnion($0, otherRange: $1) })
                }
                try Task.checkCancellation()
                guard let geometry = VideoRenderGeometry.layout(sourceSize: size, preferredTransform: transform),
                      range.duration.isNumeric, range.duration.seconds > 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return Metadata(size: geometry.uprightSize, duration: range.duration.seconds,
                    encodingSource: .init(size: geometry.uprightSize, averageBitrate: Double(bitrate),
                        codec: formats.first.map { CMFormatDescriptionGetMediaSubType($0) },
                        nominalFPS: Double(fps), minimumFrameDuration: frameDuration.seconds,
                        frameDuration: cadence),
                    audioTimeRanges: audioTimeRanges)
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }, onCancel: { cancellation.cancel() })
    }

    private struct LoadingCancellation: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated func cancel() { asset.cancelLoading() }
    }
}
