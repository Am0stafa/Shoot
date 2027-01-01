import AVFoundation

/// Records one voice-over while the preview plays: waits for the microphone,
/// counts down, plays from the playhead and ends with the edit, or when it is
/// told to. Whatever ends it early, what was said until then is kept.
@MainActor
final class VoiceoverSession {
    enum State: Equatable {
        /// Waiting for the microphone's first samples.
        case preparing
        /// Seconds until it starts.
        case countdown(Int)
        /// The preview was told to play and isn't running yet.
        case starting
        case recording
        /// Takes in the last samples.
        case finishing
        case ended
    }

    enum Ending: Equatable {
        /// Stopped by hand, or the edit was over.
        case finished
        /// Called off, or thrown away.
        case discarded
        /// The microphone couldn't be started, or never sent anything.
        case noMicrophone
        /// The microphone stopped part way.
        case microphoneLost
        /// The microphone sent nothing but zeros.
        case silent
        /// The file couldn't be written any further.
        case cannotWrite
        /// The preview stopped before the edit was over, or never started.
        case previewStopped
    }

    /// Starts the microphone. It hands its samples to the first closure on the
    /// queue, says through the second one that it went away, and returns what
    /// stops it.
    typealias Microphone = (DispatchQueue, @escaping (CMSampleBuffer) -> Void, @escaping @Sendable () -> Void) async throws -> () async -> Void

    /// The microphone recordings use.
    static func selectedMicrophone() -> Microphone {
        let id = UserDefaults.standard.string(forKey: "selectedMicDeviceUID")
        return { queue, onSample, onLoss in
            let capture = try await MicrophoneCapture.start(deviceID: id, sampleQueue: queue, onSample: onSample, onFailure: { _ in onLoss() })
            return { await capture.stop() }
        }
    }

    /// Where the voice-over goes: a moment of the recording that the edit
    /// keeps, and the same one on the preview's clock.
    struct Place {
        var source: Double
        var preview: Double
        /// Where the edit ends, on the preview's clock.
        var end: Double
    }

    private(set) var state = State.preparing { didSet { if state != oldValue { since = Self.now } } }
    /// How loud the microphone is right now, 0 to 1.
    private(set) var level: Float = 0
    /// The microphone has not sent anything but zeros yet.
    private(set) var isSilent = false
    /// Several times a second.
    var onChange: (() -> Void)?
    /// Once, with the new voice-over when there is one.
    var onEnd: ((Ending, VideoAudioClip?) -> Void)?

    /// Whether the video is heard meanwhile. A microphone next to a
    /// loudspeaker would record it as well.
    var hearsVideo = VoiceoverSession.heardVideoLast {
        didSet {
            Self.heardVideoLast = hearsVideo
            if state != .ended { playback.player.isMuted = !hearsVideo }
        }
    }
    /// Someone with headphones wants it on every time.
    private static var heardVideoLast = false

    /// How long things may take, in seconds. Tests are in a hurry.
    struct Pace {
        /// Between two numbers of the countdown.
        var beat = 1.0
        /// For the microphone and the preview to start.
        var patience = 6.0
        /// Without samples. A running microphone sends some a hundred times
        /// a second.
        var longestPause = 2.0
        /// With nothing but zeros. A microphone that filters noise may send
        /// them until someone speaks.
        var longestSilence = 10.0
    }
    var pace = Pace()
    private static let countdown = 3

    private let playback: VideoEditorPlayback
    private let microphone: Microphone
    private let writer: VoiceoverWriter
    private let note: VoiceoverNote
    private let place: Place
    private let name: String
    private var timing: VoiceoverTiming
    private var timer: Timer?
    private var stopMicrophone: (() async -> Void)?
    private var previewRate: Float
    /// Host time at which the state last changed, and at which it was stopped
    /// by hand.
    private var since = VoiceoverSession.now
    private var stopTime: Double?
    private var hasNotedPlace = false
    private var ending = Ending.finished

    private static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// - Parameters:
    ///   - url: Where the voice-over is written, in the project's folder.
    ///   - name: What it is called on the timeline.
    init(playback: VideoEditorPlayback, place: Place, url: URL, name: String, microphone: @escaping Microphone) throws {
        self.playback = playback
        self.place = place
        self.name = name
        self.microphone = microphone
        writer = try VoiceoverWriter(url: url)
        note = VoiceoverNote(file: url)
        timing = VoiceoverTiming(start: place.preview)
        previewRate = playback.previewRate
    }

    /// Seconds recorded so far, and seconds from its start to the edit's end.
    var elapsed: Double {
        guard state == .recording || state == .finishing, let start = timing.hostStart else { return 0 }
        return min(longest, max(0, (stopTime ?? Self.now) - start))
    }
    var longest: Double { max(0, place.end - place.preview) }

    // MARK: Running

    func start() {
        playback.pause()
        // Whatever was edited last is in the item before it is held.
        playback.rebuild()
        playback.seek(toSource: place.source)
        playback.keepsItem = true
        playback.previewRate = 1
        playback.player.isMuted = !hearsVideo
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // Also while a menu is open or the window is resized.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        since = Self.now
        Task { [weak self, writer, microphone] in
            do {
                let stop = try await microphone(writer.queue, { writer.append($0) }, {
                    DispatchQueue.main.async { self?.microphoneWentAway() }
                })
                // Called off meanwhile.
                guard let self, self.state != .ended else { return await stop() }
                self.stopMicrophone = stop
            } catch {
                self?.end(.noMicrophone)
            }
        }
    }

    private func microphoneWentAway() {
        end(state == .preparing ? .noMicrophone : .microphoneLost)
    }

    private func poll() {
        let now = Self.now, status = writer.status()
        // Falls slowly, so that one can read it.
        level = max(status.peak, level * 0.82)
        isSilent = status.lastArrival != nil && !status.hasSignal
        if state != .preparing, let last = status.lastArrival, now - last > pace.longestPause {
            // Whatever it might still send would only add the pause before it.
            writer.finish()
            return end(.microphoneLost)
        }
        switch state {
        case .preparing:
            if status.lastArrival != nil { state = .countdown(Self.countdown) }
            else if now - since > pace.patience { return end(.noMicrophone) }
        case .countdown(let shown):
            // `since` is when the shown number came up.
            guard now - since >= pace.beat else { break }
            if shown > 1 { state = .countdown(shown - 1) } else { begin() }
        case .starting:
            if readClocks(at: now) { state = .recording }
            else if now - since > pace.patience { return end(.previewStopped) }
        case .recording:
            readClocks(at: now)
            if !hasNotedPlace, now - since > 1 {
                hasNotedPlace = true
                timing.fileStart = status.fileStart
                try? note.write(clip(length: VideoAudioClip.minDuration))
            }
            if status.cannotWrite { return end(.cannotWrite) }
            if isSilent, now - since > pace.longestSilence { return end(.silent) }
            if !playback.isPlaying { return end(reachedEnd ? .finished : .previewStopped) }
        case .finishing, .ended: break
        }
        onChange?()
    }

    private func begin() {
        try? note.write(clip(length: VideoAudioClip.minDuration))
        writer.begin(at: Self.now)
        state = .starting
        playback.play()
    }

    /// Notes what the preview shows now. False while it doesn't run.
    @discardableResult
    private func readClocks(at host: Double) -> Bool {
        guard let time = playback.compositionTime(atHost: host) else { return false }
        timing.note(preview: time, atHost: host)
        return true
    }

    private var reachedEnd: Bool { elapsed > longest - 0.25 }

    // MARK: Ending

    /// Stops it by hand and keeps it.
    /// - Parameter host: When the key or button was pressed.
    func stop(at host: Double? = nil) {
        guard state == .recording else { return }
        stopTime = min(Self.now, host ?? Self.now)
        end(.finished)
    }

    func discard() { end(.discarded) }

    /// Ends it right now and keeps what there is: the window closes.
    func finishNow() {
        guard state != .ended else { return }
        let hasStarted = state == .recording || state == .finishing
        if state == .recording { stopTime = Self.now }
        ending = hasStarted ? .finished : .discarded
        settle()
    }

    private func end(_ ending: Ending) {
        guard state != .finishing, state != .ended else { return }
        let wasRecording = state == .recording
        if wasRecording { playback.pause() }
        self.ending = ending
        guard wasRecording, ending != .discarded, ending != .silent else { return settle() }
        state = .finishing
        onChange?()
        // The last samples are still on their way.
        Task { [weak self] in
            for _ in 0..<30 {
                guard let self, self.state == .finishing, ending == .finished, !self.hasEverything else { break }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            if let self, self.state == .finishing { self.settle() }
        }
    }

    /// Whether the file reaches to the voice-over's end.
    private var hasEverything: Bool {
        let status = writer.status()
        guard let start = status.fileStart, let hostStart = timing.hostStart else { return true }
        let wanted = min(longest, stopTime.map { $0 - VoiceoverTiming.stopNoise - hostStart } ?? longest)
        return start + status.length >= hostStart + wanted
    }

    private func settle() {
        let keeps = state == .recording || state == .finishing
        state = .ended
        timer?.invalidate()
        timer = nil
        if let stop = stopMicrophone { Task { await stop() } }
        stopMicrophone = nil
        playback.pause()
        playback.player.isMuted = false
        playback.previewRate = previewRate
        playback.keepsItem = false
        writer.finish()
        let status = writer.status()
        timing.fileStart = status.fileStart
        let length = timing.length(fileLength: status.length, stop: stopTime, end: place.end)
        if keeps, ending != .discarded, !status.hasSignal { ending = .silent }
        let isKept = keeps && ending != .discarded && ending != .silent && length >= VideoAudioClip.minDuration
        if !isKept {
            writer.discard()
            note.remove()
            // Back to where it began: whoever tries again starts there.
            playback.seek(toSource: place.source)
        }
        onEnd?(ending, isKept ? clip(length: length, fileLength: status.length) : nil)
        onEnd = nil
    }

    private func clip(length: Double, fileLength: Double = 0) -> VideoAudioClip {
        VideoAudioClip(kind: .voiceover, fileName: writer.url.lastPathComponent, displayName: name, startTime: place.source,
                       duration: length, mediaStart: timing.head ?? 0, mediaDuration: fileLength)
    }

    /// The voice-over is in the project. Unless that could be saved, its note
    /// stays: whoever opens the project next gets it back through that.
    func handedOver(isSaved: Bool) { isSaved ? note.remove() : note.leave() }
}
