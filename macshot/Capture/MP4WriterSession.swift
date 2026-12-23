import Foundation
import AVFoundation
import os

// MARK: - MP4 writer session (queue-confined)

/// Owns ALL AVAssetWriter state and is confined to a single serial queue. The
/// SCStream/mic sample handlers run on that same queue and call into here, so
/// frames/audio and the writer lifecycle (start/pause/finish) never race —
/// previously these were `@MainActor` methods invoked from the background
/// recording queue with no synchronization, which could append after
/// `markAsFinished()` and crash AVAssetWriter. All members are touched only on
/// `queue`; `@unchecked Sendable` is sound because of that confinement.
/// Writer lifecycle mode — Int-backed so its `==` (from RawRepresentable) is
/// nonisolated; it's compared on the recording queue, not the main actor.
enum MP4WriterMode: Int, Sendable { case recording, paused, finishing, finished }

final class MP4WriterSession: @unchecked Sendable {
    let queue: DispatchQueue
    private var mode: MP4WriterMode = .recording
    private var pauseOffset: CMTime = .zero
    private var pausedAt: CMTime?
    private var stopTime: CMTime?
    private let frameDuration: CMTime
    private let onFailure: (Error) -> Void
    private var firstError: Error?
    private var finalResult: Result<Finished, Error>?
    private var finishWaiters: [CheckedContinuation<Finished, Error>] = []
    private var finishingStarted = false
    private var finishWritingStarted = false
    /// How long the final drain and `finishWriting` may take before the take
    /// is reported as not finished. The file is never deleted when it expires.
    /// A writer parked then holds up Quit for this long again.
    private let finalizationTimeout: TimeInterval
    #if DEBUG
    /// Test seam: the audio inputs and the final drain accept nothing more,
    /// as when the encoder stalls.
    var encoderStalledForTesting = false
    /// Test seam: once `finishWriting` counts as started, the call is handed
    /// here instead of made, so a test can make it later or never, as when
    /// finishing hangs.
    var finishWritingGateForTesting: ((@escaping () -> Void) -> Void)?
    /// Test seam: a take without frames skips `cancelWriting()`, as if the
    /// writer had failed: AVFoundation ignores the call then and leaves the
    /// file where it is.
    var cancelWritingIgnoredForTesting = false
    /// Test seam: one maintenance turn. Returns how many seconds of sound
    /// still wait for the encoder.
    func maintainForTesting() -> Double {
        drainAudio()
        return max(pendingAudioSamples.bufferedSeconds, pendingMicSamples.bufferedSeconds)
    }
    #endif
    private var maintenanceTimer: DispatchSourceTimer?
    private var startupDeadline: TimeInterval?
    /// Called once, on the writer queue, with the first frame's time.
    private let onSessionStart: ((CMTime) -> Void)?

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false
    private var startTime: CMTime = .invalid
    private var lastVideoTime: CMTime = .invalid
    private var lastSourceVideoTime: CMTime = .invalid
    private var lastVideoBuffer: CVPixelBuffer?
    private var lastAudioEnd: CMTime = .invalid
    private var lastMicEnd: CMTime = .invalid
    private var systemAudioFormat: CMAudioFormatDescription?
    private var microphoneFormat: CMAudioFormatDescription?
    private var silenceFormat: CMAudioFormatDescription?
    private var systemAudioFinished = false
    /// Frames and maintenance turns since the last system audio arrived.
    private var turnsWithoutSystemAudio = 0
    /// Set on resume: each source's next buffer starts a new stretch of
    /// audio, so its overlap is a discontinuity rather than clock jitter.
    private var systemAudioResumed = false
    private var micAudioResumed = false
    private(set) var frameCount: Int64 = 0
    private(set) var droppedVideoFrames: Int64 = 0
    private var pendingAudioSamples = RecordingAudioQueue()
    private var pendingMicSamples = RecordingAudioQueue()

    enum WriterError: LocalizedError {
        case noFrames, appendFailed, audioOverload, audioFormatChanged, finalizationTimedOut
        var errorDescription: String? {
            switch self {
            case .noFrames: return "No complete video frames were received. Check Screen Recording permission and the selected display."
            case .appendFailed: return "The recording could not write its media data. Check available disk space."
            case .audioOverload: return "Audio encoding could not keep up with this recording. The recording was stopped to avoid losing audio."
            case .audioFormatChanged: return "The microphone or system audio format changed during recording. The recording was stopped to preserve its timing."
            case .finalizationTimedOut: return "The recording encoder did not finish writing in time."
            }
        }
    }

    /// A take whose movie file completed and plays. `warning` is a problem the
    /// writer reported during the take (audio dropped under overload, a
    /// changed audio format) that the user should still hear about.
    struct Finished: Sendable {
        let warning: Error?
    }

    nonisolated static let defaultFinalizationTimeout: TimeInterval = 15

    /// Build on `queue` so the writer/inputs are created where they're used.
    static func make(queue: DispatchQueue, url: URL, width: Int, height: Int, fps: Int,
                     codec: VideoCodec = .h264,
                     recordSystemAudio: Bool, recordMicAudio: Bool,
                     finalizationTimeout: TimeInterval = MP4WriterSession.defaultFinalizationTimeout,
                     onFailure: @escaping (Error) -> Void = { _ in },
                     onSessionStart: ((CMTime) -> Void)? = nil) throws -> MP4WriterSession {
        var result: Result<MP4WriterSession, Error>!
        queue.sync {
            result = Result {
                try MP4WriterSession(queue: queue, url: url, width: width, height: height,
                                     fps: fps, codec: codec, recordSystemAudio: recordSystemAudio,
                                     recordMicAudio: recordMicAudio, finalizationTimeout: finalizationTimeout,
                                     onFailure: onFailure, onSessionStart: onSessionStart)
            }
        }
        return try result.get()
    }

    private init(queue: DispatchQueue, url: URL, width: Int, height: Int, fps: Int, codec: VideoCodec,
                 recordSystemAudio: Bool, recordMicAudio: Bool, finalizationTimeout: TimeInterval,
                 onFailure: @escaping (Error) -> Void, onSessionStart: ((CMTime) -> Void)?) throws {
        self.queue = queue
        self.onFailure = onFailure
        self.onSessionStart = onSessionStart
        self.finalizationTimeout = finalizationTimeout.isFinite && finalizationTimeout > 0
            ? finalizationTimeout : Self.defaultFinalizationTimeout
        self.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        dispatchPrecondition(condition: .onQueue(queue))

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.metadata = VideoFrameCadence.metadata(for: frameDuration)
        // Flush self-contained movie fragments during capture. A crash can
        // retain completed fragments, and finalization need not build one
        // ever-growing sample table for a multi-hour recording.
        writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)
        // Not `shouldOptimizeForNetworkUse`: with it AVFoundation writes the
        // take somewhere else and moves it here only when finishing, so a
        // crash mid-recording would leave nothing at all. Fast start is applied
        // to exports instead (#452).
        let encoding = RecordingVideoFormat.encoding(preferring: codec, width: width, height: height, fps: fps) {
            writer.canApply(outputSettings: $0, forMediaType: .video)
                && RecordingVideoFormat.hasHardwareHEVCEncoder(width: width, height: height)
        }
        if encoding.codec != codec {
            Self.log.notice("No HEVC encoder takes \(width)x\(height) at \(fps) fps: recording H.264")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: encoding.settings)
        input.mediaTimeScale = VideoFrameCadence.captureTimeScale
        input.expectsMediaDataInRealTime = true
        let sourceAttr: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: sourceAttr)
        guard writer.canAdd(input) else { throw WriterError.appendFailed }
        writer.add(input)

        // Mic FIRST so it's the primary audio track (most players decode only the
        // first). Mono downmix avoids one-ear playback on stereo mic devices.
        if recordMicAudio {
            let micLayout = AudioChannelLayout(
                mChannelLayoutTag: kAudioChannelLayoutTag_Mono,
                mChannelBitmap: [], mNumberChannelDescriptions: 0,
                mChannelDescriptions: AudioChannelDescription())
            let micSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128000,
                AVChannelLayoutKey: Data(bytes: [micLayout], count: MemoryLayout<AudioChannelLayout>.size),
            ]
            let micIn = AVAssetWriterInput(mediaType: .audio, outputSettings: micSettings)
            micIn.expectsMediaDataInRealTime = true
            guard writer.canAdd(micIn) else { throw WriterError.appendFailed }
            writer.add(micIn)
            self.micAudioInput = micIn
        }

        if recordSystemAudio {
            let audioLayout = AudioChannelLayout(
                mChannelLayoutTag: kAudioChannelLayoutTag_Stereo,
                mChannelBitmap: [], mNumberChannelDescriptions: 0,
                mChannelDescriptions: AudioChannelDescription())
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256000,
                AVChannelLayoutKey: Data(bytes: [audioLayout], count: MemoryLayout<AudioChannelLayout>.size),
            ]
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioIn.expectsMediaDataInRealTime = true
            guard writer.canAdd(audioIn) else { throw WriterError.appendFailed }
            writer.add(audioIn)
            self.audioInput = audioIn
        }

        guard writer.startWriting() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        self.assetWriter = writer
        self.videoInput = input
        self.adaptor = adaptor
    }

    // MARK: Lifecycle (all mutations are confined to queue)

    func captureDidStart() {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.mode != .finished, self.mode != .finishing else { return }
            self.startupDeadline = ProcessInfo.processInfo.systemUptime + 10
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(50))
            timer.setEventHandler { [weak self] in
                guard let self = self else { return }
                if let writer = self.assetWriter, writer.status == .failed {
                    self.fail(writer.error ?? WriterError.appendFailed)
                } else if self.mode == .recording, self.frameCount == 0, let deadline = self.startupDeadline,
                          ProcessInfo.processInfo.systemUptime > deadline {
                    self.fail(WriterError.noFrames)
                }
                if self.sessionStarted {
                    self.handleHeartbeat(atSourceTime: CMClockGetTime(CMClockGetHostTimeClock()))
                    self.drainAudio()
                }
            }
            self.maintenanceTimer = timer
            timer.resume()
        }
    }

    func pause(atSourceTime time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async {
            guard self.mode == .recording else { return }
            self.pausedAt = time
            self.mode = .paused
        }
    }

    func resume(addingPausedDuration duration: TimeInterval) {
        queue.async {
            guard self.mode == .paused, duration.isFinite, duration >= 0 else { return }
            self.pauseOffset = CMTimeAdd(self.pauseOffset,
                CMTime(seconds: duration, preferredTimescale: 1_000_000_000))
            if let deadline = self.startupDeadline { self.startupDeadline = deadline + duration }
            self.pausedAt = nil
            self.systemAudioResumed = true
            self.micAudioResumed = true
            self.mode = .recording
        }
    }

    func requestStop(atSourceTime time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async {
            guard self.mode != .finished, self.stopTime == nil else { return }
            self.stopTime = self.adjustedTime(self.pausedAt ?? time)
            self.mode = .finishing
        }
    }

    /// Finalizes the movie. Returns once the file is complete, with any
    /// warning the writer reported during the take; throws when it is not
    /// complete. A take with frames is never deleted: after a failure or a
    /// timeout its completed fragments stay on disk for recovery. A take
    /// without frames leaves no file.
    @discardableResult
    func finish() async throws -> Finished {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Finished, Error>) in
            queue.async {
                if let result = self.finalResult { continuation.resume(with: result); return }
                self.finishWaiters.append(continuation)
                guard !self.finishingStarted else { return }
                self.finishingStarted = true
                self.mode = .finishing
                self.maintenanceTimer?.cancel()
                self.maintenanceTimer = nil
                guard let writer = self.assetWriter else {
                    self.complete(.failure(self.firstError ?? WriterError.appendFailed)); return
                }
                guard self.sessionStarted, self.frameCount > 0 else {
                    self.discardTakeWithoutFrames(writer)
                    self.complete(.failure(self.firstError ?? WriterError.noFrames)); return
                }
                guard writer.status == .writing else {
                    self.complete(.failure(self.firstError ?? writer.error ?? WriterError.appendFailed)); return
                }
                let requestedEnd = self.stopTime ?? self.adjustedTime(CMClockGetTime(CMClockGetHostTimeClock()))
                let end = CMTimeMaximum(requestedEnd, CMTimeAdd(self.lastVideoTime, self.frameDuration))
                self.drainForFinish(writer: writer, end: end)
            }
        }
    }

    /// A take that ends without a single frame holds no media, so its file
    /// goes. `cancelWriting()` deletes it only while the writer is still
    /// writing: once the writer failed (a first frame it refused, or a
    /// failure before any frame) the call does nothing, and the header-only
    /// file left behind read as a kept take: the engine marked it
    /// undelivered and pointed the user at it, and the next launch could not
    /// play it. A take with a frame never comes here: it keeps every fragment.
    private func discardTakeWithoutFrames(_ writer: AVAssetWriter) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard frameCount == 0 else { return }
        #if DEBUG
        let cancels = !cancelWritingIgnoredForTesting
        #else
        let cancels = true
        #endif
        if cancels { writer.cancelWriting() }
        let url = writer.outputURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Self.log.error("A take without frames left its file: \(Log.describe(error), privacy: .public)")
        }
    }

    private func drainForFinish(writer: AVAssetWriter, end: CMTime) {
        // Each input gets one readiness pump, all serialized on the writer's
        // queue. The final callback runs once after every input is marked done.
        var remaining = 1 + (audioInput == nil ? 0 : 1) + (micAudioInput == nil ? 0 : 1)
        let finishedInput = { [weak self] in
            guard let self = self, self.finalResult == nil else { return }
            remaining -= 1
            guard remaining == 0, !self.finishWritingStarted else { return }
            self.finishWritingStarted = true
            writer.endSession(atSourceTime: end)
            let startFinishWriting = { [weak self] in
                writer.finishWriting {
                    Self.parkedWriters.remove(writer)
                    guard let self = self else { return }
                    self.queue.async {
                        // A warning (audio dropped under overload, a format
                        // change) still leaves a complete, playable movie.
                        if writer.status == .completed {
                            self.complete(.success(Finished(warning: self.firstError)))
                        } else {
                            self.complete(.failure(self.firstError ?? writer.error ?? WriterError.appendFailed))
                        }
                    }
                }
            }
            #if DEBUG
            if let gate = self.finishWritingGateForTesting {
                gate(startFinishWriting)
                return
            }
            #endif
            startFinishWriting()
        }
        if let input = videoInput {
            var done = false
            input.requestMediaDataWhenReady(on: queue) { [weak self] in
                guard let self = self, !done, self.finalResult == nil else { return }
                guard self.accepts(input) else { return }
                // Extend the final captured/heartbeat image to the exact stop
                // time, without rounding the tail up to the next heartbeat.
                let finalFrameTime = CMTimeSubtract(end, self.frameDuration)
                if CMTimeCompare(finalFrameTime, self.lastVideoTime) > 0,
                   let buffer = self.lastVideoBuffer {
                    if self.adaptor?.append(buffer, withPresentationTime: finalFrameTime) != true {
                        self.fail(writer.error ?? WriterError.appendFailed)
                    }
                }
                done = true
                input.markAsFinished()
                finishedInput()
            }
        }
        for (input, isMic) in [(audioInput, false), (micAudioInput, true)] {
            guard let input = input else { continue }
            var done = false
            input.requestMediaDataWhenReady(on: queue) { [weak self] in
                guard let self = self, !done, self.finalResult == nil else { return }
                #if DEBUG
                if self.encoderStalledForTesting { return }
                #endif
                self.drainAudio(isMic: isMic)
                let empty = isMic ? self.pendingMicSamples.isEmpty : self.pendingAudioSamples.isEmpty
                guard empty || self.firstError != nil else { return }
                done = true
                if !isMic { self.systemAudioFinished = true }
                input.markAsFinished()
                finishedInput()
            }
        }
        queue.asyncAfter(deadline: .now() + finalizationTimeout) { [weak self, weak writer] in
            guard let self = self, let writer = writer, self.finalResult == nil else { return }
            self.finalizationDidTimeOut(writer)
        }
    }

    /// The drain or `finishWriting` outlived its deadline. Never calls
    /// `cancelWriting()`: AVFoundation deletes the output file, and with it
    /// every completed fragment of a take that has frames. The movie stays on
    /// disk, playable up to its last fragment, and the writer is kept alive in
    /// case AVFoundation still completes it.
    private func finalizationDidTimeOut(_ writer: AVAssetWriter) {
        if writer.status == .writing {
            Self.parkedWriters.insert(writer, holdingUpQuitFor: finalizationTimeout)
            if !finishWritingStarted {
                // Marks every input that is still draining as finished.
                finishWritingStarted = true
                writer.finishWriting { Self.parkedWriters.remove(writer) }
                complete(.failure(firstError ?? WriterError.finalizationTimedOut))
                return
            }
            // The running finishWriting may have ended since the first read,
            // its handler releasing the writer before it was parked.
            guard writer.status != .writing else {
                complete(.failure(firstError ?? WriterError.finalizationTimedOut))
                return
            }
            Self.parkedWriters.remove(writer)
        }
        // finishWriting completed just now: its result is already queued.
        guard writer.status != .completed else { return }
        complete(.failure(firstError ?? writer.error ?? WriterError.finalizationTimedOut))
    }

    /// Writers whose finalization outlived the watchdog. Each stays alive
    /// until AVFoundation's own completion handler runs.
    nonisolated private static let parkedWriters = ParkedAssetWriters()

    /// Writers still finishing after their take was reported.
    nonisolated static var parkedWriterCount: Int { parkedWriters.count }

    /// Whether Quit should still wait for a parked writer. Each one holds Quit
    /// up for one more `finalizationTimeout` after it was parked, in case
    /// AVFoundation still completes its movie, and never after that:
    /// AVFoundation may never complete it, and Quit is retried after its drain
    /// until nothing holds it up.
    nonisolated static var parkedWritersHoldUpQuit: Bool {
        parkedWriters.holdUpQuit(at: ProcessInfo.processInfo.systemUptime)
    }

    /// Quit's wait for parked writers. Returns once none holds Quit up, each
    /// having completed or run out of time, and reports whether all completed.
    /// A movie left unfinished keeps every completed fragment, and its take is
    /// undelivered, so the next launch offers it.
    nonisolated static func waitForParkedWritersBeforeQuit() async -> Bool {
        while parkedWritersHoldUpQuit {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { break }
        }
        return parkedWriters.count == 0
    }

    private func fail(_ error: Error) {
        guard firstError == nil, finalResult == nil else { return }
        firstError = error
        onFailure(error)
    }

    private func complete(_ result: Result<Finished, Error>) {
        guard finalResult == nil else { return }
        finalResult = result
        Self.log.notice("Recording audio: trimmed=\(self.audioStats.trimmed, privacy: .public) joined=\(self.audioStats.joined, privacy: .public) driftFrames=\(self.audioStats.driftFrames, privacy: .public) retimed=\(self.audioStats.retimed, privacy: .public) dropped=\(self.audioStats.droppedBeforeBoundary, privacy: .public) invalid=\(self.audioStats.invalid, privacy: .public) ignored=\(self.audioStats.ignored, privacy: .public) received=\(self.audioStats.received, privacy: .public) overflowSeconds=\(self.audioStats.overflowSeconds, privacy: .public) quietSeconds=\(self.audioStats.quietSeconds, privacy: .public) repeated=\(self.audioStats.repeatedFrames, privacy: .public) systemEnd=\(self.lastAudioEnd.seconds - self.startTime.seconds, privacy: .public) micEnd=\(self.lastMicEnd.seconds - self.startTime.seconds, privacy: .public)")
        mode = .finished
        maintenanceTimer?.cancel()
        maintenanceTimer = nil
        pendingAudioSamples.removeAll()
        pendingMicSamples.removeAll()
        lastVideoBuffer = nil
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        micAudioInput = nil
        adaptor = nil
        let waiters = finishWaiters
        finishWaiters.removeAll()
        for waiter in waiters { waiter.resume(with: result) }
    }

    // MARK: Sample handling (SCStream and mic delegates use this same queue)

    /// A static screen may produce only idle markers. A one-frame-per-second
    /// heartbeat keeps audio interleaving and recovery fragments advancing;
    /// retaining one image does not grow memory with the idle duration.
    @discardableResult
    func handleHeartbeat(atSourceTime time: CMTime) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard mode == .recording, time.isNumeric, lastVideoTime.isNumeric,
              let buffer = lastVideoBuffer,
              CMTimeCompare(CMTimeSubtract(adjustedTime(time), lastVideoTime), CMTime(value: 1, timescale: 1)) >= 0 else { return false }
        return appendVideoFrame(pixelBuffer: buffer, at: adjustedTime(time))
    }

    @discardableResult
    func handleFrame(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard presentationTime.isNumeric else { return false }
        let sourceTime = adjustedTime(presentationTime)
        guard !lastSourceVideoTime.isNumeric || CMTimeCompare(sourceTime, lastSourceVideoTime) > 0 else { return false }
        var outputTime = sourceTime
        if lastVideoTime.isNumeric, CMTimeCompare(outputTime, lastVideoTime) <= 0 {
            // A heartbeat uses the delivery clock. A newer captured image can
            // arrive just after that heartbeat with an earlier capture PTS.
            // Preserve the image at the next representable output timestamp;
            // only genuinely out-of-order captured frames are rejected above.
            let scale = VideoFrameCadence.captureTimeScale
            outputTime = CMTimeAdd(CMTimeConvertScale(lastVideoTime, timescale: scale, method: .roundAwayFromZero),
                                   CMTime(value: 1, timescale: scale))
        }
        guard appendVideoFrame(pixelBuffer: pixelBuffer, at: outputTime) else { return false }
        lastSourceVideoTime = sourceTime
        return true
    }

    private func appendVideoFrame(pixelBuffer: CVPixelBuffer, at time: CMTime) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard mode == .recording, firstError == nil, time.isNumeric,
              let writer = assetWriter, let input = videoInput, let adaptor = adaptor else { return false }
        guard writer.status == .writing else {
            fail(writer.error ?? WriterError.appendFailed); return false
        }
        guard !lastVideoTime.isNumeric || CMTimeCompare(time, lastVideoTime) > 0 else { return false }
        guard input.isReadyForMoreMediaData else { droppedVideoFrames += 1; return false }
        if !sessionStarted {
            startTime = time
            writer.startSession(atSourceTime: time)
            sessionStarted = true
            // Pre-roll that ends before the first frame would only be trimmed.
            pendingAudioSamples.removeSamples(endingBefore: time)
            pendingMicSamples.removeSamples(endingBefore: time)
            // Host time of media zero: the adjusted time plus any pause
            // offset accumulated before the first frame.
            onSessionStart?(CMTimeAdd(time, pauseOffset))
        }
        guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
            fail(writer.error ?? WriterError.appendFailed); return false
        }
        frameCount += 1
        lastVideoTime = time
        lastVideoBuffer = pixelBuffer
        drainAudio()
        return true
    }

    func handleSystemAudioSample(_ sample: CMSampleBuffer) { handleAudio(sample, isMic: false) }
    func handleMicSample(_ sample: CMSampleBuffer) { handleAudio(sample, isMic: true) }

    private func handleAudio(_ sample: CMSampleBuffer, isMic: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard mode == .recording, firstError == nil,
              (isMic ? micAudioInput : audioInput) != nil else {
            // Expected during stop and after a reported failure; counted only.
            audioStats.ignored += 1
            return
        }
        audioStats.received += 1
        guard RecordingSampleValidation.isValidAudio(sample),
              let owned = RecordingSampleValidation.ownedCopy(sample),
              let adjusted = SampleBufferTiming.shifted(owned, by: CMTimeMultiply(pauseOffset, multiplier: -1)) else {
            audioStats.invalid += 1
            if !audioStats.loggedInvalid {
                audioStats.loggedInvalid = true
                Self.log.error("Audio sample rejected (\(isMic ? "mic" : "system", privacy: .public)): \(RecordingSampleValidation.describe(sample), privacy: .public)")
            }
            return
        }
        let format = CMSampleBufferGetFormatDescription(sample)
        if let previous = isMic ? microphoneFormat : systemAudioFormat, let format = format,
           !CMFormatDescriptionEqual(previous, otherFormatDescription: format) {
            fail(WriterError.audioFormatChanged)
            return
        }
        if isMic {
            microphoneFormat = format
        } else {
            systemAudioFormat = format
            turnsWithoutSystemAudio = 0
        }
        if sessionStarted {
            if !appendPending(adjusted, isMic: isMic) {
                // Queue incoming system audio before inferring a silence gap;
                // otherwise the silence pump could overwrite this real buffer.
                drainAudio(isMic: isMic)
                if appendPending(adjusted, isMic: isMic) {
                    drainAudio(isMic: isMic)
                    return
                }
                // The encoder is not accepting audio (interleaving against a
                // stalled video track, disk or AAC backpressure). Losing the
                // oldest queued audio keeps the take; abort only if the
                // stall persists.
                if !makeRoomForAudio(adjusted, isMic: isMic) { return }
            }
        } else {
            // Pre-roll is useful only near the first complete video frame.
            // Keep the newest short window even if video never arrives.
            while !appendPending(adjusted, isMic: isMic), removeOldestPending(isMic: isMic) != nil {}
            trimPreRoll(isMic: isMic)
        }
        if sessionStarted { drainAudio(isMic: isMic) }
    }

    private func appendPending(_ sample: CMSampleBuffer, isMic: Bool) -> Bool {
        isMic ? pendingMicSamples.append(sample) : pendingAudioSamples.append(sample)
    }

    private func removeOldestPending(isMic: Bool) -> CMSampleBuffer? {
        isMic ? pendingMicSamples.removeFirst() : pendingAudioSamples.removeFirst()
    }

    private func trimPreRoll(isMic: Bool) {
        while (isMic ? pendingMicSamples.count : pendingAudioSamples.count) > 1,
              (isMic ? pendingMicSamples.bufferedSeconds : pendingAudioSamples.bufferedSeconds) > Self.preRollSeconds {
            _ = removeOldestPending(isMic: isMic)
        }
    }

    /// Drops the oldest queued audio to admit `sample`. Returns false (after
    /// failing the take) once more than `maximumDroppedSeconds` were dropped.
    private func makeRoomForAudio(_ sample: CMSampleBuffer, isMic: Bool) -> Bool {
        if !audioStats.loggedOverflow {
            audioStats.loggedOverflow = true
            let video = videoInput?.isReadyForMoreMediaData ?? false
            let audio = (isMic ? micAudioInput : audioInput)?.isReadyForMoreMediaData ?? false
            let lead = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), lastVideoTime).seconds
            Self.log.error("Audio queue full (\(isMic ? "mic" : "system", privacy: .public)): writer=\(self.assetWriter?.status.rawValue ?? -1, privacy: .public) videoReady=\(video, privacy: .public) audioReady=\(audio, privacy: .public) audioLeadsVideo=\(lead, privacy: .public)s droppedVideoFrames=\(self.droppedVideoFrames, privacy: .public) frames=\(self.frameCount, privacy: .public)")
        }
        while !appendPending(sample, isMic: isMic) {
            guard let oldest = removeOldestPending(isMic: isMic) else { return true }
            let seconds = max(0, CMSampleBufferGetDuration(oldest).seconds)
            audioStats.overflowSeconds += seconds
            if audioStats.overflowSeconds > Self.maximumDroppedAudioSeconds {
                fail(WriterError.audioOverload)
                return false
            }
        }
        return true
    }

    /// Total queued audio that may be dropped over one take before the
    /// recording is stopped.
    private static let maximumDroppedAudioSeconds = 30.0

    /// Audio kept before the first video frame. Generous because a first frame
    /// can arrive late with an earlier capture time than audio already queued;
    /// whatever ends before that frame is dropped once it arrives.
    private static let preRollSeconds = 5.0

    private func drainAudio() {
        turnsWithoutSystemAudio += 1
        drainAudio(isMic: false)
        drainAudio(isMic: true)
    }

    /// Whether `input` takes more media now.
    private func accepts(_ input: AVAssetWriterInput) -> Bool {
        #if DEBUG
        if encoderStalledForTesting { return false }
        #endif
        return input.isReadyForMoreMediaData
    }

    private func drainAudio(isMic: Bool) {
        if isMic { drainAudio(isMic: false) }
        guard sessionStarted, firstError == nil,
              isMic || !systemAudioFinished,
              let input = isMic ? micAudioInput : audioInput else { return }
        var silenceBuffers = 0
        while accepts(input) {
            let queued = isMic ? pendingMicSamples.first : pendingAudioSamples.first
            if let target = silenceTarget(isMic: isMic, before: queued) {
                // Yield after a few small buffers. The maintenance timer or
                // next captured sample continues on the next turn. Sound that
                // waits behind a long interval has to fit its queue meanwhile.
                guard silenceBuffers < (queued == nil ? 10 : 100) else { return }
                if let silence = silence(upTo: target, isMic: isMic) {
                    guard input.append(silence) else { fail(assetWriter?.error ?? WriterError.appendFailed); return }
                    didWriteSound(upTo: CMTimeAdd(silence.presentationTimeStamp, silence.duration), isMic: isMic)
                    audioStats.quietSeconds += silence.duration.seconds
                    silenceBuffers += 1
                    continue // Recheck readiness before appending real audio.
                }
                // A format silence can't be made in: sound that comes back
                // too early is better than no take.
                guard queued != nil else { fail(WriterError.appendFailed); return }
            }
            let sample = isMic ? pendingMicSamples.removeFirst() : pendingAudioSamples.removeFirst()
            guard let sample = sample else { break }
            let lastEnd = isMic ? lastMicEnd : lastAudioEnd
            let boundary = lastEnd.isNumeric ? CMTimeMaximum(startTime, lastEnd) : startTime
            // The session start and the first buffer after a resume begin a
            // new stretch of audio; every other boundary continues one.
            let continuous = lastEnd.isNumeric && !(isMic ? micAudioResumed : systemAudioResumed)
            guard let clipped = alignedAudio(sample, startingAt: boundary, continuous: continuous,
                                             follows: lastEnd.isNumeric, isMic: isMic) else { continue }
            guard input.append(clipped) else {
                fail(assetWriter?.error ?? WriterError.appendFailed); return
            }
            let end = CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(clipped), CMSampleBufferGetDuration(clipped))
            didWriteSound(upTo: end, isMic: isMic)
            if isMic { micAudioResumed = false } else { systemAudioResumed = false }
            // The clock runs slow: catch up by one frame of each buffer.
            if lastEnd.isNumeric,
               CMTimeCompare(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), boundary), AudioBoundaryPolicy.slowClockTolerance) > 0,
               accepts(input), let again = RecordingSampleValidation.lastFrame(of: clipped, at: end) {
                guard input.append(again) else { fail(assetWriter?.error ?? WriterError.appendFailed); return }
                didWriteSound(upTo: CMTimeAdd(end, CMSampleBufferGetDuration(again)), isMic: isMic)
                audioStats.repeatedFrames += 1
            }
        }
    }

    private func didWriteSound(upTo end: CMTime, isMic: Bool) {
        if isMic { lastMicEnd = end } else { lastAudioEnd = end }
    }

    private var systemAudioBoundary: CMTime {
        lastAudioEnd.isNumeric ? CMTimeMaximum(startTime, lastAudioEnd) : startTime
    }

    private func silence(upTo target: CMTime, isMic: Bool) -> CMSampleBuffer? {
        if silenceFormat == nil { silenceFormat = RecordingAudioSilence.systemFormat() }
        guard let format = isMic ? microphoneFormat : systemAudioFormat ?? silenceFormat else { return nil }
        return RecordingAudioSilence.buffer(from: isMic ? lastMicEnd : systemAudioBoundary, to: target, format: format)
    }

    /// Where a track's silence has to reach before `next` is written, or while
    /// nothing is waiting (`RecordingAudioSilence`). Only the system track is
    /// sparse. Once finishing, marking an empty input finished releases
    /// interleaving without manufacturing a potentially hours-long silent tail.
    private func silenceTarget(isMic: Bool, before next: CMSampleBuffer?) -> CMTime? {
        if let next {
            return RecordingAudioSilence.target(after: isMic ? lastMicEnd : lastAudioEnd,
                                                before: CMSampleBufferGetPresentationTimeStamp(next))
        }
        guard !isMic, !systemAudioFinished, mode == .recording else { return nil }
        if let microphone = micAudioInput,
           let target = RecordingAudioSilence.target(boundary: systemAudioBoundary, progress: lastMicEnd, hasQueuedAudio: false,
                                                     siblingStalled: !microphone.isReadyForMoreMediaData) { return target }
        // A heartbeat's frame is as late as the clock, and may run before sound
        // that was captured earlier when this queue was held up. A few turns
        // later such sound has arrived.
        guard turnsWithoutSystemAudio > 10 else { return nil }
        let progress = lastMicEnd.isNumeric ? CMTimeMaximum(lastVideoTime, lastMicEnd) : lastVideoTime
        return RecordingAudioSilence.target(quietSince: lastAudioEnd, progress: progress)
    }

    /// Aligns a queued buffer to the end of the audio already written, as
    /// `AudioBoundaryPolicy` decides. Capture clocks drift against the sample
    /// count and timestamps jitter, so most buffers overlap their predecessor
    /// by a fraction of a sample: a continuous stream loses only whole frames
    /// of overlap. If a buffer can't be trimmed it is moved to the boundary
    /// instead: silently dropping it would lose all audio from that point on.
    private func alignedAudio(_ sample: CMSampleBuffer, startingAt boundary: CMTime,
                              continuous: Bool, follows: Bool, isMic: Bool) -> CMSampleBuffer? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        switch AudioBoundaryPolicy.decision(presentationTime: pts, duration: CMSampleBufferGetDuration(sample),
            frameDuration: RecordingSampleValidation.frameDuration(of: sample) ?? .invalid,
            boundary: boundary, continuous: continuous) {
        case .append:
            // A track's first buffer keeps its time. AVFoundation puts any
            // other right behind the last one, whatever its time says. Saying
            // so here keeps count of where the sound written really ends.
            return follows ? SampleBufferTiming.retimed(sample, to: boundary) ?? sample : sample
        case .drop:
            audioStats.droppedBeforeBoundary += 1
            return nil
        case .join(let frames):
            if let joined = RecordingSampleValidation.audio(sample, droppingLeadingFrames: frames,
                                                            presentationTime: boundary) {
                audioStats.joined += 1
                audioStats.driftFrames += frames
                return joined
            }
        case .trimToBoundary:
            if let trimmed = RecordingSampleValidation.audio(sample, startingAt: boundary) {
                audioStats.trimmed += 1
                return trimmed
            }
        }
        audioStats.retimed += 1
        if !audioStats.loggedTrimFailure {
            audioStats.loggedTrimFailure = true
            Self.log.error("Audio trim failed (\(isMic ? "mic" : "system", privacy: .public)): \(RecordingSampleValidation.describe(sample), privacy: .public) overlap=\(CMTimeSubtract(boundary, pts).seconds, privacy: .public)")
        }
        return SampleBufferTiming.retimed(sample, to: boundary)
    }

    private struct AudioStats {
        var trimmed = 0, retimed = 0, droppedBeforeBoundary = 0, invalid = 0, ignored = 0, received = 0
        /// Continuous-stream buffers moved onto the boundary, and the whole
        /// frames of drift they gave up doing so.
        var joined = 0, driftFrames = 0
        /// Silence written for quiet intervals, and frames written twice for
        /// a clock that runs slow.
        var quietSeconds = 0.0, repeatedFrames = 0
        var loggedTrimFailure = false, loggedInvalid = false, loggedOverflow = false
        var overflowSeconds = 0.0
    }
    private var audioStats = AudioStats()
    private static let log = Log.recording

    private func adjustedTime(_ time: CMTime) -> CMTime { CMTimeSubtract(time, pauseOffset) }
}

/// Strong references to asset writers that must outlive their session. Used
/// from writer queues, AVFoundation's completion threads and Quit.
nonisolated private final class ParkedAssetWriters: @unchecked Sendable {
    private let lock = NSLock()
    /// Each writer, with the system uptime until which it holds up Quit.
    private var writers: [ObjectIdentifier: (writer: AVAssetWriter, quitDeadline: TimeInterval)] = [:]

    func insert(_ writer: AVAssetWriter, holdingUpQuitFor duration: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        writers[ObjectIdentifier(writer)] = (writer, ProcessInfo.processInfo.systemUptime + duration)
    }

    func remove(_ writer: AVAssetWriter) {
        lock.lock(); defer { lock.unlock() }
        writers.removeValue(forKey: ObjectIdentifier(writer))
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return writers.count
    }

    /// Whether a writer still holds up Quit at system uptime `now`. Once false
    /// it stays false until another writer is parked, so no Quit retry can
    /// find the same writer holding it up again.
    func holdUpQuit(at now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return writers.values.contains { now < $0.quitDeadline }
    }
}
