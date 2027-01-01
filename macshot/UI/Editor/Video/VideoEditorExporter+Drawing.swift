import AVFoundation

/// The picture a drawing is drawn on. Whatever hides something is on it: a loupe,
/// Pixelate and Blur keep a piece of this picture and lie over what hides
/// something in the video, so one of the bare recording would show it again.
extension VideoEditorExporter {
    /// All of the recording at `time`, upright, with its colors corrected.
    /// - Parameter drawing: The one that is opened again. What it hides is on
    ///   the canvas already.
    func recordingPicture(at time: Double, reopening drawing: UUID? = nil) async throws -> CGImage {
        // Everything else would be drawn on twice.
        let project = VideoProject(sourceDuration: document.duration, look: VideoLook())
        project.look.camera.show = false
        project.look.keystrokes.show = false
        var options = VideoRenderPlanner.Options()
        options.showUncropped = true
        options.maxDimension = 8192
        return try await picture(of: project, options: options, at: time, reopening: drawing)
    }

    /// What `project` shows at `time` where the recording is on the canvas, with
    /// all that hides something there in this edit.
    func picture(of project: VideoProject, options: VideoRenderPlanner.Options, at time: Double, reopening drawing: UUID?) async throws -> CGImage {
        guard let edit = document.project.copy() else { throw ExportError.invalidSetup }
        let planner = VideoRenderPlanner(document: document), onWebcam = planner.liesOnWebcam(startingAt: time)
        project.color = edit.color
        project.censors = edit.censors
        // The picture stays when the censor has faded in.
        for censor in project.censors { (censor.fadeIn, censor.fadeOut) = (0, 0) }
        // What hides something on the webcam hides it on the recording as well.
        project.annotations = edit.annotations.filter { $0.id != drawing && (!onWebcam || planner.liesOnWebcam(startingAt: $0.startTime)) }
        var options = options
        options.coversOnly = true
        guard let layout = planner.layout(for: project, options: options) else { throw ExportError.invalidSetup }
        let prepared = try prepare(options, project: project, includeAudio: false, frameDuration: document.frameDuration)
        let picture = try await VideoFrameGrab.image(VideoFrameGrab.Request(
            asset: prepared.processed.composition,
            videoTracks: [prepared.processed.videoTrack] + Self.additionalVideoTracks(prepared.processed),
            composition: prepared.composition,
            time: VideoFrameGrab.frameTime(at: time, frameDuration: document.frameDuration, duration: prepared.processed.duration),
            pointSize: prepared.composition.renderSize, isTransparent: false, sourceLease: document.source.lease))
        guard let part = VideoFrameGrab.part(layout.canvasRect(forContent: CGRect(x: 0, y: 0, width: 1, height: 1)), of: picture) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return part
    }
}
