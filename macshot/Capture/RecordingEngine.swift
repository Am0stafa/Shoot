import Foundation
import AppKit
import AVFoundation
import ScreenCaptureKit
import CoreGraphics
import os

// Callback types
typealias RecordingProgressCallback = (_ seconds: Int) -> Void
typealias RecordingCompletionCallback = (_ url: URL?, _ error: Error?) -> Void

@MainActor
final class RecordingEngine: NSObject {

    // MARK: - State

    typealias State = RecordingLifecycle.State
    private var lifecycle = RecordingLifecycle()
    var state: State { lifecycle.state }

    /// Setup suspends for permission, enumeration, and device startup. Stop
    /// invalidates resource-free setup immediately; once resources are owned,
    /// it waits for setup to hand them to the single finalization path.
    private var setupTask: Task<Void, Never>?
    private var captureError: Error?
    /// Keeps the Mac (and, while recording, the display) awake for the take.
    private let power = RecordingPowerActivity()
    private var diskMonitor: DispatchSourceTimer?
    private var sleepObserver: NSObjectProtocol?

    // MARK: - SCStream

    private var stream: SCStream?
    private var streamStartAttempted = false
    private var streamOutput: RecordingStreamOutput?

    // MARK: - MP4 writer

    /// Serial queue for all recording I/O (video + audio). The writer session and
    /// the SCStream/mic sample handlers all run here, so writer state never races
    /// with the main actor.
    private let recordingQueue = DispatchQueue(label: "macshot.recording")
    /// All AVAssetWriter state lives in this queue-confined object. The main actor
    /// only holds a reference and forwards lifecycle calls.
    private var writerSession: MP4WriterSession?
    private var outputURL: URL?
    private var storedSession: RecordingSessionStore?
    /// Set when macshot quits during the take: its completion is not
    /// delivered, so the take is left for the next launch to offer.
    private var deliveryDeferred = false
    /// Set before the take ends when the caller can't deliver it right away:
    /// its microphone and system audio are merged first, or the user is asked
    /// about them. Until `confirmDelivery()` the manifest says `undelivered`,
    /// so a quit, crash or power loss in between leaves the take on offer at
    /// the next launch.
    var deliveryAwaitsConfirmation = false
    /// The take waiting for `confirmDelivery()`, and the problem it ended with.
    private var takeAwaitingConfirmation: (store: RecordingSessionStore, error: Error?)?
    /// The take that just ended, for `trashFinishedTake`. Not private so the
    /// recovery probe can hand it a fixture and move that one in the sandbox.
    var finishedTake: RecordingSessionStore?

    // MARK: - Mic capture

    private var microphoneCapture: MicrophoneCapture?
    private var microphoneWatch: MicrophoneWatch?
    /// Called about ten times a second while a take with a microphone is
    /// being recorded or paused.
    var onMicrophone: ((MicrophoneState) -> Void)?
    /// The take has a microphone and not one sound came from it. Still
    /// answers once the take has ended.
    var microphoneHeardNothing: Bool { microphoneWatch?.heardNothing ?? false }
    /// Never-recorded apps whose sound the finished take can have in it.
    private(set) var audibleHiddenApps: [String] = []

    // MARK: - Pointer data

    /// Pointer, click and keystroke data recorded beside the take for the
    /// editor. Optional: a failure here never affects the video.
    private(set) var cursorTelemetry: CursorTelemetryRecorder?
    /// Invoked (main actor) once pointer recording is running, so callers
    /// can route keystrokes into it.
    var onTelemetryStarted: ((CursorTelemetryRecorder) -> Void)?
    /// Separate camera recording, already receiving frames (set by the caller
    /// before starting). Finished before the take completes.
    var cameraRecorder: VideoCameraRecorder?
    var onCameraFinished: (() -> Void)?
    /// Moments the user marks, recorded beside the take for the editor.
    private var markers: RecordingMarkerRecorder?

    // MARK: - What the take leaves out

    private var exclusions: RecordingExclusions?
    /// What the take's controls should tell about it, whenever that changes.
    var onExclusions: ((TakeExclusionState) -> Void)?

    // MARK: - Callbacks

    var onProgress: RecordingProgressCallback?
    var onCompletion: RecordingCompletionCallback?

    private var progressTimer: Timer?
    private var recordingClock = RecordingClock()
    var onPauseChanged: ((Bool) -> Void)?
    /// Called once the take is really being recorded. Setup, a Bluetooth
    /// microphone and the stream itself can take seconds before that.
    var onStarted: (() -> Void)?
    var hasStarted: Bool { lifecycle.hasStarted }

    // MARK: - Cursor highlight


    // MARK: - Public API

    /// Converts a selection in AppKit screen coordinates (bottom-left origin,
    /// global across all displays) into the crop rect SCStream expects: display
    /// -local, top-left origin, in points.
    ///
    /// Both conversions matter on a multi-display setup, where `displayBounds`
    /// has a non-zero origin that can be negative (a display placed left of, or
    /// above, the primary one).
    nonisolated static func cropRect(for rect: NSRect, displayBounds: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - displayBounds.minX,
            y: displayBounds.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Start recording the given rect (in NSScreen/AppKit coordinates, bottom-left origin).
    /// Optional overrides take precedence over UserDefaults for this session.
    /// `appName` fills the filename template's `{app}` token. `keystrokeMode`
    /// is the Show Keystrokes mode the take's key records follow.
    /// `microphone` is what the user settled on when the chosen one isn't
    /// connected.
    /// `excludeWindowNumbers` are overlays the editor redraws from data, and
    /// `keepWindowNumbers` those that are part of the picture.
    func startRecording(rect: NSRect, screen: NSScreen, fpsOverride: Int? = nil, excludeWindowNumbers: [CGWindowID] = [],
                        keepWindowNumbers: [CGWindowID] = [],
                        editablePointer: Bool = false, cameraWindowID: CGWindowID? = nil, appName: String? = nil,
                        keystrokeMode: CursorTelemetry.KeystrokeMode = .shortcutsOnly, microphone: TakeMicrophone) {
        guard state == .idle else { return }
        var configuration: RecordingConfiguration
        do {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                throw RecordingError.noDisplay
            }
            let defaults = UserDefaults.standard
            let savedFPS = defaults.integer(forKey: "recordingFPS")
            let template = defaults.string(forKey: FilenameFormatter.recordingUserDefaultsKey) ?? FilenameFormatter.defaultRecordingTemplate
            configuration = try RecordingConfiguration(displayID: displayID, rect: rect, displayBounds: screen.frame,
                backingScale: RecordingVideoFormat.pixelsPerPoint(backingScale: screen.backingScaleFactor),
                frameRate: fpsOverride ?? ((1...120).contains(savedFPS) ? savedFPS : 30),
                microphone: microphone.isOn, systemAudio: defaults.bool(forKey: "recordSystemAudio"),
                microphoneDeviceID: microphone.deviceID, excludedWindows: excludeWindowNumbers,
                filename: Self.takeFilename(template: template, appName: appName))
            configuration.pointerRegion = CursorTelemetryRecorder.globalRegion(forAppKitRect: configuration.capturedRect)
            configuration.hidesCursor = editablePointer
            configuration.overlaysInTelemetry = editablePointer
            configuration.cameraWindowID = cameraWindowID
            configuration.keystrokeMode = keystrokeMode
            configuration.keptWindows = keepWindowNumbers
            configuration.cleanRecording = .stored()
            configuration.videoCodec = RecordingVideoFormat.codec()
        } catch {
            guard lifecycle.begin() != nil else { return }
            stopRecording(error: error)
            return
        }
        startRecording(configuration: configuration)
    }

    /// The take's own name: the template's last path component, so a
    /// `{yyyy}/{MM}/…` template names the file like the saved copy does
    /// (folders are created only where the take is published).
    static func takeFilename(template: String, appName: String?, date: Date = Date()) -> String {
        let components = FilenameFormatter.formatRelativePath(
            template: template,
            noAppTemplate: UserDefaults.standard.string(forKey: FilenameFormatter.recordingNoAppUserDefaultsKey),
            appName: appName, date: date, fallback: FilenameFormatter.defaultRecordingTemplate)
        return components.last ?? FilenameFormatter.format(template: FilenameFormatter.defaultRecordingTemplate,
                                                           fallback: FilenameFormatter.defaultRecordingTemplate)
    }

    /// Shared entry point for the UI and internal recording test driver.
    func startRecording(configuration: RecordingConfiguration) {
        guard let sessionID = lifecycle.begin() else { return }
        captureError = nil
        microphoneWatch = nil
        recordingClock = RecordingClock()
        let filterSource = ScreenCaptureKitFilterSource(displayID: configuration.displayID)
        let exclusions = makeExclusions(for: configuration, source: filterSource)
        self.exclusions = exclusions
        setupTask = Task { [weak self] in
            guard let self = self, self.lifecycle.isPreparing(sessionID) else { return }
            if #unavailable(macOS 13.0), configuration.systemAudio {
                self.stopRecording(error: RecordingError.systemAudioUnavailable)
                return
            }
            // Resolve mic permission before starting capture so the prompt
            // doesn't block the UI while frames are already being recorded.
            if configuration.microphone {
                let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                if micStatus == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .audio)
                    guard self.lifecycle.isPreparing(sessionID) else { return }
                    if !granted {
                        self.stopRecording(error: RecordingError.microphoneUnavailable)
                        return
                    }
                } else if micStatus == .denied || micStatus == .restricted {
                    self.stopRecording(error: RecordingError.microphoneUnavailable)
                    return
                }
            }
            guard self.lifecycle.isPreparing(sessionID) else { return }
            await self.beginCapture(configuration: configuration, exclusions: exclusions, filterSource: filterSource,
                                    sessionID: sessionID)
        }
    }

    func pauseRecording() {
        guard lifecycle.pause() else { return }
        recordingClock.pause(at: ProcessInfo.processInfo.systemUptime)
        updateProgress()
        writerSession?.pause()
        cursorTelemetry?.pause()
        cameraRecorder?.pause()
        markers?.pause()
        power.setPaused(true)
        progressTimer?.invalidate()
        progressTimer = nil
        onPauseChanged?(true)
    }

    func resumeRecording() {
        guard lifecycle.resume() else { return }
        let pausedFor = recordingClock.resume(at: ProcessInfo.processInfo.systemUptime)
        writerSession?.resume(addingPausedDuration: pausedFor)
        cursorTelemetry?.resume(pausedDuration: pausedFor)
        cameraRecorder?.resume(pausedDuration: pausedFor)
        markers?.resume(pausedDuration: pausedFor)
        exclusions?.takeResumed()
        power.setPaused(false)
        startProgressTimer()
        onPauseChanged?(false)
    }

    /// Marks this moment for the editor. While the take is paused it is the
    /// moment at which it goes on. False once nothing is recorded any more.
    func markMoment() -> Bool {
        guard state == .recording || state == .paused, let markers else { return false }
        markers.mark()
        return true
    }

    func stopRecording() {
        stopRecording(error: nil)
    }

    /// Ends the take because macshot is quitting: it is finalized into the
    /// recording library but never delivered, so it stays on offer for the
    /// next launch. Also covers a take the user already stopped and that is
    /// still finalizing.
    func stopRecordingForQuit() {
        deliveryDeferred = true
        stopRecording(error: nil)
    }

    private func stopRecording(error: Error?) {
        guard lifecycle.sessionID != nil else { return }
        captureError = captureError ?? error
        guard let sessionID = lifecycle.requestStop() else { return }
        // Stop accepting samples ASAP (more may arrive during SCStream teardown).
        writerSession?.requestStop()
        exclusions?.end()
        // Finishing the file needs the Mac awake, not the display.
        power.setPaused(true)
        progressTimer?.invalidate()
        progressTimer = nil
        microphoneWatch?.stop()
        let startingTask = setupTask
        if stream == nil && writerSession == nil {
            // Permissions and display enumeration own no capture resources.
            // They may be uninterruptible; generation checks make their eventual
            // callbacks harmless without keeping the user's stop action waiting.
            startingTask?.cancel()
            Task { [weak self] in
                guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                self.complete(sessionID: sessionID, url: nil, error: self.captureError ?? RecordingError.stoppedBeforeStart)
            }
            return
        }
        Task { [weak self] in
            // Setup may still be in flight. Let it observe `.stopping` and
            // unwind first — otherwise this tears down a session whose stream
            // and writer don't exist yet, and setup then brings them up with
            // nothing left to stop them.
            await startingTask?.value
            guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
            self.setupTask = nil
            await self.finalizeCapture(sessionID: sessionID)
        }
    }

    // MARK: - Setup

    /// How long the take is, without its pauses. 0 again only once the take is
    /// complete, not already while its movie is finalized.
    var recordedSeconds: TimeInterval {
        recordingClock.elapsed(at: ProcessInfo.processInfo.systemUptime)
    }

    private func updateProgress() {
        onProgress?(SafeNumerics.int(recordedSeconds.rounded(.down)))
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateProgress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
        updateProgress()
    }

    /// There from the beginning of the take: whatever has to stay out of it can
    /// open while it is still being set up.
    private func makeExclusions(for configuration: RecordingConfiguration,
                                source: RecordingFilterSource) -> RecordingExclusions {
        let exclusions = RecordingExclusions(
            source: source, options: configuration.cleanRecording, region: configuration.pointerRegion,
            hiddenWindows: {
                Set(configuration.excludedWindows).union(
                    Self.leftOutWindows(configuration).map { CGWindowID($0.windowNumber) })
            },
            keptWindows: Set(configuration.keptWindows), cameraWindow: configuration.cameraWindowID)
        exclusions.onChange = { [weak self] in self?.onExclusions?($0) }
        exclusions.onBlocked = { [weak self] in self?.takeIsBlocked(by: $0) }
        return exclusions
    }

    /// macshot's own windows on screen that this take leaves out, apart from the
    /// overlays that the editor redraws.
    private static func leftOutWindows(_ configuration: RecordingConfiguration) -> [NSWindow] {
        TakeWindowRole.leftOutWindows(among: NSApplication.shared.windows,
                                      hidesPreviewsAndPins: configuration.cleanRecording.hidesPreviewsAndPins)
    }

    /// Waits until a window of macshot's that just opened can be shown without
    /// getting into the take, and says whether that worked.
    func leaveOut(_ windows: Set<CGWindowID>) async -> Bool {
        await exclusions?.leaveOut(windows) ?? true
    }

    /// Whether what was typed at that time (since startup) went into an app that
    /// the take never shows.
    func hidesTyping(at time: TimeInterval) -> Bool {
        exclusions?.hidesTyping(at: time) ?? false
    }

    /// No frame has got through for a while, because one of these apps would
    /// have been in it.
    private func takeIsBlocked(by apps: [String]) {
        switch BlockedTake.next(hasStarted: hasStarted, isPaused: state == .paused) {
        case .pause:
            pauseRecording()
            // The presenter looks at the app, not at the controls. Nothing
            // is being recorded, the sound included.
            NSSound.beep()
        case .end: stopRecording(error: BlockedTake.NeverStarted(apps: apps))
        case .wait: break
        }
    }

    private func beginCapture(configuration: RecordingConfiguration,
                              exclusions: RecordingExclusions, filterSource: ScreenCaptureKitFilterSource,
                              sessionID: UUID) async {
        do {
            let plan = try await exclusions.start(recordsSystemAudio: configuration.systemAudio)
            guard lifecycle.isPreparing(sessionID) else { return }
            let filter = try filterSource.filter(for: plan)
            let config = SCStreamConfiguration()
            config.width = configuration.pixelWidth
            config.height = configuration.pixelHeight
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(configuration.frameRate))
            // Editable takes keep the pointer out of the pixels: the editor
            // redraws it sharply from recorded pointer data.
            config.showsCursor = !configuration.hidesCursor
            config.sourceRect = configuration.sourceRect
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.scalesToFit = true
            // Force sRGB at capture time. Without this ScreenCaptureKit delivers
            // frames in the display's native color space (often Display P3),
            // but AVAssetWriter tags the file as bt709 below — a mismatch that
            // makes AVPlayer render back the video with washed-out colors on
            // P3 displays.
            if #available(macOS 14.0, *) {
                config.colorSpaceName = CGColorSpace.sRGB
            }

            // System audio capture (off by default, macOS 13+)
            if #available(macOS 13.0, *) {
                config.capturesAudio = configuration.systemAudio
                config.excludesCurrentProcessAudio = true  // don't capture macshot's own sounds
            }

            let pixelW = config.width
            let pixelH = config.height

            let stored: RecordingSessionStore = try await withCheckedThrowingContinuation { continuation in
                recordingQueue.async {
                    continuation.resume(with: Result { try RecordingSessionStore(filename: configuration.filename) })
                }
            }
            guard lifecycle.isPreparing(sessionID) else {
                recordingQueue.async { stored.removeIfEmpty() }
                return
            }
            storedSession = stored
            let outURL = stored.mediaURL
            outputURL = outURL
            power.begin()
            startDiskMonitor(directory: stored.directoryURL, sessionID: sessionID)
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                        self.stopRecording(error: RecordingError.systemSleep)
                    }
                }

            if let region = configuration.pointerRegion {
                cursorTelemetry = try? CursorTelemetryRecorder(
                    url: stored.directoryURL.appendingPathComponent(CursorTelemetry.filename), region: region,
                    header: configuration.telemetryHeader(pointerRegion: region),
                    hiddenAreas: {
                        Self.leftOutWindows(configuration).filter { !$0.ignoresMouseEvents }
                            .map { CursorTelemetryRecorder.globalRegion(forAppKitRect: $0.frame) }
                    })
            }
            let telemetry = cursorTelemetry
            let camera = cameraRecorder
            camera?.open(directory: stored.directoryURL)
            let markers = RecordingMarkerRecorder(url: RecordingMarkers.url(forMovie: outURL))
            self.markers = markers
            // If the separate camera file fails, capture the webcam in the
            // screen video again so the take never loses it.
            camera?.onFailure = { [weak exclusions] in
                DispatchQueue.main.async { exclusions?.cameraFailed() }
            }
            let writer = try MP4WriterSession.make(
                queue: recordingQueue, url: outURL, width: pixelW, height: pixelH, fps: configuration.frameRate,
                codec: configuration.videoCodec,
                recordSystemAudio: configuration.systemAudio, recordMicAudio: configuration.microphone,
                onFailure: { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                        self.stopRecording(error: error)
                    }
                },
                onSessionStart: { [weak self] time in
                    telemetry?.markStart(hostTime: time.seconds)
                    camera?.markStart(hostTime: time.seconds)
                    markers.markStart(hostTime: time.seconds)
                    DispatchQueue.main.async {
                        self?.lifecycle.didWriteFirstFrame(sessionID)
                        self?.reportStart()
                    }
                })
            self.writerSession = writer

            // Sample handlers run ON recordingQueue and call the queue-confined
            // writer session directly — no @MainActor hop, no race.
            let output = RecordingStreamOutput()
            let gate = exclusions.gate
            output.onFrame = { pixelBuffer, presentationTime in
                guard gate.admits(frameAt: presentationTime.seconds) else { return }
                writer.handleFrame(pixelBuffer: pixelBuffer, presentationTime: presentationTime)
            }
            output.onAudioSample = { sampleBuffer in
                guard gate.admitsSound(at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds) else { return }
                writer.handleSystemAudioSample(sampleBuffer)
            }
            output.onStopped = { [weak self] error in
                guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                self.stopRecording(error: error)
            }
            self.streamOutput = output

            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            // Take ownership before the stream can go live. Everything below can
            // throw, and the task can be cancelled — both `finalizeCapture()` and
            // the `catch` need a handle to call `stopCapture()` on. Assigning only
            // after `startCapture()` leaves a window where the local `stream`
            // deallocates while the daemon is already capturing. replayd then
            // pushes frames into a dead queue for the lifetime of the login
            // session (err=-16665 "Client terminated the queue"), once per frame
            // interval, with no way to stop it short of killing replayd.
            self.stream = stream
            filterSource.stream = stream
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: recordingQueue)
            if #available(macOS 13.0, *) {
                if configuration.systemAudio {
                    try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: recordingQueue)
                }
            }
            // Bring up the microphone before screen capture so its startup
            // latency cannot cut the beginning off the recorded audio. Pre-roll
            // is bounded and clipped to the first complete video frame.
            if configuration.microphone {
                let watch = MicrophoneWatch(
                    recordedSeconds: { [weak self] in self?.recordedSeconds ?? 0 },
                    onChange: { [weak self] in self?.onMicrophone?($0) })
                microphoneWatch = watch
                microphoneCapture = try await MicrophoneCapture.start(
                    deviceID: configuration.microphoneDeviceID, sampleQueue: recordingQueue,
                    onSample: { [meter = watch.meter] sample in
                        meter.measure(sample)
                        writer.handleMicSample(sample)
                    },
                    onFailure: { [weak self] error in
                        DispatchQueue.main.async {
                            guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                            self.stopRecording(error: error)
                        }
                    })
            }

            guard lifecycle.isPreparing(sessionID) else { return }
            streamStartAttempted = true
            try await stream.startCapture()

            // The stop task owns teardown, including samples already written
            // during startup. Do not discard them or complete from setup too.
            guard lifecycle.didStart(sessionID) else { return }
            writer.captureDidStart()
            exclusions.takeIsRunning()
            recordingClock.start(at: ProcessInfo.processInfo.systemUptime)
            if let telemetry = cursorTelemetry {
                telemetry.start()
                onTelemetryStarted?(telemetry)
            }

            startProgressTimer()
            microphoneWatch?.start()
            reportStart()

        } catch {
            guard lifecycle.isCurrent(sessionID) else { return }
            // One owner drains setup, stops capture, and completes the writer.
            // This task returns before the stop task awaits its completion.
            stopRecording(error: error)
        }
    }

    private func reportStart() {
        if lifecycle.startIsComplete() { onStarted?() }
    }

    private func finalizeCapture(sessionID: UUID) async {
        // Neither ScreenCaptureKit nor the camera's writer may hold up the
        // screen take for good: its own writer has a watchdog
        // (`MP4WriterSession`), which only starts once these steps are done.
        let stepTimeout = MP4WriterSession.defaultFinalizationTimeout
        if let stream = stream {
            if streamStartAttempted {
                _ = await Self.waitAtMost(stepTimeout) { [weak self] in
                    do { try await stream.stopCapture() }
                    catch { self?.captureError = self?.captureError ?? error }
                }
            }
            self.stream = nil
        }
        streamStartAttempted = false
        streamOutput = nil
        cursorTelemetry?.stop()
        cursorTelemetry = nil
        markers?.finish()
        markers = nil
        if let camera = cameraRecorder {
            onCameraFinished?()
            // A camera file still unfinished then stays unusable; the take is
            // delivered without it rather than never.
            _ = await Self.waitAtMost(stepTimeout) { await camera.finish() }
            cameraRecorder = nil
        }
        await microphoneCapture?.stop()
        microphoneCapture = nil

        guard let writer = writerSession else {
            // Nothing was ever written — the session was stopped before the
            // stream came up. Reporting success with a nil URL made the UI
            // tear down silently, as if the recording had never happened.
            complete(sessionID: sessionID, url: nil, error: captureError ?? RecordingError.stoppedBeforeStart)
            return
        }
        do {
            let finished = try await writer.finish()
            writerSession = nil
            // The movie completed: deliver it, with the problem (if any) that
            // cut the take short or that the writer reported along the way.
            complete(sessionID: sessionID, url: outputURL, error: captureError ?? finished.warning)
        } catch {
            writerSession = nil
            // The partial movie stays in the session folder. Never delete
            // the user's only recording merely because finish failed.
            complete(sessionID: sessionID, url: nil, error: captureError ?? error)
        }
    }

    // MARK: - Helpers

    private func startDiskMonitor(directory: URL, sessionID: UUID) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "macshot.recording.disk"))
        timer.schedule(deadline: .now(), repeating: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
                  let available = values.volumeAvailableCapacity, available < 256 * 1024 * 1024 else { return }
            DispatchQueue.main.async {
                guard let self = self, self.lifecycle.isCurrent(sessionID) else { return }
                self.stopRecording(error: CocoaError(.fileWriteOutOfSpace))
            }
        }
        diskMonitor = timer
        timer.resume()
    }

    private func complete(sessionID: UUID, url: URL?, error: Error?) {
        guard lifecycle.finish(sessionID) else { return }
        cursorTelemetry?.stop()
        cursorTelemetry = nil
        markers?.finish()
        markers = nil
        if let camera = cameraRecorder {
            // Setup failed before finalization: release the camera file.
            onCameraFinished?()
            cameraRecorder = nil
            Task { await camera.finish() }
        }
        diskMonitor?.cancel()
        diskMonitor = nil
        if let observer = sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        sleepObserver = nil
        power.end()
        progressTimer?.invalidate()
        progressTimer = nil
        microphoneWatch?.stop()
        setupTask = nil
        recordingClock = RecordingClock()
        exclusions?.end()
        audibleHiddenApps = exclusions?.appsEverAudible.sorted() ?? []
        exclusions = nil
        outputURL = nil
        captureError = nil
        let stored = storedSession
        storedSession = nil
        finishedTake = stored
        let mediaExists = stored.map { FileManager.default.fileExists(atPath: $0.mediaURL.path) } ?? false
        Log.recording.notice("The take ended: finished=\(url != nil) movie=\(mediaExists) error=\(error.map(Log.describe) ?? "none", privacy: .public)")
        if let stored = stored {
            // A movie that never reaches the user (Quit, or a finalization
            // failure) stays on offer for the next launch, and so does one
            // whose delivery waits on the caller until it confirms.
            let delivery = TakeDelivery(isFinished: url != nil, isQuitting: deliveryDeferred,
                                        awaitsConfirmation: deliveryAwaitsConfirmation)
            let status = RecordingSessionStore.Status.ending(
                delivered: delivery == .now, movieExists: mediaExists, failed: error != nil)
            recordingQueue.async { stored.close(status: status, error: error) }
            if delivery == .onceConfirmed { takeAwaitingConfirmation = (stored, error) }
        }
        if let error = error, let stored = stored {
            onCompletion?(url, Self.completionError(error, mediaURL: stored.mediaURL, mediaExists: mediaExists))
        } else {
            onCompletion?(url, error)
        }
    }

    /// The take held back for the caller's prompt (`deliveryAwaitsConfirmation`)
    /// reached the user: its manifest stops offering it. Written on the
    /// recording queue, after the engine's own close of the take.
    func confirmDelivery() {
        guard let pending = takeAwaitingConfirmation else { return }
        takeAwaitingConfirmation = nil
        let status = RecordingSessionStore.Status.ending(delivered: true, movieExists: true,
                                                         failed: pending.error != nil)
        recordingQueue.async { try? pending.store.update(status: status, error: pending.error) }
    }

    /// Moves the take that just ended to the Trash, because the user
    /// discarded or restarted it. Runs on the recording queue, after the
    /// engine's own close of the take, which may have left no folder to move:
    /// `completion` gets nil then, else where the take is in the Trash. A take
    /// that can't be moved stays in the library, and `completion` gets the
    /// reason.
    func trashFinishedTake(_ completion: @escaping @MainActor (Result<URL?, Error>) -> Void) {
        // The user has answered for this take: no launch offers it again.
        confirmDelivery()
        guard let folder = finishedTake?.directoryURL else { completion(.success(nil)); return }
        finishedTake = nil
        recordingQueue.async {
            let result = Result { try RecordingTrash.moveTake(at: folder) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Waits for `work` at most `seconds` and says whether it finished in
    /// time. Work that outlives the wait keeps running on its own.
    static func waitAtMost(_ seconds: TimeInterval, for work: @escaping @MainActor () async -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let first = FirstResult(continuation)
            Task { @MainActor in
                await work()
                first.resume(true)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                first.resume(false)
            }
        }
    }

    /// Resumes a continuation once, from whichever side answers first.
    private final class FirstResult {
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func resume(_ finished: Bool) {
            continuation?.resume(returning: finished)
            continuation = nil
        }
    }

    /// The error a take reports. It points at the recording library only
    /// when the take's movie is actually there to find.
    static func completionError(_ error: Error, mediaURL: URL, mediaExists: Bool) -> Error {
        guard mediaExists else { return error }
        return NSError(domain: "macshot.recording", code: 1, userInfo: [
            NSLocalizedDescriptionKey: error.localizedDescription + " Original recording data is kept in Show Recordings in Finder.",
            NSUnderlyingErrorKey: error,
            NSURLErrorKey: mediaURL,
        ])
    }

    enum RecordingError: LocalizedError {
        case noDisplay, stoppedBeforeStart, microphoneUnavailable, systemAudioUnavailable, systemSleep
        var errorDescription: String? {
            switch self {
            case .noDisplay: return "Could not find the screen to record."
            case .stoppedBeforeStart: return "Recording stopped before it started. Nothing was captured."
            case .microphoneUnavailable: return "The selected microphone could not be started. Check its connection and Microphone permission."
            case .systemAudioUnavailable: return "System audio recording requires macOS 13 or later."
            case .systemSleep: return "Recording stopped because the Mac is going to sleep."
            }
        }
    }
}

// MARK: - SCStreamOutput

private class RecordingStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onAudioSample: ((CMSampleBuffer) -> Void)?
    var onStopped: ((Error) -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Only screen and system-audio outputs are registered on this stream.
        // Microphone samples are delivered by the separate AVCaptureSession.
        if type == .screen {
            guard RecordingSampleValidation.isCompleteFrame(sampleBuffer),
                  let pixelBuffer = sampleBuffer.imageBuffer else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            onFrame?(pixelBuffer, pts)
        } else if #available(macOS 13.0, *), type == .audio {
            onAudioSample?(sampleBuffer)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStopped?(error)
        }
    }
}
