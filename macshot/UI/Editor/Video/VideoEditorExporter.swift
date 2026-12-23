import AVFoundation
import UniformTypeIdentifiers

/// The export size the user picked, kept as an intent so it means the same
/// thing on the next canvas (another take, padding, aspect or crop): the
/// whole canvas, the size it had on screen, a long edge in pixels, or an
/// exact size the canvas is fitted into.
enum VideoExportResolution: Equatable {
    case original
    /// The canvas at its on-screen (point) size, at most
    /// `pointSizeLongEdgeLimit` pixels long. GIF's default, like Record GIF.
    case pointSize
    case longEdge(Int)
    /// Exactly these pixels, the scene centered on the project's background
    /// and never stretched. Make one with `custom(_:_:)`.
    case exact(width: Int, height: Int)

    static let longEdges = [3840, 2560, 1920, 1280, 960, 640]
    static let pointSizeLongEdgeLimit = 1280
    /// Sides an exact size may have. Encoders fail below 32 pixels.
    static let customSides = 64...8192

    /// "original", "points", the long edge in pixels, or "1080x1920".
    var storedValue: String {
        switch self {
        case .original: return "original"
        case .pointSize: return "points"
        case .longEdge(let pixels): return String(pixels)
        case .exact(let width, let height): return "\(width)x\(height)"
        }
    }

    init?(storedValue: String) {
        switch storedValue {
        case "original": self = .original
        case "points": self = .pointSize
        default:
            if let pixels = Int(storedValue), Self.longEdges.contains(pixels) { self = .longEdge(pixels); return }
            let sides = storedValue.split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
            guard sides.count == 2, let width = sides[0], let height = sides[1], let custom = Self.custom(width, height) else { return nil }
            self = custom
        }
    }

    /// An exact size, rounded to the even sides video has; nil when it is
    /// too small or too large to encode.
    static func custom(_ width: Int, _ height: Int) -> VideoExportResolution? {
        guard customSides.contains(width), customSides.contains(height) else { return nil }
        return .exact(width: width / 2 * 2, height: height / 2 * 2)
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

    /// The short side a picture is enlarged to at most: 1080 x 1920 is what is
    /// asked for in a vertical video.
    static let enlargedShortSide: CGFloat = 1080

    /// - Parameters:
    ///   - canvas: Exact native canvas (`VideoSceneGeometry.nativeCanvasSize`).
    ///   - pixelsPerPoint: Video pixels per screen point, 1 when unknown.
    ///   - offersPointSize: Whether the on-screen size is a choice (GIF).
    ///   - enlarges: Whether sizes above the canvas's own pixels are choices, for a
    ///     recording that fills the canvas: little of it shows, and what is drawn
    ///     over it is as sharp as the file is large.
    /// - Returns: Choices from largest to smallest.
    static func choices(canvas: CGSize, pixelsPerPoint: CGFloat, offersPointSize: Bool, enlarges: Bool = false) -> [Choice] {
        let long = max(canvas.width, canvas.height)
        guard long.isFinite, long > 0 else { return [Choice(resolution: .original, scale: 1)] }
        var choices = [Choice(resolution: .original, scale: 1)]
        for target in VideoExportResolution.longEdges where CGFloat(target) < long * minimumReduction {
            choices.append(Choice(resolution: .longEdge(target), scale: CGFloat(target) / long))
        }
        if enlarges {
            let largest = Self.enlargedShortSide / min(canvas.width, canvas.height) + 0.001
            choices.insert(contentsOf: VideoExportResolution.longEdges.map { Choice(resolution: .longEdge($0), scale: CGFloat($0) / long) }
                .filter { $0.scale * minimumReduction > 1 && $0.scale <= largest }, at: 0)
        }
        if offersPointSize, resolvedPointSize(long: long, pixelsPerPoint: pixelsPerPoint) == .pointSize {
            let point = Choice(resolution: .pointSize, scale: 1 / pixelsPerPoint)
            let index = choices.firstIndex { $0.scale < point.scale } ?? choices.count
            choices.insert(point, at: index)
        }
        return choices
    }

    /// The choice `resolution` selects on this canvas: an exact size, else
    /// always one of `choices`. A long edge that isn't one of them stands for the
    /// nearest: Original where the canvas is too small for it.
    static func choice(for resolution: VideoExportResolution, canvas: CGSize, pixelsPerPoint: CGFloat,
                       offersPointSize: Bool, enlarges: Bool = false) -> Choice {
        let available = choices(canvas: canvas, pixelsPerPoint: pixelsPerPoint, offersPointSize: offersPointSize, enlarges: enlarges)
        if case .exact(let width, let height) = resolution, canvas.width > 0, canvas.height > 0 {
            return Choice(resolution: resolution, scale: min(CGFloat(width) / canvas.width, CGFloat(height) / canvas.height))
        }
        var wanted = resolution
        if resolution == .pointSize {
            wanted = offersPointSize
                ? resolvedPointSize(long: max(canvas.width, canvas.height), pixelsPerPoint: pixelsPerPoint)
                : .original
        }
        if let same = available.first(where: { $0.resolution == wanted }) { return same }
        guard case .longEdge(let target) = wanted else { return available[0] }
        let scale = CGFloat(target) / max(canvas.width, canvas.height)
        return available.min { abs($0.scale - scale) < abs($1.scale - scale) } ?? available[0]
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
                       canvas: CGSize, pixelsPerPoint: CGFloat, offersPointSize: Bool, enlarges: Bool = false) -> VideoExportResolution {
        let selected = choice(for: current, canvas: canvas, pixelsPerPoint: pixelsPerPoint,
                              offersPointSize: offersPointSize, enlarges: enlarges)
        return selected.resolution == picked ? current : picked
    }

    /// Menu title for a choice rendered at `size`.
    static func title(for resolution: VideoExportResolution, size: CGSize) -> String {
        let dimensions = "\(Int(size.width)) × \(Int(size.height))"
        switch resolution {
        case .original: return dimensions + "  (" + L("Original") + ")"
        case .pointSize: return dimensions + "  (" + L("On-screen size") + ")"
        case .longEdge: return dimensions
        case .exact: return dimensions + "  (" + L("Custom") + ")"
        }
    }
}

/// Export preferences, persisted across sessions. Movies share a resolution
/// intent, a GIF remembers its own.
struct VideoExportSettings: Equatable {
    typealias Format = VideoExportFormat
    var format: Format = .mp4
    var mp4Resolution: VideoExportResolution = .original
    var gifResolution: VideoExportResolution = .pointSize
    var quality: VideoQuality = .high
    var frameRate: VideoExportFrameRate = .source
    /// The most the file may take, in megabytes; nil without a limit. It
    /// decides the quality of the formats that have one.
    var sizeLimit: Int?
    /// Leaves the background out of a format that keeps transparency.
    var transparentBackground = false
    var gifFPS: Int = 15
    var gifLoop: GIFLoop = .forever

    /// Megabytes a size limit can have.
    static let sizeLimits = 1...10_000
    /// The limit in bytes, for a format that can keep to one. Mail and chat
    /// apps count decimal megabytes.
    var byteLimit: Int64? {
        guard format.compression != nil, let sizeLimit else { return nil }
        return Int64(sizeLimit) * 1_000_000
    }

    /// A stored GIF frame rate; 0 stands for none.
    static func gifRate(_ stored: Int) -> Int { stored == 0 ? 15 : min(30, max(5, stored)) }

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
    static let frameRateKey = "videoExportFrameRate"
    static let sizeLimitKey = "videoExportSizeLimit"
    static let transparentBackgroundKey = "videoExportTransparentBackground"
    static let gifLoopKey = "gifExportLoop"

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
        settings.gifFPS = gifRate(defaults.integer(forKey: gifFPSKey))
        // Settings can come from another Mac, with other encoders.
        if let raw = defaults.string(forKey: formatKey), let format = Format(rawValue: raw), Format.available.contains(format) {
            settings.format = format
        }
        if let raw = defaults.string(forKey: frameRateKey), let rate = VideoExportFrameRate(storedValue: raw) {
            settings.frameRate = rate
        }
        let limit = defaults.integer(forKey: sizeLimitKey)
        settings.sizeLimit = sizeLimits.contains(limit) ? limit : nil
        settings.transparentBackground = defaults.bool(forKey: transparentBackgroundKey)
        if let raw = defaults.string(forKey: gifLoopKey), let loop = GIFLoop(rawValue: raw) { settings.gifLoop = loop }
        return settings
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(mp4Resolution.storedValue, forKey: Self.resolutionKey)
        defaults.set(gifResolution.storedValue, forKey: Self.gifResolutionKey)
        defaults.removeObject(forKey: Self.legacyScaleKey)
        defaults.set(quality.rawValue, forKey: Self.qualityKey)
        defaults.set(gifFPS, forKey: Self.gifFPSKey)
        defaults.set(format.rawValue, forKey: Self.formatKey)
        defaults.set(frameRate.storedValue, forKey: Self.frameRateKey)
        if let sizeLimit { defaults.set(sizeLimit, forKey: Self.sizeLimitKey) } else { defaults.removeObject(forKey: Self.sizeLimitKey) }
        defaults.set(transparentBackground, forKey: Self.transparentBackgroundKey)
        defaults.set(gifLoop.rawValue, forKey: Self.gifLoopKey)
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

    let document: VideoEditorDocument

    init(document: VideoEditorDocument) {
        self.document = document
    }

    /// Whether the recording's own file is what the export would write. Not
    /// while somebody still looks for what has to be hidden in it.
    func copiesSource(_ settings: VideoExportSettings) -> Bool {
        !needsRender(settings) && !document.unfinishedCovers.areMissing(in: document.project)
    }

    /// Whether saving must render (otherwise the source file is copied as is).
    func needsRender(_ settings: VideoExportSettings) -> Bool {
        guard CMTimeCompare(frameDuration(for: settings), document.frameDuration) == 0 else { return true }
        // A size limit decides the quality, and a source that already keeps
        // to it can't get any better.
        if let limit = settings.byteLimit, document.fileSize <= 0 || document.fileSize > limit { return true }
        return Self.needsRender(format: settings.format, quality: settings.byteLimit == nil ? settings.quality : .high,
                         scale: scale(for: settings),
                         sourceSize: document.contentSize, originalSize: outputSize(settings),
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
        guard let canvas = exactCanvasSize(for: settings.format) else { return picked }
        return VideoExportResolutionMenu.intent(afterPicking: picked, current: settings.resolution, canvas: canvas,
                                                pixelsPerPoint: document.pixelsPerPoint,
                                                offersPointSize: settings.format == .gif, enlarges: enlarges(settings.format))
    }

    /// Canvas size the export will have: the size its menu choice shows.
    func outputSize(_ settings: VideoExportSettings, limitedTo plan: VideoExportSizePlan? = nil) -> CGSize? {
        VideoRenderPlanner(document: document)
            .layout(for: document.project, options: options(for: settings, limitedTo: plan))?.canvasSize
    }

    /// The resolution menu for a format on the current canvas, with the size
    /// each choice renders at.
    func resolutionChoices(for format: VideoExportSettings.Format)
        -> [(choice: VideoExportResolutionMenu.Choice, size: CGSize)] {
        guard let canvas = exactCanvasSize(for: format) else { return [] }
        let planner = VideoRenderPlanner(document: document)
        return VideoExportResolutionMenu.choices(canvas: canvas, pixelsPerPoint: document.pixelsPerPoint,
                                                 offersPointSize: format == .gif, enlarges: enlarges(format))
            .compactMap { choice in
                planner.layout(for: document.project, scale: choice.scale, maxDimension: format.maximumDimension)
                    .map { (choice, $0.canvasSize) }
            }
    }

    /// The menu choice the settings select on the current canvas.
    func resolutionChoice(for settings: VideoExportSettings) -> VideoExportResolutionMenu.Choice {
        guard let canvas = exactCanvasSize(for: settings.format) else {
            return VideoExportResolutionMenu.Choice(resolution: .original, scale: 1)
        }
        return VideoExportResolutionMenu.choice(for: settings.resolution, canvas: canvas,
                                                pixelsPerPoint: document.pixelsPerPoint,
                                                offersPointSize: settings.format == .gif, enlarges: enlarges(settings.format))
    }

    /// Render scale for the settings on the current canvas. Every export and
    /// the menu go through this one resolution.
    func scale(for settings: VideoExportSettings) -> CGFloat { resolutionChoice(for: settings).scale }

    /// Native canvas size at scale 1.
    var nativeCanvasSize: CGSize? { VideoRenderPlanner(document: document).layout(for: document.project)?.canvasSize }

    /// A GIF has few colors and is large as it is.
    private func enlarges(_ format: VideoExportSettings.Format) -> Bool { format != .gif && document.fillWindow != nil }

    private func exactCanvasSize(for format: VideoExportSettings.Format) -> CGSize? {
        VideoRenderPlanner(document: document).nativeCanvasSize(for: document.project, maxDimension: format.maximumDimension)
    }

    /// How the settings render the canvas. `plan` makes the picture smaller
    /// still, to keep to a size limit.
    func options(for settings: VideoExportSettings, limitedTo plan: VideoExportSizePlan? = nil) -> VideoRenderPlanner.Options {
        let reduction = plan?.scale ?? 1
        var options = VideoRenderPlanner.Options()
        options.maxDimension = settings.format.maximumDimension
        options.scale = scale(for: settings) * reduction
        if case .exact(let width, let height) = settings.resolution {
            let fit = min(1, settings.format.maximumDimension / CGFloat(max(width, height))) * reduction
            let (evenWidth, evenHeight) = VideoEncodingSettings.evenDimensions(width: CGFloat(width) * fit, height: CGFloat(height) * fit)
            options.canvas = CGSize(width: evenWidth, height: evenHeight)
        }
        options.exactPointer = true
        options.transparentBackground = settings.format.keepsTransparency && settings.transparentBackground
        return options
    }

    struct Prepared {
        let project: VideoProject
        let processed: VideoCompositionBuilder.Result
        let composition: AVMutableVideoComposition
    }

    /// - Parameters:
    ///   - project: The edit as it was when the export was asked for; nil
    ///     takes the document's.
    ///   - range: Seconds of the recording; nil for the trimmed part.
    func prepare(_ options: VideoRenderPlanner.Options, project: VideoProject? = nil, includeAudio: Bool, frameDuration: CMTime,
                 range: ClosedRange<Double>? = nil) throws -> Prepared {
        // Whatever forgets to wait (`VideoAfterCovers`) makes nothing, rather than
        // something that shows what a box is still being put over.
        guard project != nil || !document.unfinishedCovers.areMissing(in: document.project),
              let project = project ?? document.project.copy() else { throw ExportError.invalidSetup }
        // Exports render at full quality with their own caches.
        let planner = VideoRenderPlanner(document: document)
        let processed = try planner.processed(project: project, from: range?.lowerBound ?? project.trimStart,
                                              to: range?.upperBound ?? project.trimEnd, includeAudio: includeAudio)
        let composition = try planner.videoComposition(project: project, processed: processed, options: options,
                                                       frameDuration: frameDuration)
        return Prepared(project: project, processed: processed, composition: composition)
    }

    /// The job for every format but GIF (`gifJob`), named for the first
    /// of them.
    func mp4Job(_ settings: VideoExportSettings, outputURL: URL) throws -> VideoExportJob {
        let limit = try sizeLimit(settings)
        let options = options(for: settings, limitedTo: limit?.plan), frameDuration = limit?.plan.frameDuration ?? frameDuration(for: settings)
        let covers = try VideoAfterCovers(document, hasPicture: settings.format.hasPicture) { project in
            try self.afterSounds(Order(project: project, settings: settings, options: options, frameDuration: frameDuration, limit: limit),
                                 outputURL: outputURL)
        }
        guard let status = covers.status else { return try covers.now() }
        return VideoExportJob(after: status) { try await covers.make(progress: $0) }
    }

    private func afterSounds(_ order: Order, outputURL: URL) throws -> VideoExportJob {
        let sounds = document.sounds
        guard !sounds.isReady(for: order.project) else { return try job(for: order, outputURL: outputURL) }
        // The preview starts without what is still being worked out about its
        // sounds. A file keeps what it gets, so it waits.
        return VideoExportJob(after: L("Getting the sound ready...")) { progress in
            try await sounds.waitUntilReady(for: order.project, progress: progress)
            return try self.job(for: order, outputURL: outputURL)
        }
    }

    /// Everything the editor says about an export, read when it is asked for:
    /// a file that has to wait must not change with the edit meanwhile.
    private struct Order {
        let project: VideoProject
        let settings: VideoExportSettings
        let options: VideoRenderPlanner.Options
        let frameDuration: CMTime
        let limit: VideoExportJob.Limit?
    }

    private func job(for order: Order, outputURL: URL) throws -> VideoExportJob {
        let format = order.settings.format
        // `muted` silences the recording only, and the planner knows.
        let prepared = try prepare(order.options, project: order.project, includeAudio: true, frameDuration: order.frameDuration)
        guard format.hasPicture else { return try soundJob(prepared, outputURL: outputURL) }
        let canvas = prepared.composition.renderSize
        if format.isProRes {
            var request = Self.request(prepared.processed, composition: prepared.composition,
                                       videoSettings: format.proResSettings(size: canvas),
                                       frameDuration: order.frameDuration, outputURL: outputURL)
            request.fileType = .mov
            request.soundFormat = .pcm
            return VideoExportJob(request: request, sourceLease: document.source.lease)
        }
        guard let plan = order.limit.map({ $0.plan.encodingPlan(for: $0.goal) })
                ?? encodingPlan(order.settings, canvas: canvas, project: order.project, frameDuration: order.frameDuration) else {
            throw ExportError.invalidSetup
        }
        return Self.mp4Job(processed: prepared.processed, composition: prepared.composition, plan: plan,
                           frameDuration: order.frameDuration, sourceLease: document.source.lease, outputURL: outputURL, limit: order.limit)
    }

    /// The sound alone, as long as the edit.
    private func soundJob(_ prepared: Prepared, outputURL: URL) throws -> VideoExportJob {
        guard !prepared.processed.audioTracks.isEmpty else {
            throw VideoExportFailure(L("This video has no sound to export."))
        }
        var request = VideoTranscoder.Request(
            asset: prepared.processed.composition, videoTrack: nil, audioTracks: prepared.processed.audioTracks, composition: nil,
            timeRange: CMTimeRange(start: .zero, duration: prepared.processed.composition.duration), outputURL: outputURL,
            videoSettings: [:], decodedSize: nil, outputTransform: .identity)
        request.audioMix = prepared.processed.audioMix
        request.fileType = .m4a
        return VideoExportJob(request: request, sourceLease: document.source.lease)
    }

    /// The job for a prepared timeline, encoded as `plan` says. It writes at
    /// most one audio track: the timeline's tracks (none when it was built
    /// muted), mixed if several.
    static func mp4Job(processed: VideoCompositionBuilder.Result, composition: AVMutableVideoComposition,
                       plan: VideoExportEncodingPlan, frameDuration: CMTime,
                       sourceLease: TemporaryMediaLease?, outputURL: URL, limit: VideoExportJob.Limit? = nil) -> VideoExportJob {
        var request = Self.request(processed, composition: composition, videoSettings: plan.outputSettings,
                                   frameDuration: frameDuration, outputURL: outputURL)
        request.encodingPlan = plan
        if let bitrate = limit?.plan.audioBitrate, bitrate > 0 { request.audioBitrate = bitrate }
        return VideoExportJob(request: request, limit: limit, sourceLease: sourceLease)
    }

    private static func request(_ processed: VideoCompositionBuilder.Result, composition: AVMutableVideoComposition,
                                videoSettings: [String: Any], frameDuration: CMTime, outputURL: URL) -> VideoTranscoder.Request {
        var request = VideoTranscoder.Request(
            asset: processed.composition, videoTrack: processed.videoTrack,
            audioTracks: processed.audioTracks, composition: composition,
            timeRange: CMTimeRange(start: .zero, duration: processed.composition.duration),
            outputURL: outputURL, videoSettings: videoSettings, decodedSize: nil,
            outputTransform: .identity, sourceFrameDuration: frameDuration)
        request.additionalVideoTracks = Self.additionalVideoTracks(processed)
        request.audioMix = processed.audioMix
        return request
    }

    /// The GIF, once its covers are finished.
    func gifJob(_ settings: VideoExportSettings, outputURL: URL) throws -> VideoAfterCovers<GIFExporter.Request> {
        let options = options(for: settings), frameDuration = frameDuration(for: settings)
        return try VideoAfterCovers(document) { project in
            let prepared = try self.prepare(options, project: project, includeAudio: false, frameDuration: frameDuration)
            var request = GIFExporter.Request(asset: prepared.processed.composition, videoTrack: prepared.processed.videoTrack,
                composition: prepared.composition,
                timeRange: CMTimeRange(start: .zero, duration: prepared.processed.composition.duration),
                outputURL: outputURL, sourceLease: self.document.source.lease)
            request.additionalVideoTracks = Self.additionalVideoTracks(prepared.processed)
            request.loop = settings.gifLoop
            return request
        }
    }

    /// The GIF of an edit that has nothing to wait for.
    func gifRequest(_ settings: VideoExportSettings, outputURL: URL) throws -> GIFExporter.Request {
        try gifJob(settings, outputURL: outputURL).now()
    }

    /// Every track beyond the main video track the custom compositor may
    /// fetch a source frame from (`request.sourceFrame(byTrackID:)`): the
    /// webcam, any placed video overlay and the inserted clips. The reader
    /// must open all of them, or those frames come back nil.
    static func additionalVideoTracks(_ processed: VideoCompositionBuilder.Result) -> [AVAssetTrack] {
        var tracks: [AVAssetTrack] = []
        if let cameraTrack = processed.cameraTrack { tracks.append(cameraTrack) }
        for placement in processed.overlayPlacements.values {
            if let track = processed.composition.track(withTrackID: placement.trackID) { tracks.append(track) }
        }
        tracks += processed.insertTracks
        return tracks
    }

    private func encodingPlan(_ settings: VideoExportSettings, canvas: CGSize, project: VideoProject,
                              frameDuration: CMTime) -> VideoExportEncodingPlan? {
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        let outputDuration = pieces.reduce(0) { $0 + $1.compositionDuration }
        let consumed = max(0.001, pieces.reduce(0) { $0 + ($1.kind == .insert ? $1.compositionDuration : $1.sourceDuration) })
        var source = document.encodingSource ?? VideoExportEncodingPlan.Source(
            size: canvas, averageBitrate: 0, codec: nil, nominalFPS: 1 / document.frameDuration.seconds,
            minimumFrameDuration: document.frameDuration.seconds)
        // The plan sizes output from its source; the canvas is the source here.
        source = VideoExportEncodingPlan.Source(size: canvas, averageBitrate: source.averageBitrate, codec: source.codec,
            nominalFPS: source.nominalFPS, minimumFrameDuration: source.minimumFrameDuration,
            frameDuration: frameDuration)
            .joined(with: project.inserts, playing: pieces)
        return VideoExportEncodingPlan.make(source: source, scale: 1, quality: settings.quality,
                                            sourceDuration: consumed, outputDuration: max(0.001, outputDuration),
                                            codec: settings.format.compression ?? .h264)
    }

    /// Estimated MP4 size, when a meaningful estimate exists.
    func estimatedBytes(_ settings: VideoExportSettings) -> Int64? {
        let project = document.project
        guard settings.format == .mp4, settings.quality != .high, settings.byteLimit == nil,
              let canvas = outputSize(settings),
              let plan = encodingPlan(settings, canvas: canvas, project: project, frameDuration: frameDuration(for: settings)) else { return nil }
        return plan.estimatedBytes(duration: VideoRenderPlanner.outputDuration(project: project),
                                   audioBitrate: VideoTranscoder.outputAudioBitrate(trackCount: keptAudioTracks))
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
    ///     A freeze or an insert holds a frame in silence, so it keeps no
    ///     audio of the recording.
    ///   - muted: Silences the recording only.
    ///   - addedSounds: What is heard besides the recording, muted or not:
    ///     music, voice-overs, click sounds (`VideoSoundLibrary.addedSoundCount`)
    ///     and inserted clips (`insertSoundCount`).
    static func keptAudioTrackCount(audioTimeRanges: [CMTimeRange], pieces: [VideoSpeeds.Piece], muted: Bool,
                                    addedSounds: Int) -> Int {
        guard !muted else { return addedSounds }
        return addedSounds + audioTimeRanges.filter { range in
            let start = range.start.seconds, end = range.end.seconds
            guard start.isFinite, end.isFinite else { return false }
            return pieces.contains { piece in
                !piece.holdsSource && min(piece.srcEnd, end) > max(piece.srcStart, start)
            }
        }.count
    }

    /// SubRip captions on the edited clock.
    func captionsSRT() -> String { subtitles(as: .srt) }

    /// The captions as a file whose times fit the finished video.
    func subtitles(as format: SubtitleFormat) -> String {
        let project = document.project
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        return format.file(of: VideoOutputClock.captions(project.captions, in: pieces))
    }
}
