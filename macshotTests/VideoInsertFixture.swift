import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Movies and pictures whose every frame says what it is: a colour names the
/// file, eight black or white blocks count its frames. Read back from an
/// export, they tell exactly what is on screen and when.
@MainActor
enum InsertFixture {
    enum Mark: String, CaseIterable {
        case recording, red, blue, yellow, magenta, gray, black

        var rgb: [Int] {
            switch self {
            case .recording: return [40, 170, 20]
            case .red: return [220, 30, 30]
            case .blue: return [30, 60, 220]
            case .yellow: return [220, 210, 30]
            case .magenta: return [200, 30, 200]
            case .gray: return [90, 90, 90]
            case .black: return [0, 0, 0]
            }
        }
        var color: CGColor { CGColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1) }

        /// The mark a colour stands for; nil when it is none of them, as in a dissolve.
        init?(_ color: [Int]) {
            guard let nearest = Self.allCases.min(by: { $0.distance(color) < $1.distance(color) }), nearest.distance(color) < 40 else { return nil }
            self = nearest
        }
        func distance(_ color: [Int]) -> Int { zip(rgb, color).map { abs($0 - $1) }.max() ?? 0 }
    }

    /// Frame `number` of a file marked `mark`: the number across the upper
    /// half, the mark's colour everywhere else.
    static func draw(_ mark: Mark, number: Int, size: CGSize, in context: CGContext) {
        context.setFillColor(mark.color)
        context.fill(CGRect(origin: .zero, size: size))
        for bit in 0..<8 {
            context.setFillColor(CGColor(gray: number & (1 << bit) == 0 ? 0 : 1, alpha: 1))
            // Bottom-left origin: the upper half starts at the middle.
            context.fill(CGRect(x: size.width / 8 * CGFloat(bit), y: size.height / 2, width: size.width / 8, height: size.height / 2))
        }
    }

    /// The same as the pixels a recording is written from.
    static func pixels(_ mark: Mark, number: Int, size: CGSize, turned: Bool = false) throws -> CVPixelBuffer {
        let stored = turned ? CGSize(width: size.height, height: size.width) : size
        let buffer = try RecordingMediaFixture.pixels(width: Int(stored.width), height: Int(stored.height))
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(stored.width), height: Int(stored.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        // Held upright by a camera that stores its frames lying on their left side.
        if turned { context.translateBy(x: stored.width, y: 0); context.rotate(by: .pi / 2) }
        draw(mark, number: number, size: size, in: context)
        return buffer
    }

    /// Takes a picture's pixels upright again: a quarter turn clockwise.
    static func upright(_ size: CGSize) -> CGAffineTransform { CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.width, ty: 0) }

    struct Movie {
        var mark: Mark
        var size = CGSize(width: 320, height: 180)
        var frames = 60
        var fps: Int32 = 30
        /// Hz; nil for a silent movie.
        var tone: Double?
        var rate: Int32 = 48_000
        var turned = false
        var codec = AVVideoCodecType.h264
    }

    static func write(_ movie: Movie, to url: URL) async throws {
        let stored = movie.turned ? CGSize(width: movie.size.height, height: movie.size.width) : movie.size
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mp4" ? .mp4 : .mov)
        var settings: [String: Any] = [AVVideoCodecKey: movie.codec, AVVideoWidthKey: Int(stored.width), AVVideoHeightKey: Int(stored.height)]
        if movie.codec == .h264 || movie.codec == .hevc { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 3_000_000] }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = false
        if movie.turned { video.transform = upright(movie.size) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        var audio: AVAssetWriterInput?
        if movie.tone != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: movie.rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audio = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        // The writer interleaves the two, so whichever it wants next goes in.
        var pictures = 0, sounds = audio == nil ? movie.frames : 0
        var deadline = ProcessInfo.processInfo.systemUptime + 20
        while pictures < movie.frames || sounds < movie.frames {
            let before = pictures + sounds
            if pictures < movie.frames, video.isReadyForMoreMediaData {
                let pixels = try pixels(movie.mark, number: pictures, size: movie.size, turned: movie.turned)
                guard adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(pictures), timescale: movie.fps)) else { break }
                pictures += 1
                if pictures == movie.frames { video.markAsFinished() }
            }
            if sounds < movie.frames, let audio, let tone = movie.tone, audio.isReadyForMoreMediaData {
                let first = sounds * Int(movie.rate) / Int(movie.fps)
                let sample = try RecordingMediaFixture.audio(samples: (sounds + 1) * Int(movie.rate) / Int(movie.fps) - first, rate: movie.rate,
                    pts: CMTime(value: CMTimeValue(first), timescale: movie.rate), frequency: tone, phaseSample: first, amplitude: 0.3)
                guard audio.append(sample) else { break }
                sounds += 1
                if sounds == movie.frames { audio.markAsFinished() }
            }
            if pictures + sounds > before {
                deadline = ProcessInfo.processInfo.systemUptime + 20
            } else {
                if ProcessInfo.processInfo.systemUptime > deadline { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(movie.frames), timescale: movie.fps))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    static func picture(_ mark: Mark, number: Int = 0, size: CGSize = CGSize(width: 320, height: 180), to url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(mark, number: number, size: size, in: context)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    // MARK: The editor

    /// A recording opened by the editor. Its microphone plays 440 Hz, its
    /// system audio 880 Hz (left) and 1320 Hz (right).
    static func document(in directory: URL, frames: Int = 120, size: CGSize = CGSize(width: 320, height: 180)) async throws -> VideoEditorDocument {
        let url = try await RecordingMediaFixture.mixedMovie(in: directory, size: size, frameCount: frames,
                                                             pixelsForFrame: { try pixels(.recording, number: $0, size: size) })
        return try await open(url, in: directory)
    }

    static func open(_ url: URL, in directory: URL) async throws -> VideoEditorDocument {
        let snapshot = try VideoSourceSnapshot.prepare(url: url, deleteOnClose: false, workspaceRoot: directory.appendingPathComponent("working"),
                                                       cleanupQueue: DispatchQueue(label: "macshot.tests.inserts"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"))
        document.edit([.render]) { $0.look = VideoLook() }
        return document
    }

    /// A place for `name` in the project folder, which only exists once something is imported.
    private static func place(_ name: String, in document: VideoEditorDocument) throws -> URL {
        let url = try XCTUnwrap(document.projectMediaURL(name))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    /// Puts a movie into the project folder and describes it as importing it would.
    static func clip(_ movie: Movie, in document: VideoEditorDocument, at time: Double, for seconds: Double? = nil, from head: Double = 0,
                     extension ext: String = "mov") async throws -> VideoInsertSegment {
        let name = "insert-\(UUID().uuidString.prefix(8)).\(ext)"
        let url = try place(name, in: document)
        try await write(movie, to: url)
        let info = try await VideoMediaInfo.read(url)
        return VideoInsertSegment(kind: .clip, atTime: time, duration: seconds ?? info.duration - head, fileName: name, displayName: name,
                                  mediaStart: head, mediaDuration: info.duration, mediaSize: info.size, transition: 0,
                                  hasAudio: info.hasAudio, mediaBitrate: info.videoBitrate)
    }

    static func still(_ mark: Mark, in document: VideoEditorDocument, at time: Double, for seconds: Double, number: Int = 0,
                      size: CGSize = CGSize(width: 320, height: 180)) throws -> VideoInsertSegment {
        let name = "insert-\(UUID().uuidString.prefix(8)).png"
        try picture(mark, number: number, size: size, to: try place(name, in: document))
        return VideoInsertSegment(kind: .picture, atTime: time, duration: seconds, fileName: name, displayName: name, mediaSize: size, transition: 0)
    }

    static func card(_ mark: Mark, title: String = "", at time: Double, for seconds: Double) -> VideoInsertSegment {
        var card = VideoInsertSegment.Card()
        card.title = title
        card.usesProjectBackground = false
        card.background = VideoRGBA(Double(mark.rgb[0]) / 255, Double(mark.rgb[1]) / 255, Double(mark.rgb[2]) / 255)
        return VideoInsertSegment(kind: .card, atTime: time, duration: seconds, transition: 0, card: card)
    }

    // MARK: Reading an export back

    /// One picture of a finished video.
    struct Shot {
        let time: Double
        let width: Int, height: Int
        let bytes: [UInt8]

        init(_ image: CGImage, at time: Double) throws {
            self.time = time
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            self.bytes = bytes
        }

        /// Red, green and blue at a place given as fractions of `area`
        /// (itself in fractions of the picture), from the top left.
        func color(_ x: CGFloat, _ y: CGFloat, in area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [Int] {
            let px = min(width - 1, max(0, Int((area.minX + x * area.width) * CGFloat(width))))
            let py = min(height - 1, max(0, Int((area.minY + y * area.height) * CGFloat(height))))
            return (0..<3).map { Int(bytes[(py * width + px) * 4 + $0]) }
        }

        func mark(in area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Mark? { Mark(color(0.04, 0.92, in: area)) }
        /// Every block is judged by five places in it, so one that a video
        /// encoder only half renewed isn't mistaken for another number.
        func number(in area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Int {
            let places: [(x: CGFloat, y: CGFloat)] = [(0.5, 0.25), (0.25, 0.1), (0.75, 0.1), (0.25, 0.4), (0.75, 0.4)]
            return (0..<8).reduce(0) { number, bit in
                let white = places.filter { color((CGFloat(bit) + $0.x) / 8, $0.y, in: area)[1] > 128 }.count
                return white * 2 > places.count ? number | 1 << bit : number
            }
        }
    }

    static func shots(_ url: URL) throws -> [Shot] {
        if url.pathExtension == "gif" {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            var time = 0.0
            return try (0..<CGImageSourceGetCount(source)).map { index in
                let gif = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                defer { time += gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0 }
                return try Shot(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)), at: time)
            }
        }
        let asset = AVURLAsset(url: url)
        return try shots(of: try XCTUnwrap(asset.tracks(withMediaType: .video).first), in: asset)
    }

    /// Every picture of one track, also of a composition.
    static func shots(of track: AVAssetTrack, in asset: AVAsset) throws -> [Shot] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let context = CIContext()
        var result: [Shot] = []
        while let sample = output.copyNextSampleBuffer() {
            try autoreleasepool {
                let image = CIImage(cvPixelBuffer: try XCTUnwrap(sample.imageBuffer))
                result.append(try Shot(try XCTUnwrap(context.createCGImage(image, from: image.extent)), at: sample.presentationTimeStamp.seconds))
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    static func export(_ document: VideoEditorDocument, _ format: String, to directory: URL) async throws -> URL {
        var settings = VideoExportSettings()
        let exporter = VideoEditorExporter(document: document)
        if format == "gif" {
            settings.format = .gif
            settings.gifResolution = .original
            settings.gifFPS = 10
            let url = directory.appendingPathComponent("\(UUID().uuidString).gif")
            try await GIFExporter.export(try exporter.gifRequest(settings, outputURL: url))
            return url
        }
        settings.quality = try XCTUnwrap(VideoQuality(rawValue: format), format)
        let url = directory.appendingPathComponent("\(UUID().uuidString).mp4")
        try await exporter.mp4Job(settings, outputURL: url).export(to: url)
        return url
    }

    /// Loudness of `frequencies` over a stretch of an export's one sound
    /// track, the louder channel of each.
    static func tones(_ frequencies: [Double], in url: URL, from start: Double, to end: Double) throws -> [Double] {
        let asset = AVURLAsset(url: url)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 1)
        let levels = try AudioTones.levels(in: asset, frequencies: frequencies, window: Int(start * 48_000)..<Int(end * 48_000))
        return frequencies.indices.map { index in levels.map { $0[index] }.max() ?? 0 }
    }
}
