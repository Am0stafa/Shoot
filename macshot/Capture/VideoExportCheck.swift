import AVFoundation

/// Compares a finished file with what its export planned, before it takes
/// the place of an earlier one. A writer can report success for a file that
/// lost its end, its sound or some of its frames, and nobody would notice
/// until it is uploaded.
nonisolated enum VideoExportCheck {
    struct Plan: Equatable, Sendable {
        let duration: Double
        /// Nil for a sound alone.
        var picture: Picture?
        var soundTracks = 0

        /// Frames the file gets; nil when it has none, or keeps its source's.
        var frames: Int? {
            picture?.frameDuration.map { VideoExportCheck.frameCount(duration: duration, frameDuration: $0) }
        }
    }

    struct Picture: Equatable, Sendable {
        let size: CGSize
        /// How long each frame shows; nil when the export copies the frames
        /// of its source as they come.
        var frameDuration: Double?
        /// Nil when it isn't known, as for a GIF.
        var codec: CMVideoCodecType?
    }

    enum Problem: Equatable, Sendable {
        case unreadable
        /// The file's index names samples past its end.
        case truncated
        case duration(planned: Double, written: Double)
        case frames(planned: Int, written: Int)
        case size(planned: CGSize, written: CGSize)
        case codec
        case sound(planned: Int, written: Int)
    }

    /// Frames a movie of that length has: one for every tick that starts in it.
    static func frameCount(duration: Double, frameDuration: Double) -> Int {
        guard duration.isFinite, frameDuration.isFinite, duration > 0, frameDuration > 0 else { return 0 }
        return max(1, Int(min((duration / frameDuration - 0.001).rounded(.up), 1e12)))
    }

    // Both read the file: call them on a worker.

    static func problem(inMovie url: URL, plan: Plan) -> Problem? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let pictures = asset.tracks(withMediaType: .video), sounds = asset.tracks(withMediaType: .audio)
        guard asset.isReadable, asset.duration.isNumeric, !pictures.isEmpty || !sounds.isEmpty else { return .unreadable }
        // Sound is written in packets of a fiftieth of a second.
        let tolerance = max(plan.picture?.frameDuration ?? 0, 0.05)
        guard abs(asset.duration.seconds - plan.duration) <= tolerance else {
            return .duration(planned: plan.duration, written: asset.duration.seconds)
        }
        let heard = sounds.filter { $0.timeRange.duration.isNumeric && $0.timeRange.duration.seconds > 0 }
        guard heard.count == plan.soundTracks else { return .sound(planned: plan.soundTracks, written: heard.count) }
        guard let picture = plan.picture else {
            return pictures.isEmpty ? lostSamples(of: sounds, in: url) : .codec
        }
        guard pictures.count == 1, let track = pictures.first else { return .codec }
        guard track.naturalSize == picture.size else { return .size(planned: picture.size, written: track.naturalSize) }
        if let codec = picture.codec {
            let formats = track.formatDescriptions as? [CMFormatDescription] ?? []
            guard !formats.isEmpty, formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == codec }) else { return .codec }
        }
        if let planned = plan.frames {
            let written = sampleCount(of: track)
            guard abs(written - planned) <= 1 else { return .frames(planned: planned, written: written) }
        }
        return lostSamples(of: pictures + sounds, in: url)
    }

    /// Read from the file's index: no frame is decoded.
    private static func sampleCount(of track: AVAssetTrack) -> Int {
        guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return 0 }
        // Stops at the last sample. Larger counts overflow inside
        // AVFoundation: Int64.max reports -1 steps.
        return Int(cursor.stepInDecodeOrder(byCount: Int64(Int32.max))) + 1
    }

    /// A movie with its index first opens and plays even when its end is
    /// missing, so the last sample of every track must lie inside the file.
    private static func lostSamples(of tracks: [AVAssetTrack], in url: URL) -> Problem? {
        guard let length = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return .unreadable }
        for track in tracks {
            guard let range = track.makeSampleCursorAtLastSampleInDecodeOrder()?.currentSampleStorageRange,
                  range.length > 0 else { continue }
            if range.offset + range.length > Int64(length) { return .truncated }
        }
        return nil
    }

    static func problem(inGIF url: URL, plan: Plan) -> Problem? {
        guard let picture = plan.picture, let file = GIFFile(contentsOf: url), file.frames > 0 else { return .unreadable }
        let size = CGSize(width: file.width, height: file.height)
        guard size == picture.size else { return .size(planned: picture.size, written: size) }
        // Unchanged frames extend the one before them, so only their time counts.
        let written = Double(file.hundredths) / 100
        guard abs(written - plan.duration) <= max(picture.frameDuration ?? 0, 0.05) else {
            return .duration(planned: plan.duration, written: written)
        }
        return nil
    }
}

/// An export that didn't work out, in the user's words.
struct VideoExportFailure: LocalizedError, Equatable {
    let message: String
    nonisolated var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    init(_ problem: VideoExportCheck.Problem) {
        switch problem {
        case .unreadable:
            message = L("The finished file can't be read.")
        case .truncated:
            message = L("The end of the finished file is missing.")
        case .duration(let planned, let written):
            message = String(format: L("The finished file lasts %@ instead of %@."), Self.seconds(written), Self.seconds(planned))
        case .frames(let planned, let written):
            message = String(format: L("The finished file has %d frames instead of %d."), written, planned)
        case .size(let planned, let written):
            message = String(format: L("The finished file is %@ instead of %@."), Self.pixels(written), Self.pixels(planned))
        case .codec:
            message = L("The finished file has the wrong format.")
        case .sound:
            message = L("The sound of the finished file is missing or wrong.")
        }
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.2f s", locale: Locale.current, value) }
    private static func pixels(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height))" }
}
