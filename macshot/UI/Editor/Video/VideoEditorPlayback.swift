import AVFoundation

/// Drives preview playback. Only a change to the timeline's structure (cuts,
/// speed, freezes) swaps in a new player item; every other edit, trim
/// included, only replaces the item's composition, which is flicker-free.
/// While a gesture drags a cut, speed or freeze, swaps are spaced out and
/// the last one lands when the gesture ends. All times exposed to the UI
/// are source-asset seconds.
@MainActor
final class VideoEditorPlayback {
    let player = AVPlayer()
    private let document: VideoEditorDocument
    let planner: VideoRenderPlanner

    /// Preview render scale relative to the native canvas.
    var previewScale: CGFloat = 0.5 {
        didSet { if abs(previewScale - oldValue) > 0.001 { scheduleRebuild() } }
    }
    var options = VideoRenderPlanner.Options() {
        didSet { scheduleRebuild() }
    }
    /// Shortest time between two item swaps while a gesture is changing the
    /// timeline's structure. Each swap rebuilds the compositor and seeks.
    var gestureSwapInterval: TimeInterval = 0.15
    /// Bumped by every player item swap (tests watch it).
    private(set) var itemGeneration = 0
    /// Rate of the preview player, independent of timeline speed edits.
    var previewRate: Float = 1 {
        didSet {
            // AVPlayer resumes at defaultRate (after a stall, or a later
            // play()), so keep it in step with a rate changed while playing.
            if #available(macOS 13.0, *) { player.defaultRate = previewRate }
            if player.rate != 0 { player.rate = previewRate }
        }
    }

    /// Called about 60 times a second while playing, and after every seek.
    var onTime: ((Double) -> Void)?
    /// Play/pause state changed.
    var onPlayStateChange: ((Bool) -> Void)?
    /// A preview composition could not be built.
    var onError: ((String) -> Void)?

    private var mapping = VideoTimelineMapping(entries: [])
    private var usesComposition = false
    private var topology = ""
    private var timeObserver: Any?
    private var rateObservation: NSKeyValueObservation?
    private var rebuildScheduled = false
    /// Uptime of the last item swap; spaces out swaps during gestures.
    private var lastItemSwap: TimeInterval = -.infinity
    /// A swap held back by `gestureSwapInterval`.
    private var deferredItemSwap: DispatchWorkItem?
    private var isTornDown = false
    private var seekTarget: CMTime?
    private var pendingSeek: CMTime?
    private var requestedSourceTime: Double?
    private var playAfterSeek = false {
        didSet {
            if oldValue != playAfterSeek, player.rate == 0 { onPlayStateChange?(isPlaying) }
        }
    }
    private(set) var currentSourceTime: Double = 0
    private var observerID: UUID?
    /// A camera mask came too late for the frame a seek is still landing on.
    private var hasLateCameraMask = false
    private var cameraMaskRefreshes: (time: CMTime, count: Int) = (.invalid, 0)

    var isPlaying: Bool { playAfterSeek || player.rate != 0 }

    init(document: VideoEditorDocument) {
        self.document = document
        planner = VideoRenderPlanner(document: document)
        player.actionAtItemEnd = .pause
        player.isMuted = document.project.muted
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onPlayStateChange?(self.isPlaying)
            }
        }
        observerID = document.observe { [weak self] change in
            guard let self else { return }
            // rebuild() compares the structure itself, so no edit forces a
            // swap: trim and visual edits keep the current item.
            if change.contains(.timing) || change.contains(.render) || change.contains(.segments) {
                self.scheduleRebuild()
            } else if change.contains(.history), self.deferredItemSwap != nil, !self.document.isInGesture {
                // The gesture that held a swap back ended: show its result now.
                self.scheduleRebuild()
            }
            if change.contains(.render) { self.player.isMuted = self.document.project.muted }
        }
        planner.onLateCameraMask = { [weak self] in
            DispatchQueue.main.async { self?.lateCameraMaskArrived() }
        }
        rebuild(forceItem: true)
    }

    func tearDown() {
        isTornDown = true
        deferredItemSwap?.cancel()
        deferredItemSwap = nil
        if let observerID { document.removeObserver(observerID) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObservation = nil
        pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Composition

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            self.rebuild()
        }
    }

    /// Holds a structural change back until `gestureSwapInterval` has passed
    /// since the last swap. Edits in between are picked up by that rebuild.
    private func deferItemSwap(by delay: TimeInterval) {
        guard deferredItemSwap == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredItemSwap = nil
            self.rebuild()
        }
        deferredItemSwap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func topologyKey() -> String {
        let p = document.project
        let cuts = p.cuts.map { "c\($0.startTime.bitPattern)-\($0.endTime.bitPattern)" }
        let speeds = p.speeds.map { "s\($0.startTime.bitPattern)-\($0.endTime.bitPattern)@\($0.speedFactor.bitPattern)" }
        let freezes = p.freezes.map { "f\($0.atTime.bitPattern)@\($0.holdDuration.bitPattern)" }
        // Only a video overlay's own composition track matters here — its
        // start/duration/mediaStart/file decide where and how much media gets
        // inserted. Rect, opacity and fades only affect the video composition
        // (rebuilt unconditionally below), never the track structure, so they
        // must not be in this key or every drag would tear down the player item.
        let overlays = p.overlays.filter { $0.kind == .video }
            .map { "o\($0.id)|\($0.fileName)|\($0.startTime.bitPattern)|\($0.duration.bitPattern)|\($0.mediaStart.bitPattern)" }
        let inserts = p.inserts
            .map { "i\($0.id)|\($0.kind)|\($0.fileName)|\($0.atTime.bitPattern)|\($0.duration.bitPattern)|\($0.mediaStart.bitPattern)" }
        // Volumes and fades only change the audio mix, set on the same item.
        let sounds = p.audioClips
            .map { "a\($0.id)|\($0.fileName)|\($0.startTime.bitPattern)|\($0.duration.bitPattern)|\($0.mediaStart.bitPattern)|\($0.loops)" }
        // Inserts and sounds land elsewhere when the kept range moves.
        let range = inserts.isEmpty && sounds.isEmpty ? [] : ["t\(p.trimStart.bitPattern)-\(p.trimEnd.bitPattern)"]
        return (cuts + speeds + freezes + overlays + inserts + sounds + range).joined(separator: "|")
            + (planner.hasCamera ? planner.holdsCameraEnds(p) ? "|cam+" : "|cam" : "")
    }

    /// Whether `project` has edits the untouched source can't play, so the
    /// preview needs the processed composition.
    private func needsComposition(_ project: VideoProject) -> Bool {
        !project.cuts.isEmpty || !project.speeds.isEmpty || !project.freezes.isEmpty || !project.inserts.isEmpty
            || planner.hasCamera || VideoRenderPlanner.hasVideoOverlays(project: project)
            || !project.audioClips.isEmpty || project.audio.changesSound || project.fadeIn > 0 || project.fadeOut > 0
    }

    /// Rebuilds the preview. Keeps the current item unless the timeline's
    /// structure changed; during a gesture, swaps at most every
    /// `gestureSwapInterval` and keeps showing the current item meanwhile
    /// (its composition can't describe the new structure).
    func rebuild(forceItem: Bool = false) {
        guard !isTornDown else { return }
        let project = document.project
        let key = topologyKey()
        let needsComposition = needsComposition(project)
        let needsItem = forceItem || player.currentItem == nil || needsComposition != usesComposition || key != topology
        if needsItem, !forceItem, player.currentItem != nil, document.isInGesture {
            let wait = lastItemSwap + gestureSwapInterval - ProcessInfo.processInfo.systemUptime
            if wait > 0 {
                deferItemSwap(by: wait)
                return
            }
        }
        // A swap held back earlier happens now, or is no longer needed.
        deferredItemSwap?.cancel()
        deferredItemSwap = nil
        let resumeTime = requestedSourceTime ?? currentSourceTime
        do {
            if needsComposition {
                let processed = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true)
                let composition = try planner.videoComposition(project: project, processed: processed,
                    options: previewOptions, onTrackReady: { [weak self] in self?.scheduleRebuild() })
                if needsItem {
                    replaceItem(asset: processed.composition, composition: composition,
                                mapping: VideoTimelineMapping(entries: processed.timeMap), resumeAt: resumeTime,
                                audioMix: processed.audioMix)
                    usesComposition = true
                    topology = key
                } else {
                    player.currentItem?.videoComposition = composition
                    player.currentItem?.audioMix = processed.audioMix
                    refreshPausedFrame()
                }
            } else {
                guard let track = document.asset.tracks(withMediaType: .video).first else { return }
                let identity = [EffectsCompositionInstruction.TimeMapEntry(compStart: 0, compEnd: document.duration,
                                                                           sourceStart: 0, factor: 1)]
                let composition = try planner.sourceComposition(project: project, track: track, timeMap: identity,
                    options: previewOptions, onTrackReady: { [weak self] in self?.scheduleRebuild() })
                if needsItem {
                    replaceItem(asset: document.asset, composition: composition,
                                mapping: VideoTimelineMapping(entries: identity), resumeAt: resumeTime)
                    usesComposition = false
                    topology = key
                } else {
                    player.currentItem?.videoComposition = composition
                    refreshPausedFrame()
                }
            }
        } catch {
            onError?(error.localizedDescription)
        }
    }

    private var previewOptions: VideoRenderPlanner.Options {
        var o = options
        o.scale = previewScale
        return o
    }

    private func replaceItem(asset: AVAsset, composition: AVVideoComposition, mapping: VideoTimelineMapping,
                             resumeAt sourceTime: Double, audioMix: AVAudioMix? = nil) {
        itemGeneration += 1
        lastItemSwap = ProcessInfo.processInfo.systemUptime
        let wasPlaying = isPlaying
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = composition
        item.audioMix = audioMix
        // Decode ahead generously: the compositor, not decoding, is the cost.
        item.preferredForwardBufferDuration = 2
        player.pause()
        player.replaceCurrentItem(with: item)
        self.mapping = mapping
        seekTarget = nil
        pendingSeek = nil
        seekRetries = 0
        // Apply the selected rate after the replacement item reaches the seek target.
        playAfterSeek = wasPlaying
        seek(toSource: sourceTime)
    }

    /// AVPlayer does not re-render a paused frame when only the composition
    /// changes; an exact seek to the same time does.
    private func refreshPausedFrame() {
        guard !isPlaying, let item = player.currentItem else { return }
        if let seekTarget {
            pendingSeek = pendingSeek ?? seekTarget
        } else {
            seek(to: item.currentTime())
        }
    }

    /// The paused frame was drawn before its camera mask was ready: draws it
    /// again. While playing or scrubbing the next frame is already coming.
    private func lateCameraMaskArrived() {
        guard !isTornDown, !isPlaying, let item = player.currentItem else { hasLateCameraMask = false; return }
        hasLateCameraMask = seekTarget != nil
        guard !hasLateCameraMask else { return }
        let time = item.currentTime()
        let count = CMTimeCompare(time, cameraMaskRefreshes.time) == 0 ? cameraMaskRefreshes.count + 1 : 1
        cameraMaskRefreshes = (time, count)
        // One is enough; never keep redrawing the same frame.
        if count <= 3 { scheduleRebuild() }
    }

    // MARK: Clock

    private func tick(_ time: CMTime) {
        guard requestedSourceTime == nil else { return }
        let source = mapping.sourceTime(at: time.seconds)
        currentSourceTime = source
        let project = document.project
        if isPlaying, source >= project.trimEnd - 0.0005 {
            pause()
            currentSourceTime = project.trimEnd
        }
        onTime?(currentSourceTime)
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard player.currentItem != nil else { return }
        let project = document.project
        if currentSourceTime >= project.trimEnd - 0.05 || currentSourceTime < project.trimStart - 0.001 {
            playAfterSeek = true
            seek(toSource: project.trimStart)
        } else if seekTarget != nil {
            playAfterSeek = true
        } else {
            startPlayback()
        }
    }

    private func startPlayback() {
        if #available(macOS 13.0, *) {
            player.defaultRate = previewRate
            player.play()
        } else if previewRate == 1 {
            player.play()
        } else {
            player.rate = previewRate
        }
    }

    func pause() {
        playAfterSeek = false
        player.pause()
    }

    /// Seeks exactly; rapid calls (scrubbing) coalesce to the latest target.
    func seek(toSource time: Double) {
        guard player.currentItem != nil else { return }
        let clamped = min(max(0, time), document.duration)
        requestedSourceTime = clamped
        currentSourceTime = clamped
        onTime?(clamped)
        let target = CMTime(seconds: mapping.compositionTime(at: clamped), preferredTimescale: 600_000)
        if seekTarget != nil {
            pendingSeek = target
            return
        }
        seek(to: target)
    }

    private func seek(to target: CMTime) {
        guard let item = player.currentItem else { return }
        seekTarget = target
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
            DispatchQueue.main.async {
                guard let self, let item, self.player.currentItem === item else { return }
                self.seekFinished(finished, target: target)
            }
        }
    }

    /// Seeks interrupted by something other than a newer seek (a composition
    /// change can cancel one) are retried this many times.
    private static let maxSeekRetries = 2
    private var seekRetries = 0

    private func seekFinished(_ finished: Bool, target: CMTime) {
        seekTarget = nil
        if let next = pendingSeek {
            pendingSeek = nil
            seekRetries = 0
            seek(to: next)
            return
        }
        if !finished, seekRetries < Self.maxSeekRetries {
            // Nothing newer replaced this target, so it still matters, and so
            // does a play that was waiting for it.
            seekRetries += 1
            seek(to: target)
            return
        }
        seekRetries = 0
        requestedSourceTime = nil
        // A play that was asked for starts even if the seek never landed,
        // rather than silently not starting.
        if playAfterSeek { startPlayback() }
        playAfterSeek = false
        if hasLateCameraMask { lateCameraMaskArrived() }
    }

    func step(frames: Int) {
        pause()
        let delta = document.frameDuration.seconds * Double(frames)
        let project = document.project
        seek(toSource: min(project.trimEnd, max(project.trimStart, currentSourceTime + delta)))
    }

    /// Composition-clock time for a source-asset time, via the mapping the
    /// current player item was built with — the same clock an overlay's
    /// keyframes animate on (`VideoOverlaySegment`'s doc comment). Exposed
    /// for `VideoKeyframeEditing.overlayLocalTime`.
    func compositionTime(forSource t: Double) -> Double { mapping.compositionTime(at: t) }

    /// The inverse of `compositionTime(forSource:)`, for seeking the
    /// playhead to a given overlay-local (output) time.
    func sourceTime(forComposition t: Double) -> Double { mapping.sourceTime(at: t) }

    /// Source time → edited (output) time for display.
    func outputTime(forSource t: Double) -> Double {
        let pieces = VideoRenderPlanner.pieces(project: document.project, from: document.project.trimStart,
                                               to: document.project.trimEnd)
        var elapsed = 0.0
        for piece in pieces {
            if piece.kind == .freeze {
                if t > piece.srcStart { elapsed += piece.compositionDuration }
                continue
            }
            if t >= piece.srcEnd { elapsed += piece.compositionDuration; continue }
            if t > piece.srcStart { elapsed += (t - piece.srcStart) / max(piece.factor, 0.0001) }
            break
        }
        return elapsed
    }
}
