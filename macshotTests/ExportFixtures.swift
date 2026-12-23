import AVFoundation
import XCTest

/// Movies, headless editors and plans the export tests share.
@MainActor
enum ExportFixture {
    /// Writes a movie as the app does. Reading an edited film can get stuck
    /// inside macOS, about one time in 700, and gets through when it starts
    /// over (docs/studio-internals.md, "Reading an edited film").
    static func write(_ request: VideoTranscoder.Request) async throws {
        var first = request
        first.stallLimit = 20
        do {
            try await VideoTranscoder.export(first)
        } catch MediaExportPump.ExportError.stalled {
            try? FileManager.default.removeItem(at: request.outputURL)
            try await VideoTranscoder.export(request)
        }
    }

    /// An H.264 take: frame `index` is whatever `draw` paints, one second
    /// holds `fps` of them. Every tone gets a mono AAC track of its own.
    /// - Parameters:
    ///   - rate: Frames per 1.001 s instead, for a take from a TV camera (30
    ///     is 29.97 fps).
    ///   - soundStart: When the sound begins: nothing played on the Mac before.
    ///   - soundLength: Where it ends; nil for as long as the picture.
    ///   - soundRate: Samples per second of every sound track.
    ///   - colors: What the file says its color values mean; nil if it doesn't.
    static func movie(in directory: URL, size: CGSize = CGSize(width: 320, height: 180), fps: Int = 30, rate: Int? = nil,
                      frames: Int = 30, tones: [Double] = [], soundStart: Double = 0, soundLength: Double? = nil, soundRate: Int = 48_000,
                      colors: [String: String]? = VideoEncodingSettings.colorProperties,
                      draw: ((Int, CGContext) -> Void)? = nil) async throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let frameDuration = rate.map { CMTime(value: 1001, timescale: CMTimeScale($0 * 1000)) }
            ?? CMTime(value: 1, timescale: CMTimeScale(fps))
        let end = CMTimeMultiply(frameDuration, multiplier: Int32(frames))
        writer.metadata = VideoFrameCadence.metadata(for: frameDuration)
        var settings = VideoEncodingSettings.outputSettings(width: Int(size.width), height: Int(size.height), fps: fps,
                                                            codec: .h264, quality: .high)
        settings[AVVideoColorPropertiesKey] = colors
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.mediaTimeScale = 60_000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let sounds = tones.map { _ in
            AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: soundRate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: soundRate < 44_100 ? 32_000 : 128_000,
            ])
        }
        sounds.forEach { writer.add($0) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        func ready(_ input: AVAssetWriterInput) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        let samples = Int(((soundLength ?? end.seconds) * 48_000).rounded())
        func writePicture() async throws {
            for index in 0..<frames {
                try await ready(input)
                let pixels = try picture(size) { draw?(index, $0) ?? numbered(index, in: $0) }
                XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTimeMultiply(frameDuration, multiplier: Int32(index))))
            }
            input.markAsFinished()
        }
        func write(_ tone: Double, to sound: AVAssetWriterInput) async throws {
            for start in stride(from: Int((soundStart * 48_000).rounded()), to: samples, by: 1600) {
                try await ready(sound)
                XCTAssertTrue(sound.append(try RecordingMediaFixture.audio(samples: min(1600, samples - start),
                    pts: CMTime(value: CMTimeValue(start), timescale: 48_000), frequency: tone,
                    phaseSample: start, amplitude: 0.3)))
            }
            sound.markAsFinished()
        }
        // Each by itself: the writer holds back the one that is ahead, and
        // waiting for it in line with the others would wait forever.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await writePicture() }
            for (sound, tone) in zip(sounds, tones) { group.addTask { try await write(tone, to: sound) } }
            try await group.waitForAll()
        }
        // A sound that goes on after the last frame makes the movie longer.
        writer.endSession(atSourceTime: sounds.isEmpty ? end : CMTimeMaximum(end, CMTime(value: CMTimeValue(samples), timescale: 48_000)))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
        return url
    }

    /// Paints the whole frame one of 16 grays, `number(of:)` reads it back.
    static func numbered(_ index: Int, in context: CGContext) {
        let gray = CGFloat(24 + (index % 16) * 14) / 255
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    }

    /// Dark text on white, different in every line, that scrolls with `index`.
    static func text(_ index: Int, in context: CGContext, lineHeight: CGFloat = 14, speed: CGFloat = 0) {
        let width = CGFloat(context.width), height = CGFloat(context.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let offset = CGFloat(index) * speed
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: lineHeight * 0.7),
                                                         .foregroundColor: NSColor.black]
        let first = Int(offset / lineHeight)
        for line in first...(first + Int(height / lineHeight) + 1) {
            let words = (0..<12).map { String(UInt32(truncatingIfNeeded: (line &* 7919 &+ $0 &* 104_729) &* 2_654_435_761), radix: 36) }
            (words.joined(separator: " ") as NSString).draw(
                at: CGPoint(x: 4, y: height - CGFloat(line + 1) * lineHeight + offset), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Noise that changes with every frame: the most bits a picture can take.
    static func noise(_ index: Int, in context: CGContext) {
        guard let base = context.data else { return }
        var state = UInt64(truncatingIfNeeded: index &+ 1) &* 0x9E37_79B9_7F4A_7C15
        let pixels = base.assumingMemoryBound(to: UInt32.self)
        for word in 0..<(context.bytesPerRow / 4 * context.height) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            pixels[word] = UInt32(truncatingIfNeeded: state) | 0xFF00_0000
        }
    }

    static func picture(_ size: CGSize, draw: (CGContext) -> Void) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &result)
        let pixels = try XCTUnwrap(result)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        draw(context)
        return pixels
    }

    /// The editor's model of a movie, without a window.
    static func document(_ movie: URL, in directory: URL) async throws -> VideoEditorDocument {
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: DispatchQueue(label: "macshot.tests.export"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        // A folder of its own: an editor saves its edits by itself, and the
        // next one for the same movie would start with them.
        return VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                   externalProjectsRoot: directory.appendingPathComponent("projects-" + UUID().uuidString))
    }

    nonisolated static func plan(_ quality: VideoQuality, size: CGSize = CGSize(width: 64, height: 64), fps: Double = 30,
                     codec: VideoCodec = .h264) throws -> VideoExportEncodingPlan {
        try XCTUnwrap(VideoExportEncodingPlan.make(
            source: .init(size: size, averageBitrate: 0, codec: nil, nominalFPS: fps, minimumFrameDuration: 1 / fps),
            scale: 1, quality: quality, sourceDuration: 1, outputDuration: 1, codec: codec))
    }
}

/// An exported movie, read back from its file.
struct ExportedMovie {
    let url: URL
    let duration: Double
    let size: CGSize
    /// Four-character code of the picture's encoding ("avc1").
    let codec: String
    /// When each frame shows, in order.
    let frameTimes: [Double]
    let format: CMFormatDescription
    let audio: [Sound]

    struct Sound: Equatable {
        let codec: String
        let channels: Int
        let rate: Double
    }

    @MainActor static func read(_ url: URL) throws -> ExportedMovie {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first, "no picture")
        let format = try XCTUnwrap((track.formatDescriptions as? [CMFormatDescription])?.first)
        let sounds = try asset.tracks(withMediaType: .audio).map { track -> Sound in
            let format = try XCTUnwrap((track.formatDescriptions as? [CMAudioFormatDescription])?.first)
            let description = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
            return Sound(codec: fourCC(description.mFormatID), channels: Int(description.mChannelsPerFrame),
                         rate: description.mSampleRate)
        }
        return ExportedMovie(url: url, duration: asset.duration.seconds, size: track.naturalSize,
                             codec: fourCC(CMFormatDescriptionGetMediaSubType(format)),
                             frameTimes: try frameTimes(of: track, in: asset), format: format, audio: sounds)
    }

    nonisolated static func fourCC(_ code: FourCharCode) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    private static func frameTimes(of track: AVAssetTrack, in asset: AVAsset) throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.numSamples > 0 { times.append(sample.presentationTimeStamp.seconds) }
        }
        XCTAssertEqual(reader.status, .completed)
        // Files with B-frames start their media a frame or two early, which
        // the edit list skips. Compressed samples carry the media's times.
        let start = track.segments.first { !$0.isEmpty }?.timeMapping.source.start.seconds ?? 0
        return times.map { $0 - start }.sorted()
    }

    /// Every decoded frame, in BGRA.
    func frames(limit: Int = .max) throws -> [CVPixelBuffer] {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first),
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var frames: [CVPixelBuffer] = []
        while frames.count < limit, let sample = output.copyNextSampleBuffer() {
            if let image = sample.imageBuffer { frames.append(image) }
        }
        return frames
    }

    /// The number `ExportFixture.numbered` painted (0 to 15).
    static func number(of frame: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return -1 }
        let row = base.advanced(by: CVPixelBufferGetBytesPerRow(frame) * (CVPixelBufferGetHeight(frame) / 2))
        let green = row.load(fromByteOffset: CVPixelBufferGetWidth(frame) / 2 * 4 + 1, as: UInt8.self)
        return Int(((Double(green) - 24) / 14).rounded())
    }

    /// Peak signal-to-noise ratio of two frames of one size, in dB.
    static func similarity(_ a: CVPixelBuffer, _ b: CVPixelBuffer) throws -> Double {
        guard CVPixelBufferGetWidth(a) == CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(a) == CVPixelBufferGetHeight(b) else {
            XCTFail("the frames have different sizes"); return 0
        }
        for buffer in [a, b] { CVPixelBufferLockBaseAddress(buffer, .readOnly) }
        defer { for buffer in [a, b] { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) } }
        let first = try XCTUnwrap(CVPixelBufferGetBaseAddress(a)), second = try XCTUnwrap(CVPixelBufferGetBaseAddress(b))
        var sum = 0.0
        for y in 0..<CVPixelBufferGetHeight(a) {
            let p = first.advanced(by: y * CVPixelBufferGetBytesPerRow(a)).assumingMemoryBound(to: UInt8.self)
            let q = second.advanced(by: y * CVPixelBufferGetBytesPerRow(b)).assumingMemoryBound(to: UInt8.self)
            var line = 0
            for x in 0..<CVPixelBufferGetWidth(a) {
                for channel in 0..<3 { let d = Int(p[x * 4 + channel]) - Int(q[x * 4 + channel]); line += d * d }
            }
            sum += Double(line)
        }
        let mean = sum / Double(CVPixelBufferGetWidth(a) * CVPixelBufferGetHeight(a) * 3)
        return 10 * log10(255 * 255 / max(mean, 0.000001))
    }
}
