import AVFoundation
import UniformTypeIdentifiers

/// The export size the user picked, kept as an intent so it means the same
/// thing on the next canvas (another take, padding, aspect or crop): the
/// whole canvas, the size it had on screen, or a long edge in pixels.
enum VideoExportResolution: Equatable {
    case original
    /// The canvas at its on-screen (point) size, at most
    /// `pointSizeLongEdgeLimit` pixels long. GIF's default, like Record GIF.
    case pointSize
    case longEdge(Int)

    static let longEdges = [3840, 2560, 1920, 1280, 960, 640]
    static let pointSizeLongEdgeLimit = 1280

    /// "original", "points" or the long edge in pixels.
    var storedValue: String {
        switch self {
        case .original: return "original"
        case .pointSize: return "points"
        case .longEdge(let pixels): return String(pixels)
        }
    }

    init?(storedValue: String) {
        switch storedValue {
        case "original": self = .original
        case "points": self = .pointSize
        default:
            guard let pixels = Int(storedValue), Self.longEdges.contains(pixels) else { return nil }
            self = .longEdge(pixels)
        }
    }
}

/// The resolution menu for one canvas, and what each intent selects on it.
/// Save, Copy, Upload and the menu all resolve through here, so an export is
/// always exactly the size the menu shows.
enum VideoExportResolutionMenu {
    struct Choice: Equatable {
        let resolution: VideoExportResolution
        /// Scale relative to the exact native canvas.
        let scale: CGFloat
    }

    /// A long edge this close to the canvas's is not offered: it would
    /// resample for no real saving.
    static let minimumReduction: CGFloat = 0.98

    /// - Parameters:
    ///   - canvas: Exact native canvas (`VideoSceneGeometry.nativeCanvasSize`).
    ///   - pixelsPerPoint: Video pixels per screen point, 1 when unknown.
    ///   - offersPointSize: Whether the on-screen size is a choice (GIF).
    /// - Returns: Choices from largest to smallest, Original first.
    static func choices(canvas: CGSize, pixelsPerPoint: CGFloat, offersPointSize: Bool) -> [Choice] {
        let long = max(canvas.width, canvas.height)
        guard long.isFinite, long > 0 else { return [Choice(resolution: .original, scale: 1)] }
        var choices = [Choice(resolution: .original, scale: 1)]
        for target in VideoExportResolution.longEdges where CGFloat(target) < long * minimumReduction {
            choices.append(Choice(resolution: .longEdge(target), scale: CGFloat(target) / long))
        }
        if offersPointSize, resolvedPointSize(long: long, pixelsPerPoint: pixelsPerPoint) == .pointSize {
            let point = Choice(resolution: .pointSize, scale: 1 / pixelsPerPoint)
            let index = choices.firstIndex { $0.scale < point.scale } ?? choices.count
            choices.insert(point, at: index)
        }
        return choices
    }

    /// The choice `resolution` selects on this canvas; always one of
    /// `choices`. A size the canvas is too small for falls back to Original.
    static func choice(for resolution: VideoExportResolution, canvas: CGSize, pixelsPerPoint: CGFloat,
                       offersPointSize: Bool) -> Choice {
        let available = choices(canvas: canvas, pixelsPerPoint: pixelsPerPoint, offersPointSize: offersPointSize)
        var wanted = resolution
        if resolution == .pointSize {
            wanted = offersPointSize
                ? resolvedPointSize(long: max(canvas.width, canvas.height), pixelsPerPoint: pixelsPerPoint)
                : .original
        }
        return available.first { $0.resolution == wanted } ?? available[0]
    }

    /// What the on-screen size amounts to on a canvas: the 1280 long edge
    /// when it is larger than that (Retina or not), Original when the take is
    /// already at its on-screen size (not Retina, or unknown), the long edge
    /// it coincides with, or its own size.
    private static func resolvedPointSize(long: CGFloat, pixelsPerPoint: CGFloat) -> VideoExportResolution {
        guard long.isFinite, long > 0 else { return .original }
        let density = pixelsPerPoint.isFinite ? max(1, pixelsPerPoint) : 1
        let points = long / density
        let limit = VideoExportResolution.pointSizeLongEdgeLimit
        if points > CGFloat(limit) {
            // Every take is capped. A canvas barely over the cap gets no
            // 1280 row (`minimumReduction`), so it keeps its own size.
            return CGFloat(limit) < long * minimumReduction ? .longEdge(limit) : .original
        }
        guard points < long * minimumReduction else { return .original }
        // Within 2 px, rounding to even pixels can make both the same size.
        if let same = VideoExportResolution.longEdges.first(where: { abs(CGFloat($0) - points) < 2 }) {
            return .longEdge(same)
        }
        return .pointSize
    }

    /// The intent after the user picks the row standing for `picked`.
    /// Picking the row the current intent already selects changes nothing:
    /// the on-screen size (GIF's default) often shows as the 1280 row, and a
    /// size the canvas is too small for shows as Original, so confirming the
    /// row that is already selected must not replace what it stands for.
    static func intent(afterPicking picked: VideoExportResolution, current: VideoExportResolution,
                       canvas: CGSize, pixelsPerPoint: CGFloat, offersPointSize: Bool) -> VideoExportResolution {
        let selected = choice(for: current, canvas: canvas, pixelsPerPoint: pixelsPerPoint,
                              offersPointSize: offersPointSize)
        return selected.resolution == picked ? current : picked
    }

    /// Menu title for a choice rendered at `size`.
    static func title(for resolution: VideoExportResolution, size: CGSize) -> String {
        let dimensions = "\(Int(size.width)) × \(Int(size.height))"
        switch resolution {
        case .original: return dimensions + "  (" + L("Original") + ")"
        case .pointSize: return dimensions + "  (" + L("On-screen size") + ")"
        case .longEdge: return dimensions
        }
    }
}

/// Export preferences, persisted across sessions. Each format remembers its
/// own resolution intent.
struct VideoExportSettings: Equatable {
    enum Format: String { case mp4, gif }
    var format: Format = .mp4
    var mp4Resolution: VideoExportResolution = .original
    var gifResolution: VideoExportResolution = .pointSize
    var quality: VideoQuality = .high
    var gifFPS: Int = 15

    /// The resolution of the current format.
    var resolution: VideoExportResolution {
        get { format == .gif ? gifResolution : mp4Resolution }
        set { if format == .gif { gifResolution = newValue } else { mp4Resolution = newValue } }
    }

    static let resolutionKey = "videoExportResolution"
    static let gifResolutionKey = "gifExportResolution"
    /// Before the intent was stored: a ratio of whatever canvas was open.
    static let legacyScaleKey = "lastExportScale"
    static let qualityKey = "lastExportQuality"
    static let gifFPSKey = "gifExportFPS"
    static let formatKey = "videoEditorExportFormat"

    /// An old `lastExportScale` ratio is not carried over: it meant a
    /// different size on every canvas, so exports start at Original rather
    /// than shrinking anything silently.
    static func load(defaults: UserDefaults = .standard) -> VideoExportSettings {
        var settings = VideoExportSettings()
        if let raw = defaults.string(forKey: resolutionKey), let resolution = VideoExportResolution(storedValue: raw) {
            settings.mp4Resolution = resolution
        }
        if let raw = defaults.string(forKey: gifResolutionKey), let resolution = VideoExportResolution(storedValue: raw) {
            settings.gifResolution = resolution
        }
        if let raw = defaults.string(forKey: qualityKey), let quality = VideoQuality(rawValue: raw) {
            settings.quality = quality
        }
        let fps = defaults.integer(forKey: gifFPSKey)
        settings.gifFPS = fps == 0 ? 15 : min(30, max(5, fps))
        if let raw = defaults.string(forKey: formatKey), let format = Format(rawValue: raw) { settings.format = format }
        return settings
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(mp4Resolution.storedValue, forKey: Self.resolutionKey)
        defaults.set(gifResolution.storedValue, forKey: Self.gifResolutionKey)
        defaults.removeObject(forKey: Self.legacyScaleKey)
        defaults.set(quality.rawValue, forKey: Self.qualityKey)
        defaults.set(gifFPS, forKey: Self.gifFPSKey)
        defaults.set(format.rawValue, forKey: Self.formatKey)
    }
}

/// Builds export jobs from an immutable copy of the project, so edits made
/// while an export runs never leak into it.
@MainActor
final class VideoEditorExporter {
    enum ExportError: LocalizedError {
        case invalidSetup
        var errorDescription: String? { "The video could not be prepared for export." }
    }

    private let document: VideoEditorDocument

    init(document: VideoEditorDocument) {
        self.document = document
    }

    /// Whether saving must render (otherwise the source file is copied as is).
    func needsRender(_ settings: VideoExportSettings) -> Bool {
        Self.needsRender(format: settings.format, quality: settings.quality, scale: scale(for: settings),
                         sourceSize: document.contentSize, originalSize: outputSize(scale: 1),
                         sourceFileExtension: document.source.mediaURL.pathExtension,
                         sourceCodec: document.encodingSource?.codec,
                         project: document.project,
                         drawsOverSource: document.cursorIsEditable || document.cameraURL != nil
                            || (document.overlaysAreEditable && document.hasKeystrokes)
                            || document.sounds.playsEffects(document.project),
                         audioTrackCount: document.audioTrackCount)
    }

    /// Copying the source is right only when the copy is exactly what a
    /// render would write: an H.264 MPEG-4 file, as an MP4 at High and at
    /// the Original size the menu shows, with nothing edited or drawn over
    /// it, and one audio track at most.
    /// - Parameters:
    ///   - sourceSize: Upright source size in pixels.
    ///   - originalSize: The canvas Original renders, fitted to the encoder's
    ///     limit and rounded to even pixels: a 5K or odd-sized source renders
    ///     instead of shipping a size the menu never showed.
    ///   - sourceFileExtension: The source file's extension. Only an MPEG-4
    ///     file is copied: a QuickTime movie copied into `name.mp4` is not an
    ///     MP4, and many players and sites reject it.
    ///   - sourceCodec: The source's video codec, nil when unknown. Only
    ///     H.264, what a render writes, is copied (never HEVC or ProRes).
    ///   - drawsOverSource: An editable pointer, keystrokes or a camera, or
    ///     click and key sounds.
    ///   - audioTrackCount: The audio tracks a player plays.
    static func needsRender(format: VideoExportSettings.Format, quality: VideoQuality, scale: CGFloat,
                            sourceSize: CGSize, originalSize: CGSize?, sourceFileExtension: String,
                            sourceCodec: CMVideoCodecType?, project: VideoProject,
                            drawsOverSource: Bool, audioTrackCount: Int) -> Bool {
        guard format == .mp4, quality == .high, scale >= 0.999, let originalSize,
              sourceSize.width.rounded() == originalSize.width,
              sourceSize.height.rounded() == originalSize.height,
              isH264MP4(fileExtension: sourceFileExtension, codec: sourceCodec) else { return true }
        return project.hasEdits || drawsOverSource
            || mixesAudio(sourceTrackCount: audioTrackCount, muted: project.muted)
    }

    /// Whether a source file is already the kind of file an MP4 export
    /// writes: MPEG-4 (`.mp4`, `.m4v`) with H.264 video, as every take is.
    static func isH264MP4(fileExtension: String, codec: CMVideoCodecType?) -> Bool {
        guard codec == kCMVideoCodecType_H264, !fileExtension.isEmpty,
              let contentType = UTType(filenameExtension: fileExtension.lowercased()) else { return false }
        return contentType.conforms(to: .mpeg4Movie)
    }

    /// A source with several audio tracks (microphone and system audio kept
    /// separate) is never copied as is: its export mixes them into one track.
    static func mixesAudio(sourceTrackCount: Int, muted: Bool) -> Bool {
        !muted && sourceTrackCount > 1
    }

    /// The intent after picking a row of the resolution menu for the
    /// settings' format: unchanged when that row is the one already selected.
    func resolution(afterPicking picked: VideoExportResolution, in settings: VideoExportSettings) -> VideoExportResolution {
        guard let canvas = exactCanvasSize else { return picked }
        return VideoExportResolutionMenu.intent(afterPicking: picked, current: settings.resolution, canvas: canvas,
                                                pixelsPerPoint: document.pixelsPerPoint,
                                                offersPointSize: settings.format == .gif)
    }

    /// Canvas size the export will have: the size its menu choice shows.
    func outputSize(_ settings: VideoExportSettings) -> CGSize? {
        outputSize(scale: scale(for: settings))
    }

    /// Native canvas size at scale 1.
    var nativeCanvasSize: CGSize? { outputSize(scale: 1) }

    /// The resolution menu for a format on the current canvas, with the size
    /// each choice renders at.
    func resolutionChoices(for format: VideoExportSettings.Format)
        -> [(choice: VideoExportResolutionMenu.Choice, size: CGSize)] {
        guard let canvas = exactCanvasSize else { return [] }
        return VideoExportResolutionMenu.choices(canvas: canvas, pixelsPerPoint: document.pixelsPerPoint,
                                                 offersPointSize: format == .gif)
            .compactMap { choice in outputSize(scale: choice.scale).map { (choice, $0) } }
    }

    /// The menu choice the settings select on the current canvas.
    func resolutionChoice(for settings: VideoExportSettings) -> VideoExportResolutionMenu.Choice {
        guard let canvas = exactCanvasSize else { return VideoExportResolutionMenu.Choice(resolution: .original, scale: 1) }
        return VideoExportResolutionMenu.choice(for: settings.resolution, canvas: canvas,
                                                pixelsPerPoint: document.pixelsPerPoint,
                                                offersPointSize: settings.format == .gif)
    }

    /// Render scale for the settings on the current canvas. Every export and
    /// the menu go through this one resolution.
    func scale(for settings: VideoExportSettings) -> CGFloat { resolutionChoice(for: settings).scale }

    private var exactCanvasSize: CGSize? {
        VideoRenderPlanner(document: document).nativeCanvasSize(for: document.project)
    }

    private func outputSize(scale: CGFloat) -> CGSize? {
        VideoRenderPlanner(document: document).layout(for: document.project, scale: scale)?.canvasSize
    }

    private struct Prepared {
        let project: VideoProject
        let planner: VideoRenderPlanner
        let processed: VideoCompositionBuilder.Result
        let composition: AVMutableVideoComposition
    }

    /// - Parameter edit: The project as it was when the export was asked for,
    ///   with its render scale; nil takes the document's.
    private func prepare(_ settings: VideoExportSettings, includeAudio: Bool, frameDuration: CMTime? = nil,
                         edit: (project: VideoProject, scale: CGFloat)? = nil) throws -> Prepared {
        guard let project = edit?.project ?? document.project.copy() else { throw ExportError.invalidSetup }
        // Exports render at full quality with their own caches.
        let planner = VideoRenderPlanner(document: document)
        let processed = try planner.processed(project: project, from: project.trimStart, to: project.trimEnd,
                                              includeAudio: includeAudio)
        var options = VideoRenderPlanner.Options()
        options.scale = edit?.scale ?? scale(for: settings)
        options.exactPointer = true
        let composition = try planner.videoComposition(project: project, processed: processed, options: options,
                                                       frameDuration: frameDuration)
        return Prepared(project: project, planner: planner, processed: processed, composition: composition)
    }

    func mp4Job(_ settings: VideoExportSettings, outputURL: URL) throws -> VideoExportJob {
        guard let project = document.project.copy() else { throw ExportError.invalidSetup }
        let edit = (project: project, scale: scale(for: settings)), sounds = document.sounds
        guard !sounds.isReady(for: project) else { return try mp4Job(settings, edit: edit, outputURL: outputURL) }
        // The preview starts without what is still being worked out about its
        // sounds. A file keeps what it gets, so it waits.
        return VideoExportJob(after: { progress in
            try await sounds.waitUntilReady(for: project, progress: progress)
            return try self.mp4Job(settings, edit: edit, outputURL: outputURL)
        })
    }

    private func mp4Job(_ settings: VideoExportSettings, edit: (project: VideoProject, scale: CGFloat),
                        outputURL: URL) throws -> VideoExportJob {
        let prepared = try prepare(settings, includeAudio: true, edit: edit)
        var videoSettings: [String: Any]?
        if settings.quality != .high {
            guard let plan = encodingPlan(settings, canvas: prepared.composition.renderSize, project: prepared.project) else {
                throw ExportError.invalidSetup
            }
            videoSettings = plan.outputSettings
        }
        return try Self.mp4Job(processed: prepared.processed, composition: prepared.composition,
                               videoSettings: videoSettings, frameDuration: document.frameDuration,
                               sourceLease: document.source.lease, outputURL: outputURL)
    }

    /// The MP4 job for a prepared timeline: AVFoundation's HighestQuality
    /// preset when `videoSettings` is nil (High), the transcoder with those
    /// settings otherwise. Every quality writes at most one audio track: the
    /// timeline's tracks (none when it was built muted), mixed if several.
    static func mp4Job(processed: VideoCompositionBuilder.Result, composition: AVMutableVideoComposition,
                       videoSettings: [String: Any]?, frameDuration: CMTime,
                       sourceLease: TemporaryMediaLease?, outputURL: URL) throws -> VideoExportJob {
        let audioTracks = processed.audioTracks
        guard let videoSettings else {
            return VideoExportJob(timeline: .init(composition: processed.composition, sounds: audioTracks,
                                                  audioMix: processed.audioMix, videoComposition: composition,
                                                  metadata: VideoFrameCadence.metadata(for: frameDuration)), sourceLease: sourceLease)
        }
        var request = VideoTranscoder.Request(
            asset: processed.composition, videoTrack: processed.videoTrack,
            audioTracks: audioTracks, composition: composition,
            timeRange: CMTimeRange(start: .zero, duration: processed.composition.duration),
            outputURL: outputURL, videoSettings: videoSettings, decodedSize: nil,
            outputTransform: .identity, sourceFrameDuration: frameDuration)
        request.additionalVideoTracks = Self.additionalVideoTracks(processed)
        request.audioMix = processed.audioMix
        return VideoExportJob(request: request, sourceLease: sourceLease)
    }

    func gifRequest(_ settings: VideoExportSettings, outputURL: URL) throws -> GIFExporter.Request {
        let cadence = CMTime(value: 1, timescale: CMTimeScale(min(30, max(5, settings.gifFPS))))
        let prepared = try prepare(settings, includeAudio: false, frameDuration: cadence)
        var request = GIFExporter.Request(asset: prepared.processed.composition, videoTrack: prepared.processed.videoTrack,
            composition: prepared.composition,
            timeRange: CMTimeRange(start: .zero, duration: prepared.processed.composition.duration),
            outputURL: outputURL, sourceLease: document.source.lease)
        request.additionalVideoTracks = Self.additionalVideoTracks(prepared.processed)
        return request
    }

    /// Every track beyond the main video track the custom compositor may
    /// fetch a source frame from (`request.sourceFrame(byTrackID:)`): the
    /// webcam and any placed video overlay. The manual reader path (medium/
    /// low MP4, GIF) must open all of them or those frames come back nil;
    /// `AVAssetExportSession`'s own pipeline (high-quality MP4) does this
    /// itself from `requiredSourceTrackIDs` and needs no help.
    private static func additionalVideoTracks(_ processed: VideoCompositionBuilder.Result) -> [AVAssetTrack] {
        var tracks: [AVAssetTrack] = []
        if let cameraTrack = processed.cameraTrack { tracks.append(cameraTrack) }
        for placement in processed.overlayPlacements.values {
            if let track = processed.composition.track(withTrackID: placement.trackID) { tracks.append(track) }
        }
        return tracks
    }

    private func encodingPlan(_ settings: VideoExportSettings, canvas: CGSize, project: VideoProject) -> VideoExportEncodingPlan? {
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        let outputDuration = pieces.reduce(0) { $0 + $1.compositionDuration }
        let consumed = max(0.001, pieces.reduce(0) { $0 + $1.sourceDuration })
        var source = document.encodingSource ?? VideoExportEncodingPlan.Source(
            size: canvas, averageBitrate: 0, codec: nil, nominalFPS: 1 / document.frameDuration.seconds,
            minimumFrameDuration: document.frameDuration.seconds)
        // The plan sizes output from its source; the canvas is the source here.
        source = VideoExportEncodingPlan.Source(size: canvas, averageBitrate: source.averageBitrate, codec: source.codec,
            nominalFPS: source.nominalFPS, minimumFrameDuration: source.minimumFrameDuration,
            frameDuration: source.frameDuration)
        return VideoExportEncodingPlan.make(source: source, scale: 1, quality: settings.quality,
                                            sourceDuration: consumed, outputDuration: max(0.001, outputDuration))
    }

    /// Estimated MP4 size, when a meaningful estimate exists.
    func estimatedBytes(_ settings: VideoExportSettings) -> Int64? {
        let project = document.project
        guard settings.format == .mp4, settings.quality != .high,
              let canvas = outputSize(settings),
              let plan = encodingPlan(settings, canvas: canvas, project: project) else { return nil }
        // The pieces the export builds its composition from.
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        let audioTracks = Self.keptAudioTrackCount(audioTimeRanges: document.audioTimeRanges, pieces: pieces,
                                                   muted: project.muted,
                                                   addedSounds: document.sounds.addedSoundCount(project: project, pieces: pieces))
        return plan.estimatedBytes(duration: VideoSpeeds.totalCompositionDuration(pieces),
                                   audioBitrate: VideoTranscoder.outputAudioBitrate(trackCount: audioTracks))
    }

    /// How many sounds an export mixes into its one track: the played audio
    /// tracks it keeps, and the sounds added to the edit.
    /// `VideoCompositionBuilder.build` drops a track with no sound in any kept
    /// piece (an all-empty track fails the export), so a trim past a short
    /// track's end writes the other source unmixed, and a trim past all audio
    /// writes none.
    /// - Parameters:
    ///   - audioTimeRanges: Source time range of each played audio track.
    ///   - pieces: The timeline the export builds (`VideoRenderPlanner.pieces`).
    ///     A freeze holds a frame in silence, so it keeps no audio.
    ///   - muted: Silences the recording only.
    ///   - addedSounds: What is heard besides the recording, muted or not
    ///     (`VideoSoundLibrary.addedSoundCount`).
    static func keptAudioTrackCount(audioTimeRanges: [CMTimeRange], pieces: [VideoSpeeds.Piece], muted: Bool,
                                    addedSounds: Int) -> Int {
        guard !muted else { return addedSounds }
        return addedSounds + audioTimeRanges.filter { range in
            let start = range.start.seconds, end = range.end.seconds
            guard start.isFinite, end.isFinite else { return false }
            return pieces.contains { piece in
                piece.kind != .freeze && min(piece.srcEnd, end) > max(piece.srcStart, start)
            }
        }.count
    }

    /// SubRip captions on the edited clock.
    func captionsSRT() -> String {
        let project = document.project
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        return CaptionTimeline.srt(project.captions) { t in
            var elapsed = 0.0
            for piece in pieces {
                if piece.kind == .freeze { if t > piece.srcStart { elapsed += piece.compositionDuration }; continue }
                if t >= piece.srcEnd { elapsed += piece.compositionDuration; continue }
                if t > piece.srcStart { elapsed += (t - piece.srcStart) / max(piece.factor, 0.0001) }
                break
            }
            return elapsed
        }
    }
}
