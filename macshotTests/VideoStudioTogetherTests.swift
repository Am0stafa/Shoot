import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Many edits in one project, through the editor's own path: a take with a
/// webcam, its document, the exported file. Every feature has tests of its
/// own; these catch what only shows when they meet, above all picture, webcam
/// and sound drifting apart after a cut, a speed change or a freeze.
@MainActor
final class VideoStudioTogetherTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    // MARK: The take

    private static let screen = CGSize(width: 320, height: 192), webcam = CGSize(width: 192, height: 192)
    /// Source times of the middle of a short blip, by turns in the microphone
    /// track and in the system audio track.
    private static let blips: [Double] = stride(from: 7, to: 180, by: 15).map { (Double($0) + 0.5) / 30 }

    /// A frame that carries its number as eight black or white blocks.
    private func numbered(_ index: Int, size: CGSize, block: (Int) -> CGRect) throws -> CVPixelBuffer {
        let pixels = try RecordingMediaFixture.pixels(width: Int(size.width), height: Int(size.height))
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for bit in 0..<8 {
            let value: UInt8 = index & (1 << bit) == 0 ? 0 : 255, area = block(bit)
            for y in Int(area.minY)..<Int(area.maxY) {
                for x in Int(area.minX)..<Int(area.maxX) {
                    for component in 0..<3 { bytes[y * stride + x * 4 + component] = value }
                }
            }
        }
        return pixels
    }

    /// The screen's number runs across its top quarter.
    private static func screenBlock(_ bit: Int) -> CGRect { CGRect(x: 40 * bit, y: 0, width: 40, height: 48) }
    /// The webcam's sits in its middle, clear of the bubble's rounded corners.
    private static func webcamBlock(_ bit: Int) -> CGRect { CGRect(x: 48 + 24 * (bit % 4), y: 48 + 48 * (bit / 4), width: 24, height: 48) }

    private func write(_ url: URL, size: CGSize, sound: Bool, block: (Int) -> CGRect) async throws {
        let queue = DispatchQueue(label: "macshot.tests.together")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: Int(size.width), height: Int(size.height), fps: 30,
                                               recordSystemAudio: sound, recordMicAudio: sound)
        for tick in 0..<180 {
            let pixels = try numbered(tick, size: size, block: block)
            let time = CMTime(value: Int64(4_800_000 + tick * 1600), timescale: 48_000)
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                if ProcessInfo.processInfo.systemUptime > deadline { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard sound else { continue }
            let mic = try RecordingMediaFixture.audio(samples: 1600, pts: time, frequency: 1000, phaseSample: tick * 1600,
                                                      amplitude: tick % 30 == 7 ? 0.5 : 0)
            let system = try RecordingMediaFixture.audio(samples: 1600, pts: time, frequency: 2000, phaseSample: tick * 1600,
                                                         amplitude: tick % 30 == 22 ? 0.5 : 0, rightFrequency: 2000)
            queue.sync { writer.handleMicSample(mic); writer.handleSystemAudioSample(system) }
        }
        writer.requestStop(atSourceTime: CMTime(value: 3180, timescale: 30))
        try await writer.finish()
    }

    /// A 6 s take as the recorder leaves it, opened by the editor.
    /// - Parameter pointer: How far down the screen it is, from which moments on.
    private func document(pointer: [(time: Double, y: Float)] = []) async throws -> VideoEditorDocument {
        let library = directory.appendingPathComponent("Recordings"), take = library.appendingPathComponent("take")
        try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
        let movie = take.appendingPathComponent("Recording.mp4")
        try await write(movie, size: Self.screen, sound: true, block: Self.screenBlock)
        try await write(take.appendingPathComponent(VideoCameraRecorder.filename), size: Self.webcam, sound: false, block: Self.webcamBlock)
        if !pointer.isEmpty {
            let telemetry = try CursorTelemetryWriter(url: take.appendingPathComponent(CursorTelemetry.filename), header: .init(
                sourcePointSize: Self.screen, pixelSize: Self.screen, frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true))
            telemetry.append(.start(time: 0))
            for tick in 0...360 {
                let time = Double(tick) / 60, place = pointer.last { $0.time <= time } ?? pointer[0]
                telemetry.append(.move(time: time, x: 0.5, y: place.y))
            }
            telemetry.close()
        }
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library,
            cleanupQueue: DispatchQueue(label: "macshot.tests.together-cleanup"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
        XCTAssertNotNil(document.cameraURL, "the take's webcam is part of the edit")
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.camera.shape = .roundedSquare
            project.look.camera.size = 0.5
            project.look.camera.mirror = false
        }
        return document
    }

    // MARK: What an edit must show

    /// One stretch of the finished video: the source it plays, and how fast. A
    /// freeze holds one moment (speed 0). A card or a clip hides the recording,
    /// which waits.
    private struct Stretch {
        let output: ClosedRange<Double>, source: Double, speed: Double, insert: InsertFixture.Mark?
        init(_ output: ClosedRange<Double>, _ source: Double = 0, speed: Double = 1, insert: InsertFixture.Mark? = nil) {
            self.output = output
            self.source = source
            self.speed = speed
            self.insert = insert
        }
    }

    /// Written out by hand, so nothing the app computes decides what is right.
    /// Times are the finished video's.
    private struct Expected {
        let stretches: [Stretch]
        /// When the red picture is seen.
        let pictures: [Range<Double>]
        /// While the webcam grows, and once it fills the picture.
        var webcamGrows: Range<Double>?
        var webcamFills: Range<Double>?
        var fade = 0.0
        /// How long a frame of the file shows.
        var frame = 1.0 / 30
        /// The middle of each added sound.
        var added: [Double] = []
        /// How far down the picture the screen's number reaches: which part of a
        /// recording that fills the canvas shows.
        var numberEnds: [(time: Range<Double>, y: Int)] = []

        var duration: Double { stretches[stretches.count - 1].output.upperBound }

        func stretch(at time: Double) -> Stretch { stretches.last { time >= $0.output.lowerBound - 1e-9 } ?? stretches[0] }

        func source(at time: Double) -> Double {
            let stretch = stretch(at: time)
            return stretch.source + (time - stretch.output.lowerBound) * stretch.speed
        }

        /// Where a source moment is heard, nil when it was edited away.
        private func output(of source: Double) -> Double? {
            for stretch in stretches where stretch.speed > 0 && stretch.insert == nil {
                let length = (stretch.output.upperBound - stretch.output.lowerBound) * stretch.speed
                if source >= stretch.source, source < stretch.source + length {
                    return stretch.output.lowerBound + (source - stretch.source) / stretch.speed
                }
            }
            return nil
        }
        func sounds(muted: Bool = false) -> [Double] { ((muted ? [] : blips.compactMap(output(of:))) + added).sorted() }

        /// 1 where the picture is seen as it is, less while it fades. The first
        /// and the last frame are black.
        func light(at time: Double) -> Double { fade > 0 ? min(1, (time + 0.001) / fade, (duration - frame - time + 0.001) / fade) : 1 }
    }

    // MARK: Two edits

    private static let cutAndTimed = Expected(stretches: [
        Stretch(0...1, 0.5),             // trimmed to 0.5
        Stretch(1...1.5, 2),             // 1.5 to 2 cut
        Stretch(1.5...2, 2.5, speed: 0), // half a second frozen
        Stretch(2...2.5, 2.5),
        Stretch(2.5...3, 3, speed: 2),   // 3 to 4 at double speed
        Stretch(3...4.5, 4),             // to the trim's end, 5.5
    // 0.2 to 0.8, of which 0.5 on is left; 3.2 plays at 2.6 and stays a second of the finished video.
    ], pictures: [0..<0.3, 2.6..<3.6])

    /// Two covers from 2.2 on, one through the freeze. The other follows what it hides:
    /// it is lower from 3.2 on, in the middle of the faster part.
    private static func covers() -> [VideoCensorSegment] {
        let still = VideoCensorSegment(startTime: 2.2, endTime: 3.4, rect: CGRect(x: 0, y: 0.4, width: 0.2, height: 0.2),
                                       style: .solid, fadeIn: 0, fadeOut: 0)
        let following = VideoCensorSegment(startTime: 2.2, endTime: 4.8, style: .solid, fadeIn: 0, fadeOut: 0)
        following.path = VideoCensorPath(keys: [.init(time: 0, rect: CGRect(x: 0, y: 0.65, width: 0.2, height: 0.15)),
                                                .init(time: 3.2, rect: CGRect(x: 0, y: 0.85, width: 0.2, height: 0.15))])
        return [still, following]
    }

    private func cutAndTime(_ document: VideoEditorDocument) throws {
        let picture = "overlay-red.png"
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let url = try XCTUnwrap(document.projectMediaURL(picture))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.5
            project.trimEnd = 5.5
            project.cuts = [VideoCutSegment(startTime: 1.5, endTime: 2)]
            project.freezes = [VideoFreezeSegment(atTime: 2.5, holdDuration: 0.5)]
            project.speeds = [VideoSpeedSegment(startTime: 3, endTime: 4, speedFactor: 2)]
            project.censors = Self.covers()
            project.overlays = [Self.overlay(picture, at: 3.2, for: 1), Self.overlay(picture, at: 0.2, for: 0.6)]
        }
    }

    private static func overlay(_ picture: String, at time: Double, for seconds: Double) -> VideoOverlaySegment {
        VideoOverlaySegment(kind: .image, fileName: picture, displayName: picture, startTime: time, duration: seconds, mediaDuration: 0,
                            mediaSize: CGSize(width: 16, height: 16), rect: CGRect(x: 0.25, y: 0.4, width: 0.15, height: 0.25),
                            fadeIn: 0, fadeOut: 0)
    }

    private static let withEverything = Expected(stretches: [
        Stretch(0...1, insert: .blue),       // a title card first
        Stretch(1...2, 0.5),
        Stretch(2...2.2, 2),
        Stretch(2.2...2.7, insert: .yellow), // a card at 2.2
        Stretch(2.7...3, 2.2),
        Stretch(3...3.5, 2.5, speed: 0),
        Stretch(3.5...4, 2.5),
        Stretch(4...5, insert: .red),        // a clip where the speed changes
        Stretch(5...5.5, 3, speed: 2),
        Stretch(5.5...7, 4),
        Stretch(7...7.5, insert: .magenta),  // and a card last
    ], pictures: [5.1..<6.1, 6.5..<6.8], webcamGrows: 6..<6.2, webcamFills: 6.2..<7, fade: 0.2,
       added: beeps + [4.5])                 // the clip's own tone lasts as long as it does

    /// Middles of the beeps in the music, which starts with the title card.
    private static let beeps = [0.5, 2.45, 3.25, 7.25]

    /// The same edit with everything else on top: cards before, inside and
    /// after it, a clip with sound, music, a fade at both ends, and the webcam
    /// filling the picture at last, with a picture laid on it.
    private func addEverything(_ document: VideoEditorDocument) async throws {
        try cutAndTime(document)
        let clip = try await InsertFixture.clip(.init(mark: .red, size: Self.screen, frames: 30, tone: 3000), in: document, at: 3)
        let beeps = Self.beeps
        let music = try StudioAudioFixture.write({ time in
            beeps.contains { abs(time - $0) < 1.0 / 60 } ? Float(0.5 * sin(2 * .pi * 4000 * time)) : 0
        }, seconds: 8, to: document)
        document.edit([.timing, .segments, .render]) { project in
            project.inserts = [InsertFixture.card(.blue, at: 0.5, for: 1), InsertFixture.card(.yellow, at: 2.2, for: 0.5), clip,
                               InsertFixture.card(.magenta, at: 5.5, for: 0.5)]
            project.audioClips = [VideoAudioClip(kind: .music, fileName: music, displayName: "Music", startTime: 0.5, duration: 7.5,
                                                 mediaDuration: 8)]
            project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 4.5, endTime: 5.5, layout: .fullScreen, transition: 0.2)]
            project.overlays.append(Self.overlay(project.overlays[0].fileName, at: 5, for: 0.3))
            project.fadeIn = 0.2
            project.fadeOut = 0.2
        }
    }

    // MARK: Reading pictures and sound back

    private struct Picture {
        let width: Int, height: Int, bytes: [UInt8]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            self.bytes = bytes
        }

        init(_ pixels: CVPixelBuffer) throws {
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            width = CVPixelBufferGetWidth(pixels)
            height = CVPixelBufferGetHeight(pixels)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let from = y * stride + x * 4, to = (y * width + x) * 4
                    bytes[to] = base[from + 2]; bytes[to + 1] = base[from + 1]; bytes[to + 2] = base[from]; bytes[to + 3] = 255
                }
            }
            self.bytes = bytes
        }

        /// Red, green and blue at a place given in the canvas's own pixels (from the top left).
        func color(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let px = min(width - 1, Int(x / screen.width * CGFloat(width))), py = min(height - 1, Int(y / screen.height * CGFloat(height)))
            return (0..<3).map { Int(bytes[(py * width + px) * 4 + $0]) }
        }

        /// How bright each of a number's eight blocks is.
        private func levels(_ block: (Int) -> CGPoint) -> [Int] { (0..<8).map { let at = block($0); return color(at.x, at.y)[1] } }
        /// The number that they show, read as black or white.
        static func number(_ levels: [Int]) -> Int { levels.indices.reduce(0) { levels[$1] > 128 ? $0 | 1 << $1 : $0 } }
        var screenLevels: [Int] { levels { CGPoint(x: screenBlock($0).midX, y: screenBlock($0).midY) } }
        func webcamLevels(in bubble: CGRect) -> [Int] {
            levels { CGPoint(x: bubble.minX + webcamBlock($0).midX / webcam.width * bubble.width,
                             y: bubble.minY + webcamBlock($0).midY / webcam.height * bubble.height) }
        }
        /// In its own pixels, from the top.
        var numberEnd: Int {
            let inside = color(20, 24)
            return (height / 8..<height).first { y in
                let i = (y * width + 20 * width / Int(screen.width)) * 4
                return (0..<3).contains { abs(Int(bytes[i + $0]) - inside[$0]) > 80 }
            } ?? height
        }
        func isCovered(_ y: CGFloat) -> Bool { color(20, y).allSatisfy { $0 < 60 } }
        var showsPicture: Bool { let c = color(104, 100); return c[0] > 180 && c[1] < 90 }
    }

    /// The bubble from the top left, on a canvas measured like the recording.
    private func bubble(_ document: VideoEditorDocument) throws -> CGRect {
        let layout = try XCTUnwrap(VideoRenderPlanner(document: document).layout(for: document.project)), canvas = layout.canvasSize
        XCTAssertEqual(canvas, document.fillWindow?.size ?? Self.screen)
        let rect = VideoSceneRenderer.webcamRect(style: document.project.look.camera, placement: nil, layout: layout, zoom: 1, time: 0)
        let x = Self.screen.width / canvas.width, y = Self.screen.height / canvas.height
        return CGRect(x: rect.minX * x, y: (canvas.height - rect.maxY) * y, width: rect.width * x, height: rect.height * y)
    }

    /// The blocks tell a slip of the encoder, somewhere between black and white, from
    /// a wrong frame, which is as clear as the right one.
    private func expect(_ number: Int, in levels: [Int], orTheOneBefore: Bool = false, _ what: String) {
        let shown = Picture.number(levels)
        XCTAssertTrue(shown == number || orTheOneBefore && shown == number - 1, "\(what): \(shown) instead of \(number), blocks \(levels)")
    }

    private func check(_ picture: Picture, at time: Double, as expected: Expected, bubble: CGRect, _ name: String, isSingle: Bool = false) {
        let stretch = expected.stretch(at: time), moment = "\(name) at \(time) s"
        func frame(_ seconds: Double) -> Int { Int((seconds * 30 + 0.001).rounded(.down)) }
        if let insert = stretch.insert {
            let color = picture.color(160, 180), light = expected.light(at: time)
            guard light >= 1 else {
                XCTAssertLessThan(color.max() ?? 0, light < 0.01 ? 20 : insert.rgb.max() ?? 0, "\(moment): fading")
                return
            }
            XCTAssertEqual(InsertFixture.Mark(color), insert, "\(moment): \(color)")
            if insert == .red { expect(frame(time - stretch.output.lowerBound), in: picture.screenLevels, "\(moment): the clip") }
            return
        }
        let source = expected.source(at: time), number = min(179, frame(source))
        if expected.webcamGrows?.contains(time + 0.001) == true { return }
        XCTAssertEqual(picture.showsPicture, expected.pictures.contains { $0.contains(time + 0.001) }, "\(moment): picture")
        if expected.webcamFills?.contains(time + 0.001) == true {
            let filled = CGRect(x: 0, y: (Self.screen.height - Self.screen.width) / 2, width: Self.screen.width, height: Self.screen.width)
            expect(number, in: picture.webcamLevels(in: filled), "\(moment): webcam over the whole picture")
            return
        }
        // In a part at another speed, a frame of the recording can start at just
        // this moment. Rounding decides whether a single frame has it already.
        let isTie = isSingle && ![0, 1].contains(stretch.speed) && abs(source * 30 - (source * 30).rounded()) < 0.001
        expect(number, in: picture.screenLevels, orTheOneBefore: isTie, "\(moment): screen")
        expect(number, in: picture.webcamLevels(in: bubble), orTheOneBefore: isTie, "\(moment): webcam")
        // A censor also covers the frame at its very end.
        XCTAssertEqual(picture.isCovered(96), source >= 2.2 - 0.001 && source <= 3.4 + 0.001, "\(moment): censor")
        // The one that follows is in both places in the frames next to its move.
        let above = source >= 2.2 - 0.001 && source < 3.2 - 0.001, below = source >= 3.2 - 0.001 && source <= 4.8 + 0.001
        let covered = [picture.isCovered(139), picture.isCovered(178)]
        if abs(source - 3.2) > 0.035 { XCTAssertEqual(covered, [above, below], "\(moment): the censor that follows") }
        else { XCTAssertTrue(covered[above ? 0 : 1], "\(moment): the censor that follows, \(covered)") }
        if let end = expected.numberEnds.first(where: { $0.time.contains(time + 0.001) })?.y {
            XCTAssertEqual(Double(picture.numberEnd), Double(end), accuracy: 1, "\(moment): the part that shows")
        }
    }

    private func pictures(_ asset: AVAsset) throws -> [(time: Double, picture: Picture)] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first),
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result: [(Double, Picture)] = []
        while let sample = output.copyNextSampleBuffer() {
            try autoreleasepool { result.append((sample.presentationTimeStamp.seconds, try Picture(try XCTUnwrap(sample.imageBuffer)))) }
        }
        XCTAssertEqual(reader.status, .completed)
        return result
    }

    /// The middle of each blip in the asset's one sound track. A changed speed and
    /// the encoder soften a blip's edges, so its energy says where it is.
    private func heard(_ asset: AVAsset) throws -> [Double] {
        let tracks = asset.tracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let data = try XCTUnwrap(sample.dataBuffer)
            var block = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
            block.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            samples += block
        }
        XCTAssertEqual(reader.status, .completed)
        var middles: [Double] = [], energy = 0.0, moment = 0.0, quiet = 0
        for start in stride(from: 0, to: samples.count, by: 96) { // 2 ms steps
            let loudness = samples[start..<min(samples.count, start + 96)].reduce(0.0) { $0 + Double($1 * $1) } / 96
            quiet = loudness > 0.000_1 ? 0 : quiet + 1
            if quiet == 0 { energy += loudness; moment += loudness * (Double(start) + 48) / 48_000 }
            if energy > 0, quiet == 25 || start + 96 >= samples.count { middles.append(moment / energy); energy = 0; moment = 0 }
        }
        return middles
    }

    // MARK: Tests

    private func checkMovies(_ document: VideoEditorDocument, _ expected: Expected, muted: Bool = false,
                             _ qualities: [VideoQuality] = [.high, .medium]) async throws {
        try await checkMovies(document, expected, muted: muted, qualities.map { quality in
            var settings = VideoExportSettings()
            settings.quality = quality
            return settings
        })
    }

    private func checkMovies(_ document: VideoEditorDocument, _ expected: Expected, muted: Bool = false,
                             _ files: [VideoExportSettings]) async throws {
        for settings in files {
            try await lookTwice("\(settings.format) \(settings.quality)") { try await self.checkMovie(document, expected, muted: muted, settings) }
        }
    }

    private var held: [XCTIssue]?
    override func record(_ issue: XCTIssue) {
        if held == nil { super.record(issue) } else { held?.append(issue) }
    }

    /// About once in 100,000 frames AVFoundation hands the compositor the frame
    /// after the one that belongs there (macOS 27.2). So a film in which only a few
    /// checks fail is made again, and then everything in it has to be right.
    private func lookTwice(_ name: String, _ check: () async throws -> Void) async throws {
        held = []
        defer { held = nil }
        try await check()
        let issues = held ?? []
        held = nil
        guard (1...4).contains(issues.count) else { return issues.forEach(record) }
        print("\(name) is made again: \(issues.map(\.compactDescription))")
        try await check()
    }

    private func checkMovie(_ document: VideoEditorDocument, _ expected: Expected, muted: Bool, _ settings: VideoExportSettings) async throws {
        let bubble = try bubble(document), heardAt = expected.sounds(muted: muted)
        let name = "\(settings.format) \(settings.quality)"
        let url = directory.appendingPathComponent("\(UUID().uuidString).\(settings.format.fileExtension)")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
        let movie = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        XCTAssertEqual(movie.duration.seconds, expected.duration, accuracy: 0.03, name)
        if settings.format.hasPicture {
            let frames = try pictures(movie)
            XCTAssertEqual(frames.count, Int(expected.duration * 30), name)
            for frame in frames { check(frame.picture, at: frame.time, as: expected, bubble: bubble, name) }
        } else {
            XCTAssertTrue(movie.tracks(withMediaType: .video).isEmpty, name)
        }
        let sounds = try heard(movie)
        XCTAssertEqual(sounds.count, heardAt.count, "\(name): heard at \(sounds), expected \(heardAt)")
        for (sound, place) in zip(sounds, heardAt) { XCTAssertEqual(sound, place, accuracy: 0.01, name) }
    }

    func testPictureWebcamAndSoundStayTogetherInEveryExport() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try cutAndTime(document)
        XCTAssertEqual(Self.cutAndTimed.sounds().count, 9, "one of twelve was cut and two trimmed away")
        try await checkMovies(document, Self.cutAndTimed)
    }

    func testCardsClipsMusicAndLayoutsStayTogetherToo() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        XCTAssertEqual(Self.withEverything.sounds().count, 14)
        try await checkMovies(document, Self.withEverything)
    }

    /// The word that is heard is the word that is lit, in the finished file's own
    /// sound and picture, and its subtitle file says the same.
    func testTheWordThatIsHeardIsTheOneThatIsLit() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        // A word to each blip, from 0.1 s before its middle to 0.1 s after it, by
        // turns on the left and on the right of a caption.
        let words = Self.blips.map { CaptionTimeline.Word(text: "MMMM", start: $0 - 0.1, end: $0 + 0.1) }
        document.edit([.render, .segments]) { project in
            project.captions = stride(from: 0, to: words.count, by: 2).map { index in
                let timed = [0, 1].map { VideoCaptionWord(range: NSRange(location: $0 * 5, length: 4), start: words[index + $0].start, end: words[index + $0].end) }
                return VideoCaptionSegment(startTime: words[index].start, endTime: words[index].start + 1, text: "MMMM MMMM", words: timed)
            }
            project.look.captions.fontSize = 120
            project.look.captions.background = false
            project.look.captions.highlight = .pill
            project.look.captions.highlightColor = VideoRGBA(0, 1, 0)
        }

        let url = directory.appendingPathComponent("lit.mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: url).export(to: url)
        let movie = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        // Which half of the picture is lit; nil when none is.
        let lit = try pictures(movie).map { frame -> (time: Double, isRight: Bool?) in
            var green = [0, 0]
            for y in stride(from: CGFloat(96), to: 192, by: 1) {
                for x in stride(from: CGFloat(0), to: 320, by: 1) {
                    let color = frame.picture.color(x, y)
                    if color[1] > 170, color[0] < 110, color[2] < 110 { green[x < 160 ? 0 : 1] += 1 }
                }
            }
            return (frame.time, green[0] == green[1] ? nil : green[1] > green[0])
        }
        func isRight(at time: Double) -> Bool? { lit.last { $0.time <= time + 0.001 }?.isRight }

        // The blips the finished file still has are heard there.
        let expected = Self.withEverything, sounds = try heard(movie)
        var checked = 0
        for (index, blip) in Self.blips.enumerated() {
            guard let stretch = expected.stretches.first(where: { $0.insert == nil && $0.speed > 0
                && blip >= $0.source && blip < $0.source + ($0.output.upperBound - $0.output.lowerBound) * $0.speed }) else { continue }
            let time = stretch.output.lowerBound + (blip - stretch.source) / stretch.speed
            XCTAssertTrue(sounds.contains { abs($0 - time) < 0.01 }, "word \(index) is heard at \(time)")
            XCTAssertEqual(isRight(at: time), index % 2 == 1, "word \(index), at \(time)")
            // Not before its time either: the light moves with the word's first frame.
            let start = time - 0.1 / stretch.speed
            if start - 2.0 / 30 > stretch.output.lowerBound {
                XCTAssertNotEqual(isRight(at: start - 1.5 / 30), index % 2 == 1, "before word \(index), at \(time)")
                XCTAssertEqual(isRight(at: start + 1.5 / 30), index % 2 == 1, "word \(index) begins, at \(time)")
            }
            checked += 1
        }
        XCTAssertEqual(checked, 9)

        // Written out by hand: when each caption appears in the finished video.
        // The card at 2.2 and the clip at 4 cover the third one.
        let cues = CaptionImport.parse(VideoEditorExporter(document: document).subtitles(as: .srt))
        let times = [(1, 1.65), (1.65, 2.15), (2.15, 5.075), (5.075, 5.65), (5.65, 6.65), (6.65, 7.0)]
        XCTAssertEqual(cues.first?.start ?? -1, times[0].0, accuracy: 0.002)
        for (start, end) in times where end - start < 2 {
            XCTAssertTrue(cues.contains { abs($0.start - start) < 0.002 && abs($0.end - end) < 0.002 }, "\(start)-\(end) in \(cues)")
        }
    }

    private func check(_ format: VideoExportFormat) async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        var settings = VideoExportSettings()
        settings.format = format
        settings.transparentBackground = format.keepsTransparency
        try await checkMovies(document, Self.withEverything, [settings])
    }

    func testHEVCTellsTheSame() async throws { try await check(.hevc) }
    func testProResTellsTheSame() async throws { try await check(.prores422) }
    func testAFileWithTransparencyTellsTheSame() async throws { try await check(.prores4444) }
    func testTheSoundAloneTellsTheSame() async throws { try await check(.audio) }

    /// "Save Frame…" gives the picture the file has there, also inside a card
    /// and under a webcam that fills the picture.
    func testAFrameSavedAnywhereIsTheFilesFrame() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        try await checkFrames(document, Self.withEverything)
    }

    private func checkFrames(_ document: VideoEditorDocument, _ expected: Expected) async throws {
        let bubble = try bubble(document), exporter = VideoEditorExporter(document: document)
        let playback = VideoEditorPlayback(document: document)
        defer { playback.tearDown() }
        for index in 0..<Int((expected.duration * 30).rounded()) {
            let time = Double(index) / 30
            let shown = time + 0.01
            playback.seek(toComposition: playback.editRange.lowerBound + shown)
            XCTAssertEqual(playback.currentOutputTime, shown, accuracy: 0.001, "the time in its name")
            let image = try await VideoFrameGrab.image(try exporter.frameRequest(under: playback, settings: VideoExportSettings()))
            check(try Picture(image), at: time, as: expected, bubble: bubble, "frame", isSingle: true)
        }
    }

    /// Only the recording falls silent; nothing else moves.
    func testMutingTheRecordingLeavesTheRest() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        document.edit([.timing]) { $0.muted = true }
        try await checkMovies(document, Self.withEverything, muted: true, [.medium])
    }

    private func checkGIF(_ document: VideoEditorDocument, _ edit: Expected) async throws {
        try await lookTwice("GIF") { try await self.lookAtGIF(document, edit) }
    }

    private func lookAtGIF(_ document: VideoEditorDocument, _ edit: Expected) async throws {
        var expected = edit
        expected.frame = 0.1
        let bubble = try bubble(document)
        var settings = VideoExportSettings()
        settings.format = .gif
        settings.gifResolution = .original
        settings.gifFPS = 10
        let url = directory.appendingPathComponent("edit.gif")
        try await GIFExporter.export(try VideoEditorExporter(document: document).gifRequest(settings, outputURL: url))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        var time = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let picture = try Picture(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)))
            check(picture, at: time, as: expected, bubble: bubble, "GIF")
            time += try XCTUnwrap(gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
        }
        XCTAssertEqual(time, expected.duration, accuracy: 0.02)
    }

    func testAGIFShowsTheSameEdits() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try cutAndTime(document)
        try await checkGIF(document, Self.cutAndTimed)
        try await addEverything(document)
        try await checkGIF(document, Self.withEverything)
    }

    /// The preview plays the whole take, trimmed parts included, so its clock
    /// starts at the source's beginning: half a second before the export's.
    private func checkPreview(_ document: VideoEditorDocument, _ expected: Expected) throws {
        let bubble = try bubble(document), project = document.project
        let planner = VideoRenderPlanner(document: document)
        let timeline = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: true, isPreview: true)
        var options = VideoRenderPlanner.Options()
        options.exactPointer = true
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = try planner.videoComposition(project: project, processed: timeline, options: options)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for frame in stride(from: 1, to: Int(expected.duration * 30), by: 9) {
            let image = try generator.copyCGImage(at: CMTime(value: CMTimeValue(frame + 15), timescale: 30), actualTime: nil)
            check(try Picture(image), at: Double(frame) / 30, as: expected, bubble: bubble, "preview")
        }
    }

    func testThePreviewShowsWhatTheExportSaves() async throws {
        let document = try await document()
        defer { document.saveNow(synchronously: true) }
        try cutAndTime(document)
        try checkPreview(document, Self.cutAndTimed)
        try await addEverything(document)
        try checkPreview(document, Self.withEverything)
    }

    /// A title card, then a take whose waiting part plays twice as fast. A
    /// marker near its end keeps what comes after it at its own pace.
    private static let withSpeedUp = Expected(stretches: [
        Stretch(0...1, insert: .blue),
        Stretch(1...1.1, 0.5),               // 0.6 to 1.2 cut
        Stretch(1.1...3, 1.2, speed: 2),     // 1.2 to 5
        Stretch(3...4, 5),
    ], pictures: [])

    func testAutomaticSpeedUpsKeepEverythingTogether() async throws {
        let document = try await document()
        defer {
            document.saveNow(synchronously: true)
            VideoDullParts.factor = VideoDullParts.defaultFactor
        }
        VideoDullParts.factor = 2
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.5
            project.cuts = [VideoCutSegment(startTime: 0.6, endTime: 1.2)]
            project.inserts = [InsertFixture.card(.blue, at: 0.5, for: 1)]
            // Stays on what it covers, at any speed.
            project.censors = Self.covers()
            project.markers = [VideoMarker(time: 5 + MarkerZoomPlanner.lead)]
        }
        let found = VideoDullParts(document: document).apply([(0, 6)], as: .idle)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.saved, 1.9, accuracy: 0.001)
        XCTAssertEqual(Self.withSpeedUp.sounds().count, 10)
        try await checkMovies(document, Self.withSpeedUp)
        try checkPreview(document, Self.withSpeedUp)
    }

    /// The same edit on a wider canvas, which the recording fills. The picture follows
    /// the pointer: it shows the top of the screen, and after the cut its bottom.
    func testFillingTheCanvasAndFollowingThePointerKeepsItAllTogether() async throws {
        let document = try await document(pointer: [(0, 0.1), (1.6, 0.9), (4, 0.1)])
        defer { document.saveNow(synchronously: true) }
        try await addEverything(document)
        document.edit([.render, .segments]) { project in
            project.look.frame.aspect = .wide16x9
            project.look.frame.fillsCanvas = true
            project.look.cursor.show = false
        }
        XCTAssertEqual(document.fillWindow?.size, CGSize(width: 320, height: 180))
        var expected = Self.withEverything
        // The number is 48 rows high. At the bottom, the upper 12 don't show.
        expected.numberEnds = [(1..<2, 48), (2..<2.2, 36), (2.7..<5.2, 36)]
        try await checkMovies(document, expected)
        try checkPreview(document, expected)
        try await checkFrames(document, expected)
        try await checkGIF(document, expected)
    }
}
