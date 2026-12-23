import AVFoundation
import XCTest

/// A take with a webcam file in a recording library of its own. Every frame
/// says which one it is: the recording by its red, the camera by its green.
/// A white bar on the camera's left edge tells its sides apart.
@MainActor
struct CameraTakeFixture {
    static let size = CGSize(width: 320, height: 200)
    static let cameraSize = CGSize(width: 160, height: 90)
    static let fps: Int32 = 30

    let document: VideoEditorDocument
    /// Red of every recorded frame, and green of every camera frame, as they
    /// decode from the files.
    let recordingLevels: [Int]
    let cameraLevels: [Int]

    static func level(_ frame: Int) -> UInt8 { UInt8(30 + frame * 3) }

    /// - Parameter camera: The frames the camera delivered, of `frames`.
    static func make(in directory: URL, frames: Int = 60, camera: Range<Int>? = nil) async throws -> CameraTakeFixture {
        let library = directory.appendingPathComponent("recordings")
        let folder = library.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recorded = try await RecordingMediaFixture.mixedMovie(in: directory, size: size, frameCount: frames) {
            try RecordingMediaFixture.pixels(red: level($0), green: 20, width: Int(size.width), height: Int(size.height))
        }
        let take = folder.appendingPathComponent("Recording.mp4")
        try FileManager.default.moveItem(at: recorded, to: take)
        try await writeCamera(to: folder.appendingPathComponent(VideoCameraRecorder.filename), frames: camera ?? 0..<frames)

        let snapshot = try VideoSourceSnapshot.prepare(url: take, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library,
            cleanupQueue: DispatchQueue(label: "macshot.tests.camera-take"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"),
                                           recordingsRoot: library)
        // Whatever look this Mac remembers.
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.camera.mirror = false
        }
        let cameraURL = try XCTUnwrap(document.cameraURL)
        let first = camera?.lowerBound ?? 0
        return CameraTakeFixture(document: document,
                                 recordingLevels: try levels(of: document.asset, frames: 0..<frames, channel: 0),
                                 cameraLevels: Array(repeating: -1, count: first)
                                    + (try levels(of: AVURLAsset(url: cameraURL), frames: camera ?? 0..<frames, channel: 1)))
    }

    /// The frame a level stands for.
    static func frame(of level: Int, in levels: [Int]) -> Int {
        levels.indices.min { abs(levels[$0] - level) < abs(levels[$1] - level) } ?? -1
    }

    private static func writeCamera(to url: URL, frames: Range<Int>) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(cameraSize.width), AVVideoHeightKey: Int(cameraSize.height),
            // Whole frames, so that no two levels end up the same.
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1, AVVideoAverageBitRateKey: 6_000_000],
            // So that every reader sees the same green.
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in frames {
            let pixels = try RecordingMediaFixture.pixels(red: 20, green: level(frame), width: Int(cameraSize.width),
                                                          height: Int(cameraSize.height))
            fill(pixels, CGRect(x: 0, y: 0, width: 16, height: cameraSize.height), 235)
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames.upperBound), timescale: fps))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }

    static func fill(_ buffer: CVPixelBuffer, _ rect: CGRect, _ value: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                for c in 0..<3 { base[y * stride + 4 * x + c] = value }
            }
        }
    }

    private static func levels(of asset: AVAsset, frames: Range<Int>, channel: Int) throws -> [Int] {
        let generator = CameraTakeFixture.generator(asset)
        return try frames.map { frame in
            let image = try generator.copyCGImage(at: CMTime(value: Int64(frame) * 2 + 1, timescale: fps * 2), actualTime: nil)
            return RenderedFrame(image)[image.width / 2, image.height / 2][channel]
        }
    }

    static func generator(_ asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        return generator
    }
}

/// A frame's pixels, counted from the top left.
struct RenderedFrame {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        self.bytes = bytes
    }

    subscript(x: Int, y: Int) -> [Int] {
        let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return bytes[i..<i + 3].map(Int.init)
    }
    subscript(p: CGPoint) -> [Int] { self[Int(p.x), Int(p.y)] }

    /// The largest difference of any channel.
    func largestDifference(_ other: RenderedFrame) -> Int {
        guard bytes.count == other.bytes.count else { return 255 }
        return zip(bytes, other.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }
}
