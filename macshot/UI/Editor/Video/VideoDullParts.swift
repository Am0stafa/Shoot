import AVFoundation

/// Looks through the open recording for the parts that are worth playing
/// faster. What those are is `DullPartFinder`'s business; this collects what
/// it has to know: the pointer data, what is heard when, what changes on
/// screen and everything the user placed.
@MainActor
struct VideoDullParts {
    typealias Span = DullPartFinder.Span
    typealias Kind = VideoSpeedSegment.Automatic

    /// Worded where it is thrown: errors are read outside the main actor as well.
    struct UnreadableSound: LocalizedError {
        let errorDescription: String?
    }

    let document: VideoEditorDocument

    // MARK: How fast

    /// What there is to choose from, and what a user has chosen.
    static let factors: [Double] = [2, 3, 4, 6, 8]
    static let defaultFactor = 4.0
    private static let factorKey = "videoSpeedUpFactor"

    static var factor: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: factorKey)
            return factors.contains(stored) ? stored : defaultFactor
        }
        set { UserDefaults.standard.set(newValue, forKey: factorKey) }
    }

    /// The parts that play faster now.
    static func applied(in project: VideoProject) -> [VideoSpeedSegment] { project.speeds.filter { $0.automatic != nil } }

    /// For the next run, and for what earlier ones found.
    func choose(factor: Double) {
        Self.factor = factor
        guard !Self.applied(in: document.project).isEmpty else { return }
        document.edit([.segments, .render, .timing]) { project in
            for speed in Self.applied(in: project) { speed.speedFactor = VideoSpeedSegment.clampFactor(factor) }
        }
    }

    // MARK: Finding

    /// Parts of the edit, in order, that nothing and nobody needs at their
    /// recorded speed. Throws when the picture or the sound can't be read:
    /// what isn't known must not pass for stillness.
    /// - Parameter progress: How much of the picture was looked at, 0 to 1.
    ///   An hour of it takes minutes.
    func find(_ kind: Kind, progress: @escaping @MainActor (Double) -> Void = { _ in }) async throws -> [Span] {
        guard let heard = try await document.sounds.heardInRecording() else {
            throw UnreadableSound(errorDescription: L("The recording's audio could not be read."))
        }
        let sounds = DullPartFinder.ranges(aroundSpeech: heard)
        let recording = document.recording
        let trim = document.project.trimStart...max(document.project.trimStart, document.project.trimEnd)
        switch kind {
        case .typing:
            let typing = await Task.detached(priority: .userInitiated) { recording.map { DullPartFinder.typing(in: $0) } ?? [] }.value
            try Task.checkCancellation()
            return DullPartFinder.free(of: sounds + Self.placed(in: document.project, for: kind) + Self.outside(trim), in: typing,
                                       shortest: DullPartFinder.shortestTyping)
        case .idle:
            let (activity, joins) = await Task.detached(priority: .userInitiated) {
                recording.map { (DullPartFinder.activity(in: $0), DullPartFinder.joins(in: $0)) } ?? ([], [])
            }.value
            try Task.checkCancellation()
            // Frames are read only where nothing else happens.
            let candidates = DullPartFinder.idle(in: trim, busy: activity + sounds + Self.placed(in: document.project, for: kind), joins: joins)
            let changes = try await VideoEditorWindowController.screenChanges(in: candidates, of: document) { share in
                DispatchQueue.main.async { progress(share) }
            }
            return DullPartFinder.free(of: PauseTrimmer.ranges(around: changes), in: candidates, shortest: DullPartFinder.shortestIdle)
        }
    }

    // MARK: Applying

    /// Replaces the parts an earlier run found with new ones, as one undo
    /// step. What was placed while the run was looking stays untouched too.
    /// - Returns: How many parts play faster now, and how much shorter the
    ///   video is for it.
    @discardableResult
    func apply(_ spans: [Span], as kind: Kind) -> (count: Int, saved: Double) {
        let shortest = kind == .idle ? DullPartFinder.shortestIdle : DullPartFinder.shortestTyping
        let project = document.project
        let free = DullPartFinder.free(of: Self.placed(in: project, for: kind) + Self.outside(project.trimStart...max(project.trimStart, project.trimEnd)),
                                       in: spans, shortest: shortest)
        var saved = 0.0
        document.edit([.segments, .render, .timing]) { project in
            project.speeds.removeAll { $0.automatic == kind }
            let before = VideoRenderPlanner.outputDuration(project: project)
            project.speeds += free.map { VideoSpeedSegment(startTime: $0.0, endTime: $0.1, speedFactor: Self.factor, automatic: kind) }
            project.speeds.sort { $0.startTime < $1.startTime }
            saved = before - VideoRenderPlanner.outputDuration(project: project)
        }
        // One that was replaced can't stay selected.
        document.select(document.selection)
        return (free.count, saved)
    }

    func removeAll() {
        document.edit([.segments, .render, .timing]) { $0.speeds.removeAll { $0.automatic != nil } }
        document.select(document.selection)
    }

    private static func outside(_ trim: ClosedRange<Double>) -> [Span] {
        [(-Double.greatestFiniteMagnitude, trim.lowerBound), (trim.upperBound, .greatestFiniteMagnitude)]
    }

    // MARK: What plays at its own pace

    /// What the user placed and earlier edits, except what a run of this kind
    /// replaces. A blur stays on what it covers at any speed, and longer music
    /// plays on over everything.
    static func placed(in project: VideoProject, for kind: Kind) -> [Span] {
        let zooms = project.zooms.flatMap { zoom -> [Span] in
            // Automatic zooms cover the typing they follow. While the camera
            // stands still, that can play faster.
            guard kind == .typing, zoom.isAutomatic else { return [(zoom.startTime, zoom.endTime)] }
            return [(zoom.startTime, zoom.startTime + zoom.fadeIn), (zoom.endTime - zoom.fadeOut, zoom.endTime)]
        }
        let clock = VideoSoundClock(project: project)
        let sounds = project.audioClips.filter { $0.kind == .music && !$0.loops && $0.duration < shortestMusic }
        // Someone in front of a camera moves while the screen stands still.
        let cameras = project.cameraLayouts.filter { $0.layout != .hidden }
        return VideoEditorWindowController.editRanges(in: project, zooms: zooms)
            + project.speeds.filter { $0.automatic != kind }.map { ($0.startTime, $0.endTime) }
            + project.cuts.map { ($0.startTime, $0.endTime) }
            + project.captions.map { ($0.startTime, $0.endTime) }
            + cameras.map { ($0.startTime, $0.endTime) }
            + sounds.map { ($0.startTime, clock.end(of: $0)) }
            // What a zoom there would show.
            + project.markers.map { ($0.time - MarkerZoomPlanner.lead, $0.time + MarkerZoomPlanner.hold) }
    }

    /// A shorter sound belongs to what is seen while it plays.
    private static let shortestMusic = 10.0
}
