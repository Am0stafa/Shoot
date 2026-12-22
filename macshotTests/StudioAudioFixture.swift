import AVFoundation
import XCTest

/// Takes, sound files and measurements for the tests of what an edit sounds
/// like.
@MainActor
enum StudioAudioFixture {
    nonisolated static let rate = 48_000.0
    typealias Sound = (Double) -> Float

    nonisolated static func tone(_ frequency: Double, _ amplitude: Float = 0.3) -> Sound {
        { time in amplitude * Float(sin(2 * .pi * frequency * time)) }
    }

    // MARK: Takes

    /// A take like macshot's: H.264, then the microphone (mono) and system
    /// audio (stereo) as AAC, both exactly as long as the picture. Frame n
    /// shows its number (`frameNumbers`), or the one `shows` gives it: a screen
    /// on which nothing changes shows the same all the time.
    static func take(in directory: URL, seconds: Double, fps: Int = 30, microphone: Sound?, system: Sound? = nil,
                     shows: (Int) -> Int = { $0 }) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings:
            VideoEncodingSettings.outputSettings(width: 64, height: 64, fps: fps, codec: .h264, quality: .high))
        video.mediaTimeScale = 48_000
        // Inputs that wait for each other would otherwise never be ready.
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        let sounds = [(microphone, 1), (system, 2)].compactMap { sound, channels in
            sound.map { sound in
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                    AVEncoderBitRateKey: 160_000])
                input.expectsMediaDataInRealTime = true
                writer.add(input)
                return (input: input, channels: channels, sound: sound)
            }
        }
        XCTAssertTrue(writer.startWriting(), String(describing: writer.error))
        writer.startSession(atSourceTime: .zero)
        let samplesPerFrame = Int(rate) / fps
        let frames = Int((seconds * Double(fps)).rounded())
        for index in 0..<frames {
            let time = CMTime(value: CMTimeValue(index * samplesPerFrame), timescale: CMTimeScale(rate))
            try await ready(video, writer)
            XCTAssertTrue(adaptor.append(try numberedFrame(shows(index)), withPresentationTime: time))
            for sound in sounds {
                var samples: [Float] = []
                samples.reserveCapacity(samplesPerFrame * sound.channels)
                for sample in 0..<samplesPerFrame {
                    let value = sound.sound(Double(index * samplesPerFrame + sample) / rate)
                    for _ in 0..<sound.channels { samples.append(value) }
                }
                let format = try XCTUnwrap(AudioMixdown.format(channels: sound.channels))
                let buffer = try XCTUnwrap(AudioMixdown.buffer(of: samples, channels: sound.channels, format: format, at: time))
                try await ready(sound.input, writer)
                XCTAssertTrue(sound.input.append(buffer))
            }
        }
        video.markAsFinished()
        for sound in sounds { sound.input.markAsFinished() }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames * samplesPerFrame), timescale: CMTimeScale(rate)))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
        return url
    }

    /// A take in the recording library, with what the pointer and the keyboard
    /// did. Times count from its first frame.
    static func recordedTake(in directory: URL, seconds: Double, microphone: Sound?, system: Sound? = nil, clicks: [ClosedRange<Double>] = [],
                             keys: [Double] = [], shows: (Int) -> Int = { $0 }) async throws -> URL {
        let folder = library(in: directory).appendingPathComponent("take")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let movie = folder.appendingPathComponent("Recording.mp4")
        try FileManager.default.moveItem(at: try await take(in: directory, seconds: seconds, microphone: microphone, system: system, shows: shows), to: movie)
        let start = 100.0, size = CGSize(width: 64, height: 64)
        var data = try CursorTelemetry.encodeHeader(.init(sourcePointSize: size, pixelSize: size, frameRate: 30,
                                                          cursorHiddenInVideo: false, overlaysInTelemetry: false))
        var events: [(time: Double, event: CursorTelemetry.Event)] = [(0, .start(time: start)), (0, .move(time: start, x: 0.5, y: 0.5))]
        for click in clicks {
            events.append((click.lowerBound, .button(time: start + click.lowerBound, button: .left, down: true, x: 0.5, y: 0.5)))
            events.append((click.upperBound, .button(time: start + click.upperBound, button: .left, down: false, x: 0.5, y: 0.5)))
        }
        events += keys.map { ($0, .key(time: start + $0, down: true, keyCode: 0, modifiers: 0, characters: "")) }
        for (_, event) in events.sorted(by: { $0.time < $1.time }) { CursorTelemetry.encode(event, into: &data) }
        try data.write(to: folder.appendingPathComponent(CursorTelemetry.filename))
        return movie
    }

    private static func library(in directory: URL) -> URL { directory.appendingPathComponent("Recordings") }

    private static func ready(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    /// Twelve blocks, black or white: the bits of `index`.
    private static func numberedFrame(_ index: Int) throws -> CVPixelBuffer {
        let pixels = try RecordingMediaFixture.pixels()
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        for bit in 0..<12 {
            let value: UInt8 = index & (1 << bit) == 0 ? 0 : 255
            for y in (bit / 6 * 32)..<(bit / 6 * 32 + 32) {
                for x in (8 + bit % 6 * 8)..<(16 + bit % 6 * 8) {
                    let offset = y * CVPixelBufferGetBytesPerRow(pixels) + x * 4
                    for component in 0..<3 { bytes[offset + component] = value }
                }
            }
        }
        return pixels
    }

    /// The number each frame of a 64×64 video shows, and when.
    static func frameNumbers(of asset: AVAsset) throws -> [(time: Double, number: Int)] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first),
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result: [(Double, Int)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            var number = 0
            for bit in 0..<12 where bytes[(bit / 6 * 32 + 16) * CVPixelBufferGetBytesPerRow(pixels) + (12 + bit % 6 * 8) * 4] > 128 {
                number |= 1 << bit
            }
            result.append((sample.presentationTimeStamp.seconds, number))
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    /// The editor's document for a video file, with its project in `directory`.
    static func document(for url: URL, in directory: URL) async throws -> VideoEditorDocument {
        let snapshot = try VideoSourceSnapshot.prepare(url: url, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library(in: directory),
            cleanupQueue: DispatchQueue(label: "macshot.tests.studio-audio"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        return VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                   externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library(in: directory))
    }

    // MARK: Added sounds

    /// Writes a sound into the project's folder and returns its name there.
    static func write(_ sound: Sound, seconds: Double, rate: Double = StudioAudioFixture.rate, channels: AVAudioChannelCount = 1,
                      as ext: String = "caf", to document: VideoEditorDocument) throws -> String {
        let directory = try XCTUnwrap(document.projectDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "sound-\(UUID().uuidString.prefix(8)).\(ext)"
        try write(sound, seconds: seconds, rate: rate, channels: channels, to: directory.appendingPathComponent(name))
        return name
    }

    /// `.caf` and `.wav` keep every sample, `.m4a` is AAC.
    static func write(_ sound: Sound, seconds: Double, rate: Double = StudioAudioFixture.rate,
                      channels: AVAudioChannelCount = 1, to url: URL) throws {
        let settings: [String: Any] = url.pathExtension == "m4a"
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 192_000]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
               AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let total = Int((seconds * rate).rounded())
        var position = 0
        while position < total {
            let count = min(65_536, total - position)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            for channel in 0..<Int(channels) {
                let samples = buffer.floatChannelData![channel]
                for index in 0..<count { samples[index] = sound(Double(position + index) / rate) }
            }
            try file.write(from: buffer)
            position += count
        }
    }

    /// A picture and a sound in one file, joined to the edit where asked.
    static func joined(_ sound: @escaping Sound, seconds: Double, to document: VideoEditorDocument) async throws -> (Double, Double) -> VideoInsertSegment {
        let directory = try XCTUnwrap(document.projectDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "insert-\(UUID().uuidString.prefix(8)).mp4"
        let url = directory.appendingPathComponent(name)
        try FileManager.default.moveItem(at: try await take(in: directory, seconds: seconds, microphone: sound), to: url)
        let info = try await VideoMediaInfo.read(url)
        return { time, length in
            VideoInsertSegment(kind: .clip, atTime: time, duration: length, fileName: name, displayName: name, mediaDuration: info.duration,
                               mediaSize: info.size, transition: 0, hasAudio: info.hasAudio, mediaBitrate: info.videoBitrate)
        }
    }

    /// Writes a `.mov` of sounds: a track for each, beginning at a moment of
    /// its own.
    static func write(_ tracks: [(sound: Sound, start: Double, seconds: Double)], rate: Double = StudioAudioFixture.rate, to url: URL) async throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: true)).formatDescription
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let inputs = tracks.map { _ in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            return input
        }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for (track, input) in zip(tracks, inputs) {
            let samples = (0..<Int(track.seconds * rate)).map { track.sound(Double($0) / rate) }
            let start = CMTime(seconds: track.start, preferredTimescale: CMTimeScale(rate))
            XCTAssertTrue(input.append(try XCTUnwrap(AudioMixdown.buffer(of: samples, channels: 1, format: format, at: start))))
            input.markAsFinished()
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
    }

    // MARK: What comes out

    /// Exports an edit the way the editor does.
    static func export(_ document: VideoEditorDocument, quality: VideoQuality = .medium, in directory: URL) async throws -> AVURLAsset {
        var settings = VideoExportSettings()
        settings.quality = quality
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
        return AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    /// The samples of an asset's only audio track at 48 kHz, one array per
    /// channel, starting at time 0.
    static func channels(of asset: AVAsset) throws -> [[Float]] {
        let tracks = asset.tracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1, "one audio track")
        let track = try XCTUnwrap(tracks.first)
        let count = Int(try AudioTones.channels(of: track))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: count,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result = [[Float]](repeating: [], count: count)
        while let sample = output.copyNextSampleBuffer() {
            guard let data = sample.dataBuffer else { continue }
            var block = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
            block.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            let start = Int((sample.presentationTimeStamp.seconds * rate).rounded())
            for channel in 0..<count {
                while result[channel].count < start { result[channel].append(0) }
                result[channel] += stride(from: channel, to: block.count, by: count).map { block[$0] }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    static func samples(of asset: AVAsset) throws -> [Float] { try channels(of: asset)[0] }

    /// Amplitude of a tone around `time`, over 20 ms (a Hann window: tones
    /// nearby hardly count).
    nonisolated static func level(of frequency: Double, in samples: [Float], at time: Double, over window: Double = 0.02) -> Double {
        let half = Int(window * rate / 2), center = Int((time * rate).rounded())
        guard center - half >= 0, center + half <= samples.count, half > 0 else { return 0 }
        let windowed = (0..<2 * half).map { index in
            Double(samples[center - half + index]) * (1 - cos(.pi * Double(index) / Double(half)))
        }
        return AudioTones.goertzelAmplitude(windowed, frequency: frequency, sampleRate: rate)
    }

    /// When a tone first reaches half of `amplitude`, to a millisecond.
    nonisolated static func start(of frequency: Double, amplitude: Double, in samples: [Float], from: Double = 0) -> Double? {
        // At the start of a tone a centred window is half full.
        func isOn(_ time: Double) -> Bool { level(of: frequency, in: samples, at: time, over: 0.01) >= amplitude / 2 }
        let end = Double(samples.count) / rate
        guard let near = stride(from: from, to: end, by: 0.004).first(where: isOn) else { return nil }
        return stride(from: max(from, near - 0.006), to: end, by: 0.000_25).first(where: isOn)
    }

    nonisolated static func peak(_ samples: [Float], _ from: Double, _ to: Double) -> Float {
        let last = min(samples.count, Int(to * rate)), first = Int(from * rate)
        return first < last ? samples[first..<last].map(abs).max() ?? 0 : 0
    }
}
