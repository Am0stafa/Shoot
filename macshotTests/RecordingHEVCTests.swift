import AVFoundation
import XCTest

/// An HEVC take through everything that reads one after it was recorded.
@MainActor
final class RecordingHEVCTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try RecordingMediaFixture.skipWithoutHEVCEncoder()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// Two seconds at 30 fps with microphone and system audio. Each frame is
    /// one of 16 grays.
    private func take() async throws -> URL {
        try await RecordingMediaFixture.mixedMovie(in: directory, size: CGSize(width: 128, height: 96), codec: .hevc) { index in
            let pixels = try RecordingMediaFixture.pixels(width: 128, height: 96)
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(24 + index % 16 * 14), CVPixelBufferGetDataSize(pixels))
            return pixels
        }
    }

    private func videoTrack(_ url: URL) throws -> AVAssetTrack {
        try XCTUnwrap(AVURLAsset(url: url).tracks(withMediaType: .video).first)
    }

    private func codec(_ url: URL) throws -> CMVideoCodecType {
        CMFormatDescriptionGetMediaSubType(try XCTUnwrap(try videoTrack(url).formatDescriptions.first) as! CMFormatDescription)
    }

    /// Samples of the picture, decoded to grays or as they are in the file.
    private func samples(_ url: URL, decoded: Bool) throws -> [CMSampleBuffer] {
        // A track does not keep its asset.
        let asset = AVURLAsset(url: url)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: decoded
            ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [CMSampleBuffer] = []
        while let sample = output.copyNextSampleBuffer() { samples.append(sample) }
        XCTAssertEqual(reader.status, .completed, String(describing: reader.error))
        return samples.filter { CMSampleBufferGetNumSamples($0) > 0 }
    }

    /// The numbers the frames were painted with, in the order they are shown.
    private func numbers(_ url: URL) throws -> [Int] {
        try samples(url, decoded: true).map { sample in
            let pixels = try XCTUnwrap(sample.imageBuffer)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let middle = CVPixelBufferGetHeight(pixels) / 2 * CVPixelBufferGetBytesPerRow(pixels) + CVPixelBufferGetWidth(pixels) / 2 * 4
            return Int(((Double(base[middle + 1]) - 24) / 14).rounded())
        }
    }

    private let painted = (0..<60).map { $0 % 16 }

    func testTheFileIsWhatPlayersExpect() async throws {
        let movie = try await take()
        XCTAssertEqual(try codec(movie), kCMVideoCodecType_HEVC, "QuickTime Player and Safari play hvc1, not hev1")
        let asset = AVURLAsset(url: movie)
        XCTAssertEqual(VideoFrameCadence.declaredDuration(in: asset.metadata), CMTime(value: 1, timescale: 30))
        XCTAssertEqual(asset.duration.seconds, 2, accuracy: 0.001)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 2)
        XCTAssertEqual(try numbers(movie), painted)

        let format = try XCTUnwrap(try videoTrack(movie).formatDescriptions.first) as! CMFormatDescription
        let extensions = try XCTUnwrap(CMFormatDescriptionGetExtensions(format) as? [String: Any])
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String, AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    /// The writer accepts whatever the user selects, however small or large.
    func testEverySizeH264TakesIsRecorded() async throws {
        for (width, height) in [(2, 2), (16, 16), (34, 18), (130, 66), (6016, 3384)] {
            var played: [VideoCodec: Bool] = [:]
            for codec in [VideoCodec.h264, .hevc] {
                let url = directory.appendingPathComponent("\(codec)-\(width).mp4")
                let queue = DispatchQueue(label: "macshot.tests.hevc-sizes")
                let writer = try MP4WriterSession.make(queue: queue, url: url, width: width, height: height, fps: 60, codec: codec,
                                                       recordSystemAudio: false, recordMicAudio: false)
                let pixels = try RecordingMediaFixture.pixels(width: width, height: height)
                queue.sync { _ = writer.handleFrame(pixelBuffer: pixels, presentationTime: CMTime(value: 100, timescale: 1)) }
                writer.requestStop(atSourceTime: CMTime(value: 101, timescale: 1))
                do {
                    try await writer.finish()
                    played[codec] = try samples(url, decoded: true).isEmpty == false
                } catch {
                    played[codec] = false
                }
            }
            XCTAssertTrue(played[.hevc] == true || played[.h264] == false, "\(width)x\(height): \(played)")
        }
    }

    /// The editor opens it like any take, never hands it on as it is, claims
    /// no size it can't know, and exports a file that plays everywhere.
    func testStudioOpensAndExportsIt() async throws {
        let snapshot = try VideoSourceSnapshot.prepare(url: try await take(), deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: DispatchQueue(label: "macshot.tests.hevc"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        XCTAssertEqual(prepared.pixelSize, CGSize(width: 128, height: 96))
        let source = try XCTUnwrap(prepared.encodingSource)
        XCTAssertEqual(source.codec, kCMVideoCodecType_HEVC)
        XCTAssertEqual(source.frameDuration, CMTime(value: 1, timescale: 30))
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"))
        let exporter = VideoEditorExporter(document: document)
        for quality in [VideoQuality.high, .medium, .low] {
            var settings = VideoExportSettings()
            settings.quality = quality
            XCTAssertTrue(exporter.needsRender(settings))
            XCTAssertNil(exporter.estimatedBytes(settings))
            let output = directory.appendingPathComponent("\(quality).mp4")
            try await exporter.mp4Job(settings, outputURL: output).export(to: output)
            XCTAssertEqual(try codec(output), kCMVideoCodecType_H264)
            XCTAssertEqual(try videoTrack(output).naturalSize, CGSize(width: 128, height: 96))
            XCTAssertEqual(AVURLAsset(url: output).tracks(withMediaType: .audio).count, 1)
            XCTAssertEqual(try numbers(output), painted, "\(quality)")
        }
    }

    func testMergingTheSoundLeavesThePictureAsItIs() async throws {
        let movie = try await take(), merged = directory.appendingPathComponent("merged.mp4")
        try await AudioTrackMixer.export(source: movie, destination: merged, volumes: [1, 1])
        XCTAssertEqual(try codec(merged), kCMVideoCodecType_HEVC)
        XCTAssertEqual(AVURLAsset(url: merged).tracks(withMediaType: .audio).count, 1)
        XCTAssertEqual(VideoFrameCadence.declaredDuration(in: AVURLAsset(url: merged).metadata), CMTime(value: 1, timescale: 30))
        func bytes(_ url: URL) throws -> [Int] { try samples(url, decoded: false).map(CMSampleBufferGetTotalSampleSize) }
        XCTAssertEqual(try bytes(merged), try bytes(movie), "the picture was compressed again")
        XCTAssertEqual(try numbers(merged), painted)
    }

    func testRecordGIFConvertsIt() async throws {
        let output = directory.appendingPathComponent("take.gif")
        try await RecordingGIFConverter.convert(source: try await take(), to: output, fps: 15, scale: 0.5,
                                                cancellation: MediaExportCancellation(), progress: { _ in })
        let gif = try GIFTestMedia.decode(output)
        XCTAssertEqual(gif.size, CGSize(width: 64, height: 48))
        XCTAssertEqual(gif.delays.reduce(0, +), 2, accuracy: 0.02)
        XCTAssertEqual(gif.delays.count, 30, "every frame differs from the one before")
    }
}
