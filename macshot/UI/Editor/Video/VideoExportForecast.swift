import AVFoundation

/// What an export with some settings will write, told before it starts.
struct VideoExportForecast: Equatable {
    /// Nil for a sound alone.
    var size: CGSize?
    var framesPerSecond: Double?
    var duration: Double
    var fileSize: FileSize?
    /// Why the export can't start.
    var problem: String?
    /// Something the user would want to know first.
    var warning: String?

    enum FileSize: Equatable {
        case about(Int64)
        /// ProRes spends what a picture needs, up to this.
        case upTo(Int64)
        /// A size limit.
        case under(Int64)
    }

    /// "1920×1080  ·  60 fps  ·  0:12  ·  ~4 MB"
    var summary: String {
        var parts: [String] = []
        if let size { parts.append("\(Int(size.width))×\(Int(size.height))") }
        if let framesPerSecond { parts.append(String(format: L("%@ fps"), Self.rate(framesPerSecond))) }
        parts.append(VideoTransportBar.format(duration))
        switch fileSize {
        case .about(let bytes): parts.append("~" + Self.bytes(bytes))
        case .upTo(let bytes): parts.append(String(format: L("Up to %@"), Self.bytes(bytes)))
        case .under(let bytes): parts.append(String(format: L("Under %@"), Self.bytes(bytes)))
        case nil: break
        }
        return parts.joined(separator: "  ·  ")
    }

    /// "30", "29.97"
    static func rate(_ value: Double) -> String {
        let rounded = value.rounded()
        return abs(value - rounded) < 0.005 ? String(Int(rounded)) : String(format: "%.2f", value)
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}

extension VideoEditorExporter {
    /// How long each frame of the export shows.
    func frameDuration(for settings: VideoExportSettings) -> CMTime {
        switch settings.format {
        case .gif:
            return CMTime(value: 1, timescale: CMTimeScale(min(30, max(5, settings.gifFPS))))
        case .audio:
            return document.frameDuration
        case .mp4, .hevc, .prores422, .prores4444:
            let moves = Self.movesBetweenFrames(
                document.project, drawsPointer: document.cursorIsEditable,
                drawsKeystrokes: document.overlaysAreEditable && document.hasKeystrokes, hasCamera: document.cameraURL != nil,
                movesWindow: document.fillState.moves)
            return settings.frameRate.frameDuration(source: document.frameDuration, somethingMoves: moves)
        }
    }

    /// Whether the export shows something new between two recorded frames:
    /// what the editor draws moves at any rate, and a sped-up part has more
    /// frames than fit.
    /// - Parameter movesWindow: The recording fills the canvas and follows the pointer.
    static func movesBetweenFrames(_ project: VideoProject, drawsPointer: Bool, drawsKeystrokes: Bool, hasCamera: Bool,
                                   movesWindow: Bool = false) -> Bool {
        let look = project.look
        return movesWindow || (drawsPointer && (look.cursor.show || look.cursor.clickEffect != .none))
            || (drawsKeystrokes && look.keystrokes.show) || (hasCamera && look.camera.show)
            || !project.zooms.isEmpty || !project.texts.isEmpty || !project.annotations.isEmpty
            || !project.overlays.isEmpty || !project.inserts.isEmpty || !project.cameraLayouts.isEmpty
            || (!project.captions.isEmpty && look.captions.show)
            || project.speeds.contains { $0.speedFactor > 1 } || project.fadeIn > 0 || project.fadeOut > 0
    }

    // MARK: Size limit

    /// The settings' size limit and how the first try keeps to it; nil
    /// without one. Throws when the video is too long for it.
    func sizeLimit(_ settings: VideoExportSettings) throws -> VideoExportJob.Limit? {
        guard let bytes = settings.byteLimit else { return nil }
        guard let goal = sizeGoal(settings, limit: bytes) else { throw ExportError.invalidSetup }
        guard let plan = VideoExportSizePlan.make(goal) else {
            throw VideoExportFailure(String(format: L("This video is too long for %@. Shorten it or allow a larger file."),
                                            VideoExportForecast.bytes(bytes)))
        }
        return VideoExportJob.Limit(goal: goal, plan: plan)
    }

    /// Whether something moves over a screen that may hold still: the view in
    /// a zoom or in a window that follows the pointer, another video or the webcam's
    /// picture.
    static func addsMovement(_ project: VideoProject, hasCamera: Bool, movesWindow: Bool = false) -> Bool {
        movesWindow || !project.zooms.isEmpty || !project.inserts.isEmpty || !project.overlays.isEmpty
            || (hasCamera && (project.look.camera.show || !project.cameraLayouts.isEmpty))
    }

    private func sizeGoal(_ settings: VideoExportSettings, limit: Int64) -> VideoExportSizePlan.Goal? {
        let project = document.project
        guard let codec = settings.format.compression,
              let layout = VideoRenderPlanner(document: document).layout(for: project, options: options(for: settings)) else { return nil }
        var share = VideoExportSizePlan.readableShare(source: document.encodingSource, isTake: document.recording != nil)
        // Measured with a webcam over the whole of a 1080p picture: 35 dB at a
        // twentieth of High's bitrate, 38 at a tenth, hardly more at a fifth.
        if Self.addsMovement(project, hasCamera: document.cameraURL != nil, movesWindow: document.fillState.moves) { share = max(share, 0.1) }
        // A file from elsewhere doesn't say how large its text is: it counts
        // as a screen 1440 points wide.
        let pixelsPerPoint = document.recording == nil ? max(document.contentSize.width, document.contentSize.height) / 1440
            : document.pixelsPerPoint
        return VideoExportSizePlan.Goal(limit: limit, size: layout.canvasSize, frameDuration: frameDuration(for: settings),
                                        duration: VideoRenderPlanner.outputDuration(project: project),
                                        audioBitrate: VideoTranscoder.outputAudioBitrate(trackCount: keptAudioTracks),
                                        codec: codec, readableShare: share,
                                        readableScale: VideoExportSizePlan.readableScale(pixelsPerPoint: Double(pixelsPerPoint * layout.contentScale)))
    }

    /// Sounds the export mixes into its one track.
    var keptAudioTracks: Int {
        let project = document.project
        // The pieces the export builds its composition from.
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        return Self.keptAudioTrackCount(audioTimeRanges: document.audioTimeRanges, pieces: pieces, muted: project.muted,
                                        addedSounds: document.sounds.addedSoundCount(project: project, pieces: pieces)
                                            + Self.insertSoundCount(project, pieces: pieces))
    }

    // MARK: Forecast

    func forecast(_ settings: VideoExportSettings) -> VideoExportForecast {
        var forecast = VideoExportForecast(duration: VideoRenderPlanner.outputDuration(project: document.project))
        guard settings.format.hasPicture else {
            let bitrate = VideoTranscoder.outputAudioBitrate(trackCount: keptAudioTracks)
            guard bitrate > 0 else {
                forecast.problem = L("This video has no sound to export.")
                return forecast
            }
            forecast.fileSize = .about(Int64(forecast.duration * Double(bitrate) / 8))
            return forecast
        }
        forecast.size = outputSize(settings)
        var frameDuration = frameDuration(for: settings).seconds
        if !needsRender(settings) {
            forecast.fileSize = .about(document.fileSize)
        } else if let bytes = settings.byteLimit {
            forecast.fileSize = .under(bytes)
            do {
                guard let plan = try sizeLimit(settings)?.plan else { return forecast }
                forecast.size = outputSize(settings, limitedTo: plan)
                frameDuration = plan.frameDuration.seconds
                if !plan.isReadable { forecast.warning = L("Small text may be hard to read. Shorten the video or allow a larger file.") }
            } catch {
                forecast.problem = error.localizedDescription
            }
        } else if let size = forecast.size, let bitrate = settings.format.proResBitrate(size: size, frameDuration: frameDuration) {
            let sound = keptAudioTracks > 0 ? Double(VideoTranscoder.pcmBitrate) : 0
            forecast.fileSize = .upTo(Int64(forecast.duration * (bitrate + sound) / 8))
        } else if let bytes = estimatedBytes(settings) {
            forecast.fileSize = .about(bytes)
        }
        forecast.framesPerSecond = frameDuration > 0 ? 1 / frameDuration : nil
        return forecast
    }
}

