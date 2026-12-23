import AVFoundation
import CryptoKit
import XCTest

/// A take as the recorder leaves it, with everything in it numbered or timed:
/// a test can say which moment of which take a joined one shows and plays.
struct TakeFixture {
    struct Webcam {
        var size = CGSize(width: 160, height: 120)
        /// Frames of the movie before its first and after its last picture.
        var late = 0, early = 0
        /// Where the bubble was: seconds, center x, center y, size.
        var placement: [(Double, Double, Double, Double)] = []
        /// Tells the webcams of two takes apart.
        var tint: UInt8 = 60
    }

    var name = "Take"
    var frames = 60
    var fps = 30
    var size = CGSize(width: 320, height: 192)
    var codec = AVVideoCodecType.h264
    var tint: UInt8 = 60
    var microphone = true
    var systemAudio = true
    /// The frames during which each of them plays a short tone.
    var microphoneBlips = [7], systemBlips = [22]
    var webcam: Webcam?
    var pointer: (header: CursorTelemetry.Header, events: [CursorTelemetry.Event])?
    var markers: [Double] = []
    var status = RecordingSessionStore.Status.complete

    var duration: Double { Double(frames) / Double(fps) }

    /// A header as the recorder writes it for this take, at 2x.
    func header(hidden: Bool = true, mode: CursorTelemetry.KeystrokeMode? = .shortcutsOnly) -> CursorTelemetry.Header {
        CursorTelemetry.Header(sourcePointSize: CGSize(width: size.width / 2, height: size.height / 2), pixelSize: size,
                               frameRate: fps, createdAt: Date(timeIntervalSince1970: 0), cursorHiddenInVideo: hidden,
                               overlaysInTelemetry: hidden, keystrokeMode: mode)
    }

    /// Writes the take into the library.
    @discardableResult
    func write(into library: URL) async throws -> URL {
        let store = try RecordingSessionStore(filename: name, root: library)
        try await writeMovie(to: store.mediaURL)
        if let webcam {
            try await writeWebcam(webcam, to: store.directoryURL.appendingPathComponent(VideoCameraRecorder.filename))
            let samples = webcam.placement.map { CameraPlacementTrack.Sample(time: $0.0, centerX: $0.1, centerY: $0.2, size: $0.3) }
            try CameraPlacementTrack(samples: samples).encoded()?.write(to: store.directoryURL.appendingPathComponent(CameraPlacementTrack.filename))
        }
        if let pointer {
            var data = try CursorTelemetry.encodeHeader(pointer.header)
            for event in pointer.events { CursorTelemetry.encode(event, into: &data) }
            try data.write(to: store.directoryURL.appendingPathComponent(CursorTelemetry.filename))
        }
        if !markers.isEmpty {
            try JSONEncoder().encode(RecordingMarkers(markers: markers.map { .init(time: $0) }))
                .write(to: store.directoryURL.appendingPathComponent(RecordingMarkers.filename))
        }
        store.close(status: status, error: nil)
        return store.directoryURL
    }

    // MARK: Movies

    private func writeMovie(to url: URL) async throws {
        guard codec == .h264 else {
            return try await Self.writePlainly(to: url, size: size, settings: VideoEncodingSettings.outputSettings(
                width: Int(size.width), height: Int(size.height), fps: fps, codec: .hevc, quality: .high), fps: fps,
                frames: Array(0..<frames)) { try Self.numbered($0, size: size, tint: tint) }
        }
        let queue = DispatchQueue(label: "macshot.tests.take")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: Int(size.width), height: Int(size.height), fps: fps,
                                               recordSystemAudio: systemAudio, recordMicAudio: microphone, finalizationTimeout: 60)
        let samples = 48_000 / fps
        for tick in 0..<frames {
            let pixels = try Self.numbered(tick, size: size, tint: tint)
            let time = CMTime(value: Int64(4_800_000 + tick * samples), timescale: 48_000)
            let deadline = ProcessInfo.processInfo.systemUptime + 30
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                if ProcessInfo.processInfo.systemUptime > deadline { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            if microphone {
                let sound = try RecordingMediaFixture.audio(samples: samples, pts: time, frequency: 1000, phaseSample: tick * samples,
                                                            amplitude: microphoneBlips.contains(tick) ? 0.5 : 0)
                queue.sync { writer.handleMicSample(sound) }
            }
            if systemAudio {
                let sound = try RecordingMediaFixture.audio(samples: samples, pts: time, frequency: 2000, phaseSample: tick * samples,
                                                            amplitude: systemBlips.contains(tick) ? 0.5 : 0, rightFrequency: 2000)
                queue.sync { writer.handleSystemAudioSample(sound) }
            }
        }
        writer.requestStop(atSourceTime: CMTime(value: Int64(100 * fps + frames), timescale: CMTimeScale(fps)))
        _ = try await writer.finish()
    }

    /// As `VideoCameraRecorder` writes it, without having to keep up with a
    /// camera: on the screen's clock, from its first picture on.
    private func writeWebcam(_ webcam: Webcam, to url: URL) async throws {
        try await Self.writePlainly(to: url, size: webcam.size, settings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(webcam.size.width), AVVideoHeightKey: Int(webcam.size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000, AVVideoAllowFrameReorderingKey: false],
        ], fps: fps, frames: Array(webcam.late..<(frames - webcam.early))) { try Self.numbered($0, size: webcam.size, tint: webcam.tint) }
    }

    private static func writePlainly(to url: URL, size: CGSize, settings: [String: Any], fps: Int, frames: [Int],
                                     pixels: (Int) throws -> CVPixelBuffer) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.metadata = VideoFrameCadence.metadata(for: CMTime(value: 1, timescale: CMTimeScale(fps)))
        writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.mediaTimeScale = VideoFrameCadence.captureTimeScale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            // Tagged as the camera of a Mac tags them, which the file then says too.
            let picture = try pixels(frame)
            for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                                 (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                                 (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4)] {
                CVBufferSetAttachment(picture, key, value, .shouldPropagate)
            }
            XCTAssertTrue(adaptor.append(picture, withPresentationTime: CMTime(value: Int64(frame), timescale: CMTimeScale(fps))))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64((frames.last ?? 0) + 1), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    // MARK: Numbered pictures

    /// Eight black or white blocks across the middle, on the take's own shade
    /// of red.
    static func numbered(_ index: Int, size: CGSize, tint: UInt8) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let pixels = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)), stride = CVPixelBufferGetBytesPerRow(pixels)
        // A row at once: without the optimizer, a loop over the pixels takes
        // longer than all that a test does with them.
        func fill(_ area: CGRect, _ color: [UInt8]) {
            for y in Int(area.minY)..<Int(area.maxY) {
                memset_pattern4(base + y * stride + Int(area.minX) * 4, color, (Int(area.maxX) - Int(area.minX)) * 4)
            }
        }
        let picture = CGRect(origin: .zero, size: size)
        fill(picture, [20, 20, tint, 255])
        for bit in 0..<8 {
            let value: UInt8 = index & (1 << bit) == 0 ? 0 : 255
            fill(block(bit, in: picture), [value, value, value, 255])
        }
        return pixels
    }

    /// Two rows of four, in the middle of a picture: clear of a bubble's round corners.
    static func block(_ bit: Int, in picture: CGRect) -> CGRect {
        let side = CGSize(width: picture.width / 8, height: picture.height / 6)
        return CGRect(x: picture.midX - 2 * side.width + side.width * CGFloat(bit % 4),
                      y: picture.midY - side.height + side.height * CGFloat(bit / 4), width: side.width, height: side.height)
    }

    // MARK: Reading back

    struct Picture {
        let time: CMTime, duration: CMTime
        let width: Int, height: Int
        private let bytes: [UInt8]

        init(_ sample: CMSampleBuffer) throws {
            try self.init(try XCTUnwrap(sample.imageBuffer), time: sample.presentationTimeStamp, duration: sample.duration)
        }

        init(_ pixels: CVPixelBuffer, time: CMTime = .zero, duration: CMTime = .zero) throws {
            self.time = time
            self.duration = duration
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), row = width * 4
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)), stride = CVPixelBufferGetBytesPerRow(pixels)
            (self.width, self.height) = (width, height)
            bytes = [UInt8](unsafeUninitializedCapacity: row * height) { copy, count in
                for y in 0..<height { memcpy(copy.baseAddress! + y * row, base + y * stride, row) }
                count = row * height
            }
        }

        /// Red, green and blue, from the top left.
        func color(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let at = (min(height - 1, max(0, Int(y))) * width + min(width - 1, max(0, Int(x)))) * 4
            return [Int(bytes[at + 2]), Int(bytes[at + 1]), Int(bytes[at])]
        }

        /// The number in the picture, or in the part of it given in pixels.
        func number(in area: CGRect? = nil) -> Int {
            let area = area ?? CGRect(x: 0, y: 0, width: width, height: height)
            return (0..<8).reduce(0) {
                let block = TakeFixture.block($1, in: area)
                return color(block.midX, block.midY)[1] > 128 ? $0 | 1 << $1 : $0
            }
        }
    }

    static func pictures(of asset: AVAsset) throws -> [Picture] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first),
                                              outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result: [Picture] = []
        while let sample = output.copyNextSampleBuffer() {
            try autoreleasepool { if sample.imageBuffer != nil { result.append(try Picture(sample)) } }
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    /// The compressed frames as they are in the file.
    static func compressedFrames(of asset: AVAsset) throws -> [(time: CMTime, data: Data)] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first), outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result: [(CMTime, Data)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0, let data = sample.dataBuffer else { continue }
            XCTAssertEqual(sample.numSamples, 1)
            result.append((sample.presentationTimeStamp, try data.dataBytes()))
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    /// When each tone of a sound track starts.
    static func blips(in asset: AVAsset, track: AVAssetTrack) throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var starts: [Double] = [], lastLoud = -Double.infinity
        while let sample = output.copyNextSampleBuffer() {
            guard let data = sample.dataBuffer else { continue }
            let bytes = try data.dataBytes()
            let time = sample.presentationTimeStamp.seconds
            bytes.withUnsafeBytes { raw in
                for (index, value) in raw.bindMemory(to: Float.self).enumerated() where abs(value) > 0.1 {
                    let now = time + Double(index) / 48_000
                    if now - lastLoud > 0.01 { starts.append(now) }
                    lastLoud = now
                }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return starts
    }

    /// Every file of a folder and what is in it.
    static func contents(of folder: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        for case let file as URL in files! where !file.hasDirectoryPath {
            let digest = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
            result[String(file.path.dropFirst(folder.path.count))] = digest
        }
        return result
    }
}
