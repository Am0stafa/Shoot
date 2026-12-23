import AVFoundation
import VideoToolbox
import XCTest

/// High used to be AVFoundation's best-quality preset. These hold the encoder
/// settings that replaced it to what was measured against the preset.
@MainActor
final class VideoExportHighQualityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func exportHigh(_ movie: URL) async throws -> ExportedMovie {
        let document = try await ExportFixture.document(movie, in: directory)
        let output = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: output).export(to: output)
        return try ExportedMovie.read(output)
    }

    /// The preset kept its H.264 level by dropping every other frame of a
    /// 60 fps take larger than 1080p.
    func testEveryFrameOfALargeSixtyFPSTakeIsExported() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 3024, height: 1964), fps: 60, frames: 24)
        let exported = try await exportHigh(movie)
        XCTAssertEqual(exported.size, CGSize(width: 3024, height: 1964))
        XCTAssertEqual(exported.duration, 24.0 / 60, accuracy: 0.0001)
        XCTAssertEqual(exported.frameTimes.count, 24)
        for (index, time) in exported.frameTimes.enumerated() { XCTAssertEqual(time, Double(index) / 60, accuracy: 0.0005) }
        XCTAssertEqual(try exported.frames().map(ExportedMovie.number), (0..<24).map { $0 % 16 })
    }

    func testTheFileIsWhatPlayersExpect() async throws {
        let exported = try await exportHigh(ExportFixture.movie(in: directory, tones: [440, 880]))
        XCTAssertEqual(exported.codec, "avc1")
        XCTAssertEqual(exported.audio, [.init(codec: "aac ", channels: 2, rate: 48_000)])
        XCTAssertTrue(try MP4Boxes.isFastStart(exported.url))
        let extensions = try XCTUnwrap(CMFormatDescriptionGetExtensions(exported.format) as? [String: Any])
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String, AVVideoYCbCrMatrix_ITU_R_709_2)
        let cadence = VideoFrameCadence.declaredDuration(in: AVURLAsset(url: exported.url).metadata)
        XCTAssertEqual(try XCTUnwrap(cadence).seconds, 1.0 / 30, accuracy: 0.000001)
    }

    func testScrollingTextStaysSharp() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1280, height: 720), frames: 24) {
            ExportFixture.text($0, in: $1, speed: 3)
        }
        let source = try ExportedMovie.read(movie).frames(), exported = try await exportHigh(movie).frames()
        XCTAssertEqual(source.count, exported.count)
        let quality = try zip(source, exported).map { try ExportedMovie.similarity($0, $1) }
        // The preset's worst frames of such a take are at 35 to 40 dB.
        XCTAssertGreaterThan(try XCTUnwrap(quality.min()), 41, "\(quality)")
    }

    // MARK: Bitrate

    func testHighSpendsMoreOnLargerAndFasterPicturesButFewerBitsOnEachPixel() throws {
        func rate(_ width: Double, _ height: Double, _ fps: Double, codec: VideoCodec = .h264) throws -> Double {
            Double(try ExportFixture.plan(.high, size: CGSize(width: width, height: height), fps: fps, codec: codec).videoBitrate) / 1_000_000
        }
        // Around 1.25 times what the preset wrote for a moving take:
        // 10.7, 18.5, 22.4 and 25.9 Mbit/s.
        XCTAssertEqual(try rate(1920, 1080, 30), 13.4, accuracy: 0.1)
        XCTAssertEqual(try rate(1920, 1080, 60), 23.3, accuracy: 0.1)
        XCTAssertEqual(try rate(3024, 1964, 30), 28, accuracy: 0.1)
        XCTAssertEqual(try rate(3840, 2160, 30), 35.4, accuracy: 0.1)
        XCTAssertEqual(try rate(3840, 2160, 60), 61.6, accuracy: 0.1)
        XCTAssertEqual(try rate(4096, 4096, 120), 80, "there is a limit")
        XCTAssertEqual(try rate(1920, 1080, 30, codec: .hevc), 13.4 * 0.75, accuracy: 0.1)
        XCTAssertGreaterThan(try rate(320, 180, 30), 0.9, "small pictures get enough")
    }

    /// A zoom over a still take needs many times the bits the take did.
    func testHighDoesNotFollowASourceThatNeededFewBits() throws {
        func plan(_ quality: VideoQuality) throws -> Int {
            try XCTUnwrap(VideoExportEncodingPlan.make(
                source: .init(size: CGSize(width: 1920, height: 1080), averageBitrate: 300_000, codec: kCMVideoCodecType_H264,
                              nominalFPS: 30, minimumFrameDuration: 1.0 / 30),
                scale: 1, quality: quality, sourceDuration: 60, outputDuration: 60)).videoBitrate
        }
        XCTAssertEqual(try plan(.high), 13_400_000)
        XCTAssertEqual(try plan(.medium), 240_000)
    }

    // MARK: Encoders

    private func compression(_ settings: [String: Any]) -> [String: Any] {
        settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
    }

    func testAnEncoderOnlyGetsSettingsItKnows() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Look-ahead came with macOS 15") }
        let look = kVTCompressionPropertyKey_SuggestedLookAheadFrameCount as String
        let finest = kVTCompressionPropertyKey_MinAllowedFrameQP as String
        let plan = try ExportFixture.plan(.high, size: CGSize(width: 1920, height: 1080))
        let full = compression(plan.outputSettings { _ in true })
        XCTAssertEqual(full[look] as? Int, 16)
        XCTAssertEqual(full[finest] as? Int, 18)
        XCTAssertEqual(full[AVVideoAverageBitRateKey] as? Int, plan.videoBitrate)
        // Without look-ahead the same quality takes more bits.
        let old = compression(plan.outputSettings { compression($0)[look] == nil && compression($0)[finest] == nil })
        XCTAssertNil(old[look])
        XCTAssertNil(old[finest])
        XCTAssertEqual(old[AVVideoAverageBitRateKey] as? Int, Int(Double(plan.videoBitrate) * 1.6))
        // Medium and Low promise a size, whatever the encoder.
        let medium = try ExportFixture.plan(.medium, size: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(compression(medium.outputSettings { compression($0)[look] == nil })[AVVideoAverageBitRateKey] as? Int, medium.videoBitrate)
    }

    /// No hardware H.264 encoder takes 5K, and the software one knows neither
    /// setting: handing them over takes the whole app down.
    func testAPictureOnlyTheSoftwareEncoderTakesIsExported() async throws {
        let asset = AVURLAsset(url: try await ExportFixture.movie(in: directory, size: CGSize(width: 320, height: 180), frames: 3))
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let size = CGSize(width: 5120, height: 2880)
        let output = directory.appendingPathComponent("large.mp4")
        let plan = try ExportFixture.plan(.high, size: size)
        var request = VideoTranscoder.Request(asset: asset, videoTrack: track, audioTracks: [],
            composition: try VideoCompositionRendering.scaleComposition(track: track, renderSize: size, duration: asset.duration,
                                                                        frameDuration: CMTime(value: 1, timescale: 30)),
            timeRange: CMTimeRange(start: .zero, duration: asset.duration), outputURL: output,
            videoSettings: plan.outputSettings, decodedSize: nil, outputTransform: .identity)
        request.encodingPlan = plan
        try await VideoTranscoder.export(request)
        let exported = try ExportedMovie.read(output)
        XCTAssertEqual(exported.size, size)
        XCTAssertEqual(exported.frameTimes.count, 3)
    }

    func testSettingsTheWriterRefusesFailTheExportInsteadOfTheApp() async throws {
        let asset = AVURLAsset(url: try await ExportFixture.movie(in: directory, frames: 3))
        let output = directory.appendingPathComponent("refused.mp4")
        var settings = try ExportFixture.plan(.high, size: CGSize(width: 320, height: 180)).outputSettings
        settings[AVVideoCompressionPropertiesKey] = ["NoEncoderKnowsThis": 1]
        do {
            try await VideoTranscoder.export(.init(asset: asset, videoTrack: XCTUnwrap(asset.tracks(withMediaType: .video).first),
                audioTracks: [], composition: nil, timeRange: CMTimeRange(start: .zero, duration: asset.duration),
                outputURL: output, videoSettings: settings, decodedSize: nil, outputTransform: .identity))
            XCTFail("exported with settings the encoder doesn't know")
        } catch MediaExportPump.ExportError.invalidSetup {} catch { XCTFail("unexpected error: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}
