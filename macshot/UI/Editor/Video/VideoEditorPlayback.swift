import AVFoundation

/// Drives preview playback. Only a change to the timeline's structure (cuts,
/// speed, freezes, inserts) swaps in a new player item; every other edit, trim
/// included, only replaces the item's composition, which is flicker-free.
/// While a gesture drags a cut, speed or freeze, swaps are spaced out and
/// the last one lands when the gesture ends. All times exposed to the UI
/// are source-asset seconds, except where a name says composition: the source
/// time stands still while an insert plays.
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
    /// Keeps the current item whatever changes, and catches up afterwards: a
    /// voice-over that is being recorded counts on its clock.
    var keepsItem = false {
        didSet {
            setItemEnd()
            if !keepsItem { scheduleRebuild() }
        }
    }
    /// Bumped by every player item swap (tests watch it).
    private(set) var itemGeneration = 0
    /// Rate of the preview player, independent of timeline speed edits.
    var previewRate: Float = 1 {
        didSet {
            shuttleRate = nil
            // AVPlayer resumes at defaultRate (after a stall, or a later
            // play()), so keep it in step with a rate changed while playing.
            if #available(macOS 13.0, *) { player.defaultRate = previewRate }
            if player.rate != 0 { player.rate = previewRate }
        }
    }
    /// How fast J and L play the preview until it is paused, below zero
    /// backwards; nil while it plays at `previewRate`.
    private var shuttleRate: Float?
    /// How fast the preview plays, or would.
    var rate: Float { shuttleRate ?? previewRate }
    /// Plays the edit, or the selected item, over and over.
    var loops = false {
        didSet { setItemEnd() }
    }
    /// A voice-over is spoken to the edit once.
    private var isLooping: Bool { loops && !keepsItem }
    private var loopedItem: (key: LoopKey, range: ClosedRange<Double>?)?

    /// Called about 60 times a second while playing, and after every seek.
    var onTime: ((Double) -> Void)?
    /// A loop went back to where it starts.
    var onLoop: (() -> Void)?
    /// Play/pause state changed.
    var onPlayStateChange: ((Bool) -> Void)?
    /// A preview composition could not be built.
    var onError: ((String) -> Void)?

    private var mapping = VideoTimelineMapping(entries: [])
    private var usesComposition = false
    private var topology = ""
    private var soundTopology = ""
    /// A gesture moved a sound: its track follows when the gesture ends.
    private var holdsSoundChange = false
    private var timeObserver: Any?
    private var rateObservation: NSKeyValueObservation?
    private var rebuildScheduled = false
    /// Uptime of the last item swap; spaces out swaps during gestures.
    private var lastItemSwap: TimeInterval = -.infinity
    /// A swap held back by `gestureSwapInterval`.
    private var deferredItemSwap: DispatchWorkItem?
    private var isTornDown = false
    /// The current item's peak limiter, where players support one.
    private var limiterTap: MTAudioProcessingTap?
    private(set) var seekTarget: CMTime?
    private(set) var pendingSeek: CMTime?
    private var requestedSourceTime: Double?
    private var playAfterSeek = false {
        didSet {
            if oldValue != playAfterSeek, player.rate == 0 { onPlayStateChange?(isPlaying) }
        }
    }
    private(set) var currentSourceTime: Double = 0
    /// The playhead on the player item's own clock, which also runs while the
    /// edit holds the recording.
    private(set) var currentCompositionTime: Double = 0
    /// A place inside an insert to show once the item that plays it exists.
    private var pendingReveal: VideoTimelineMapping.InsertMoment?
    /// The playhead is at the edit's end while the player shows the last
    /// picture of its outro (`shown`).
    private var restsOnOutro = false
    /// The recording itself was asked for, so it stays on screen when the
    /// timeline changes under it, also at the moment of an insert.
    private var showsRecording = false
    private var observerID: UUID?
    /// A camera mask came too late for the frame a seek is still landing on.
    private var hasLateCameraMask = false
    private var cameraMaskRefreshes: (time: CMTime, count: Int) = (.invalid, 0)
    private var soundsObserver: NSObjectProtocol?

    var isPlaying: Bool { playAfterSeek || player.rate != 0 }

    init(document: VideoEditorDocument) {
        self.document = document
        planner = VideoRenderPlanner(document: document)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Also when the player came to the recording's end by itself.
                if !self.isPlaying { self.shuttleRate = nil }
                self.onPlayStateChange?(self.isPlaying)
            }
        }
        observerID = document.observe { [weak self] change in
            guard let self else { return }
            // rebuild() compares the structure itself, so no edit forces a
            // swap: trim and visual edits keep the current item.
            if change.contains(.timing) || change.contains(.render) || change.contains(.segments) {
                self.scheduleRebuild()
            } else if change.contains(.history), self.deferredItemSwap != nil || self.holdsSoundChange, !self.document.isInGesture {
                // The gesture that held a swap back ended: show its result now.
                self.scheduleRebuild()
            }
        }
        // Speech was found, say, and music can make way for it.
        soundsObserver = NotificationCenter.default.addObserver(forName: VideoSoundLibrary.didChange, object: document.sounds,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRebuild() }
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
        if let soundsObserver { NotificationCenter.default.removeObserver(soundsObserver) }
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
        // Where the inserts really play, which a trim only changes when it
        // carries one along or leaves one outside.
        let inserts = p.inserts.isEmpty ? [] : p.inserts.map { "i\($0.id)|\($0.kind)|\($0.fileName)|\($0.mediaStart.bitPattern)" }
            + VideoRenderPlanner.pieces(project: p, from: 0, to: document.duration).compactMap(\.insertKey)
        return (cuts + speeds + freezes + overlays + inserts).joined(separator: "|")
            + (planner.hasCamera ? planner.holdsCameraEnds(p) ? "|cam+" : "|cam" : "")
    }

    /// What the tracks of the added sounds hold. Volumes and fades are not part
    /// of it: they only change the audio mix, set on the same item. A sound
    /// follows the trim start only while its own start is trimmed away, and the
    /// trim end only stops playback. The cleaned-up microphone is a file of its
    /// own as well.
    private func soundTopologyKey() -> String {
        let p = document.project
        return p.audioClips.map {
            "a\($0.id)|\($0.fileName)|\($0.startTime.bitPattern)|\(max($0.startTime, p.trimStart).bitPattern)"
                + "|\($0.duration.bitPattern)|\($0.mediaStart.bitPattern)|\($0.loops)"
        }.joined(separator: "|") + (document.sounds.cleanedMicrophone(for: p) == nil ? "" : "|clean")
            + (document.sounds.playsEffects(p) ? "|clicks\(p.look.soundEffects.clicks)|keys\(p.look.soundEffects.keys)" : "")
    }

    /// Whether `project` has edits the untouched source can't play, so the
    /// preview needs the processed composition.
    private func needsComposition(_ project: VideoProject) -> Bool {
        !project.cuts.isEmpty || !project.speeds.isEmpty || !project.freezes.isEmpty || !project.inserts.isEmpty
            || planner.hasCamera || VideoRenderPlanner.hasVideoOverlays(project: project)
            || !project.audioClips.isEmpty || document.sounds.cleanedMicrophone(for: project) != nil
            || document.sounds.playsEffects(project)
    }

    /// Rebuilds the preview. Keeps the current item unless the timeline's
    /// structure changed; during a gesture, swaps at most every
    /// `gestureSwapInterval` and keeps showing the current item meanwhile
    /// (its composition can't describe the new structure).
    func rebuild(forceItem: Bool = false) {
        guard !isTornDown else { return }
        document.sounds.cleaner.update()
        let project = document.project
        let key = topologyKey(), soundKey = soundTopologyKey()
        let needsComposition = needsComposition(project)
        let pictureChanged = forceItem || player.currentItem == nil || needsComposition != usesComposition || key != topology
        // A sound being dragged leaves the picture alone, so it isn't worth a
        // new item for every step.
        holdsSoundChange = !pictureChanged && soundKey != soundTopology && document.isInGesture
        let needsItem = pictureChanged || (soundKey != soundTopology && !holdsSoundChange)
        if needsItem, !forceItem, keepsItem, player.currentItem != nil { return }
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
                let processed = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true, isPreview: true)
                let composition = try planner.videoComposition(project: project, processed: processed,
                    options: previewOptions, onTrackReady: { [weak self] in self?.scheduleRebuild() })
                if needsItem {
                    replaceItem(asset: processed.composition, composition: composition,
                                mapping: VideoTimelineMapping(entries: processed.timeMap), resumeAt: resumeTime,
                                audioMix: processed.audioMix)
                    usesComposition = true
                    topology = key
                    soundTopology = soundKey
                } else {
                    player.currentItem?.videoComposition = composition
                    // The held-back track plays at its old place, with its old fades.
                    if !holdsSoundChange { setAudioMix(processed.audioMix) }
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
                                mapping: VideoTimelineMapping(entries: identity), resumeAt: resumeTime,
                                audioMix: document.sounds.recordingMix(project: project))
                    usesComposition = false
                    topology = key
                    soundTopology = soundKey
                } else {
                    player.currentItem?.videoComposition = composition
                    setAudioMix(document.sounds.recordingMix(project: project))
                    refreshPausedFrame()
                }
            }
            setItemEnd()
            showPendingReveal()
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
        limiterTap = VideoPreviewLimiter.makeTap()
        item.audioMix = VideoPreviewLimiter.limit(audioMix, with: limiterTap)
        // Sounds as it will in the file: speed changes in the quality exports
        // use, and no room added around it.
        item.audioTimePitchAlgorithm = .spectral
        item.allowedAudioSpatializationFormats = []
        // Decode ahead generously: the compositor, not decoding, is the cost.
        item.preferredForwardBufferDuration = 2
        player.pause()
        player.replaceCurrentItem(with: item)
        // The same picture again: inside an insert, behind one, or wherever
        // the recording was.
        let inside = self.mapping.insertMoment(at: currentCompositionTime)
        let isBehindInserts = currentCompositionTime > self.mapping.compositionTime(at: currentSourceTime) + 0.000_001
        self.mapping = mapping
        seekTarget = nil
        pendingSeek = nil
        seekRetries = 0
        // Apply the selected rate after the replacement item reaches the seek target.
        playAfterSeek = wasPlaying
        let reveal = pendingReveal
        if let inside, mapping.range(ofInsert: inside.id) != nil { show(inside) }
        else if isBehindInserts || showsRecording {
            seek(source: sourceTime, composition: mapping.compositionTime(afterInsertsAt: sourceTime), exactly: showsRecording)
        }
        else { seek(toSource: sourceTime) }
        pendingReveal = reveal
    }

    /// New volumes for the current item. They reach the ear about 0.2 s later,
    /// without a gap.
    private func setAudioMix(_ mix: AVAudioMix?) {
        player.currentItem?.audioMix = VideoPreviewLimiter.limit(mix, with: limiterTap)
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

    private func tick(_ reported: CMTime) {
        guard requestedSourceTime == nil else { return }
        // Where the player is now, not where it was when it sent this: a loop may have gone back in between.
        let time = player.currentTime()
        currentCompositionTime = restsOnOutro ? editRange.upperBound : time.seconds
        currentSourceTime = mapping.sourceTime(at: currentCompositionTime)
        if isPlaying {
            showsRecording = false
            if let end = VideoShuttle.end(at: currentCompositionTime, rate: rate, in: playedRange, loops: isLooping) { finishRun(end) }
        }
        onTime?(currentSourceTime)
    }

    private func finishRun(_ end: VideoShuttle.End) {
        switch end {
        case .goOn(let start):
            // The player runs on through the seek, so nobody sees a pause.
            playAfterSeek = true
            seek(toComposition: start)
            onLoop?()
        case .stop(let time):
            let isShuttle = shuttleRate != nil, isBackwards = rate < 0
            pause()
            if isBackwards { return seek(toComposition: time) }
            currentSourceTime = document.project.trimEnd
            // The faster it went, the further it is past the end by now.
            if endsWithInsert || isShuttle { seek(source: currentSourceTime, composition: time) }
        }
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard player.currentItem != nil else { return }
        guard let start = VideoShuttle.start(at: currentCompositionTime, rate: rate, in: playedRange, loops: isLooping) else {
            return pause()
        }
        if start != currentCompositionTime {
            playAfterSeek = true
            seek(toComposition: start)
        } else if seekTarget != nil {
            playAfterSeek = true
        } else {
            startPlayback()
        }
    }

    /// Plays at a rate of its own until it is paused, below zero backwards.
    func shuttle(at rate: Float) {
        shuttleRate = rate
        play()
    }

    /// What the video in the player allows.
    var shuttleAbilities: VideoShuttle.Abilities {
        guard let item = player.currentItem else { return .init(reverse: false, fastReverse: false, fastForward: false) }
        return .init(reverse: item.canPlayReverse, fastReverse: item.canPlayFastReverse, fastForward: item.canPlayFastForward)
    }

    private func startPlayback() {
        restsOnOutro = false
        if #available(macOS 13.0, *), rate > 0 {
            player.defaultRate = rate
            player.play()
        } else if rate == 1 {
            player.play()
        } else {
            player.rate = rate
        }
    }

    func pause() {
        playAfterSeek = false
        shuttleRate = nil
        player.pause()
    }

    // MARK: Looping

    private struct LoopKey: Equatable {
        let selection: VideoSelection?
        let revision: UInt64
        let item: Int
    }

    /// What plays: the edit, or the selected item while looping.
    private var playedRange: ClosedRange<Double> {
        guard isLooping else { return editRange }
        let key = LoopKey(selection: document.selection, revision: document.revision, item: itemGeneration)
        // Asked 60 times a second, and an hour-long take has a lot to look through.
        if loopedItem?.key != key {
            loopedItem = (key, document.selection.flatMap { mapping.range(of: $0, in: document.project, sounds: document.sounds.clock) })
        }
        return VideoShuttle.range(edit: editRange, looping: loopedItem?.range)
    }

    /// `tick` stops playback a few milliseconds late. After an outro that
    /// would flash the footage behind the trim, so the item itself ends
    /// there; the player runs on, so the end still arrives through `tick`.
    /// So it does at the end of the recording when a loop goes on from there.
    private func setItemEnd() {
        let ends = endsWithInsert
        player.currentItem?.forwardPlaybackEndTime = ends ? CMTime(seconds: editRange.upperBound, preferredTimescale: 600_000) : .invalid
        player.actionAtItemEnd = ends || isLooping ? .none : .pause
    }

    /// Seeks exactly; rapid calls (scrubbing) coalesce to the latest target.
    func seek(toSource time: Double) {
        guard player.currentItem != nil else { return }
        let clamped = min(max(0, time), document.duration)
        seek(source: clamped, composition: mapping.compositionTime(at: clamped))
    }

    /// Every seek ends up here, so both clocks always name the same place.
    /// `exactly` also shows what lies behind an outro.
    private func seek(source: Double, composition: Double, exactly: Bool = false) {
        guard player.currentItem != nil else { return }
        pendingReveal = nil
        requestedSourceTime = source
        currentSourceTime = source
        currentCompositionTime = composition
        showsRecording = exactly
        // To the nearest tick. Cut off, a playhead on a frame would be a hair
        // before it and show the one before.
        let wanted = CMTime(value: CMTimeValue((composition * 600_000).rounded()), timescale: 600_000)
        let target = exactly ? wanted : shown(wanted)
        restsOnOutro = target != wanted
        onTime?(source)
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
        move(by: document.frameDuration.seconds * Double(frames))
    }

    /// Composition-clock time for a source-asset time, via the mapping the
    /// current player item was built with — the same clock an overlay's
    /// keyframes animate on (`localTime(of:)`). An overlay at an insert's
    /// moment starts after it, and so does the moment itself here.
    func compositionTime(forSource t: Double) -> Double { mapping.compositionTime(afterInsertsAt: t) }

    /// What the preview is at when the host's clock shows `host` seconds, on the
    /// composition's clock; nil while it doesn't run.
    func compositionTime(atHost host: Double) -> Double? {
        guard let timebase = player.currentItem?.timebase, CMTimebaseGetRate(timebase) > 0 else { return nil }
        let time = CMSyncConvertTime(CMTime(seconds: host, preferredTimescale: 1_000_000_000), from: CMClockGetHostTimeClock(), to: timebase)
        return time.isNumeric ? time.seconds : nil
    }


    /// The inverse of `compositionTime(forSource:)`, for seeking the
    /// playhead to a given overlay-local (output) time.
    func sourceTime(forComposition t: Double) -> Double { mapping.sourceTime(at: t) }

    /// Source time → edited (output) time for display.
    func outputTime(forSource t: Double) -> Double { VideoOutputClock.time(forSource: t, in: finishedPieces) }

    /// When the finished video comes to a moment of the recording: at the cut,
    /// for one that is cut out, and never (nil) when it is trimmed away.
    func finishedTime(ofMoment t: Double) -> Double? {
        t >= document.project.trimStart && t <= document.project.trimEnd ? outputTime(forSource: t) : nil
    }

    /// The finished video. Laid out once for each change: hundreds of cuts and
    /// speed changes take too long to do it for every frame that plays.
    var finishedPieces: [VideoSpeeds.Piece] {
        if let outputPieces, outputPieces.revision == document.revision { return outputPieces.pieces }
        let project = document.project
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        outputPieces = (document.revision, pieces)
        return pieces
    }
    private var outputPieces: (revision: UInt64, pieces: [VideoSpeeds.Piece])?

    // MARK: Inserts

    /// Composition times the edit plays, from its intro to its outro.
    var editRange: ClosedRange<Double> {
        mapping.editRange(trimStart: document.project.trimStart, trimEnd: document.project.trimEnd)
    }

    /// The insert under the playhead, and how far into it the playhead is.
    var currentInsert: VideoTimelineMapping.InsertMoment? {
        if let inside = mapping.insertMoment(at: currentCompositionTime) { return inside }
        guard restsOnOutro, let outro = mapping.entries.last(where: { $0.insertID != nil })?.insertID else { return nil }
        return mapping.range(ofInsert: outro).map { .init(id: outro, offset: $0.upperBound - $0.lowerBound) }
    }

    /// Output seconds the edit has played at the playhead, inserts and
    /// freezes included while they play.
    var currentOutputTime: Double {
        let held = currentCompositionTime - mapping.compositionTime(at: currentSourceTime)
        return outputTime(forSource: currentSourceTime) + max(0, held)
    }

    /// Where a sound has to start to be heard from the playhead on. One that
    /// starts at the moment of an insert or a freeze starts with it; once that
    /// is over, only a moment later in the recording says so.
    var soundStartTime: Double {
        let time = currentSourceTime
        guard let hold = mapping.entries.last(where: { $0.factor == 0 && abs($0.sourceStart - time) < VideoInsertPlan.sameMoment }),
              currentCompositionTime >= hold.compEnd - 0.000_001 else { return time }
        return time + VideoInsertPlan.sameMoment
    }

    /// Any moment of the edit, also one inside an insert.
    func seek(toComposition time: Double) {
        guard let last = mapping.entries.last else { return seek(toSource: time) }
        let clamped = time.isFinite ? min(max(0, time), last.compEnd) : 0
        seek(source: mapping.sourceTime(at: clamped), composition: clamped)
    }

    /// The edit's last picture, an outro's when it has one.
    func seekToEnd() { seek(source: document.project.trimEnd, composition: editRange.upperBound) }

    /// The recording at `time`, never an insert at that very moment: what is
    /// about to be trimmed, when an intro or outro sits on the edge.
    func seek(toRecordingAt time: Double) {
        guard mapping.hasInserts else { return seek(toSource: time) }
        let clamped = min(max(0, time), document.duration)
        seek(source: clamped, composition: mapping.compositionTime(afterInsertsAt: clamped), exactly: true)
    }

    /// Where the edit changes, on its own clock and in order: `moments` of
    /// the recording, and where each insert starts and ends.
    func editTimes(_ moments: [Double]) -> [Double] {
        let inserts = Set(mapping.entries.compactMap(\.insertID)).compactMap(mapping.range(ofInsert:))
        return (moments.map(mapping.compositionTime(at:)) + inserts.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
    }

    /// Moves the playhead by source time, so a step is one recorded frame
    /// also where the recording is sped up. Where an insert lies in the way
    /// it moves on the edit's own clock instead, through the insert.
    func move(by seconds: Double) {
        let edit = editRange, project = document.project
        let target = currentCompositionTime + seconds
        guard mapping.touchesInsert(between: currentCompositionTime, and: target) else {
            let source = min(project.trimEnd, max(project.trimStart, currentSourceTime + seconds))
            return seek(source: source, composition: seconds < 0 ? mapping.compositionTime(afterInsertsAt: source)
                                                                 : mapping.compositionTime(at: source))
        }
        let frame = max(document.frameDuration.seconds, 0.001)
        seek(toComposition: min(edit.upperBound, max(edit.lowerBound, (target / frame).rounded() * frame)))
    }

    /// Shows an insert `offset` seconds after its start; one that was only
    /// just added, as soon as the preview has it.
    func reveal(insert id: UUID, offset: Double) {
        pendingReveal = .init(id: id, offset: max(0, offset))
        if topology == topologyKey() { showPendingReveal() }
    }

    private func showPendingReveal() {
        guard let moment = pendingReveal, mapping.range(ofInsert: moment.id) != nil else { return }
        show(moment)
    }

    private func show(_ moment: VideoTimelineMapping.InsertMoment) {
        guard let range = mapping.range(ofInsert: moment.id) else { return }
        // An insert made shorter than where the playhead was shows its end:
        // the middle of its last picture, which no rounding can miss.
        let last = max(range.lowerBound, range.upperBound - document.frameDuration.seconds / 2)
        seek(toComposition: min(range.lowerBound + moment.offset, last))
    }

    private var endsWithInsert: Bool { mapping.hasInserts && mapping.insertMoment(at: editRange.upperBound - 0.001) != nil }

    /// `time`, or the last picture of an outro when that is where the edit
    /// ends: what follows it isn't part of the edit.
    private func shown(_ time: CMTime) -> CMTime {
        guard endsWithInsert else { return time }
        let end = editRange.upperBound
        guard abs(time.seconds - end) < 0.001 else { return time }
        return CMTime(seconds: end - document.frameDuration.seconds / 2, preferredTimescale: 600_000)
    }
}

private extension VideoSpeeds.Piece {
    /// What of an insert's place changes the timeline's structure.
    var insertKey: String? {
        guard let insertID else { return nil }
        return "p\(insertID)|\(srcStart.bitPattern)|\(compositionDuration.bitPattern)|\((heldTime ?? srcStart).bitPattern)"
    }
}
