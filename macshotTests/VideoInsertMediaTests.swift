import AVFoundation
import CoreImage
import VideoToolbox
import XCTest

/// Clips and pictures from anywhere, and how they and cards sit on the
/// canvas, judged by the pixels.
@MainActor
final class VideoInsertMediaTests: XCTestCase {
    private typealias Mark = InsertFixture.Mark
    private typealias Shot = InsertFixture.Shot
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func use(_ inserts: [VideoInsertSegment], in document: VideoEditorDocument, _ change: @escaping (VideoProject) -> Void = { _ in }) {
        document.edit([.timing, .segments, .render]) { $0.inserts = inserts; change($0) }
    }

    /// Pictures of the preview at the given seconds.
    private func preview(_ document: VideoEditorDocument, at times: [Double]) throws -> [Shot] {
        let planner = VideoRenderPlanner(document: document)
        let processed = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false)
        let generator = AVAssetImageGenerator(asset: processed.composition)
        generator.videoComposition = try planner.videoComposition(project: document.project, processed: processed, options: .init())
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try times.map { try Shot(try generator.copyCGImage(at: CMTime(seconds: $0, preferredTimescale: 600), actualTime: nil), at: $0) }
    }

    // MARK: Kinds of media

    /// 60 and 24 frames a second, HEVC, 44.1 kHz, larger than the recording,
    /// and filmed holding the phone upright.
    func testClipsOfAnyKindPlayUprightAtTheirOwnSpeed() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let fast = try await InsertFixture.clip(.init(mark: .red, size: CGSize(width: 640, height: 360), frames: 60, fps: 60, tone: 3000,
                                                      rate: 44_100, codec: .hevc), in: document, at: 0)
        let film = try await InsertFixture.clip(.init(mark: .blue, size: CGSize(width: 480, height: 270), frames: 24, fps: 24), in: document, at: 0.5)
        let phone = try await InsertFixture.clip(.init(mark: .magenta, size: CGSize(width: 180, height: 320), frames: 30, tone: 5000, turned: true),
                                                 in: document, at: 1, extension: "mp4")
        XCTAssertEqual(phone.mediaSize, CGSize(width: 180, height: 320))
        use([fast, film, phone], in: document)
        let column = CGRect(x: (1 - 101.25 / 320) / 2, y: 0, width: 101.25 / 320, height: 1)
        for format in ["high", "medium"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let shots = try InsertFixture.shots(url)
            XCTAssertEqual(shots.count, 120, format)
            var wrong: [String] = []
            for (frame, shot) in shots.enumerated() {
                let expected: (Mark, Int)
                switch frame {
                case ..<30: expected = (.red, frame * 2)
                case ..<45: expected = (.recording, frame - 30)
                case ..<75: expected = (.blue, (frame - 45) * 24 / 30)
                case ..<90: expected = (.recording, frame - 60)
                default: expected = (.magenta, frame - 90)
                }
                let area = frame < 90 ? CGRect(x: 0, y: 0, width: 1, height: 1) : column
                if shot.mark(in: area) != expected.0 || shot.number(in: area) != expected.1 {
                    wrong.append("\(frame): \(shot.mark(in: area)?.rawValue ?? "\(shot.color(0.04, 0.92, in: area))") \(shot.number(in: area)), not \(expected)")
                }
            }
            XCTAssertEqual(wrong.count, 0, "\(format): " + wrong.prefix(10).joined(separator: "; "))
            // Nothing around an upright clip on a canvas without a frame.
            for x in [0.05, 0.25, 0.75, 0.95] { XCTAssertEqual(Mark(shots[100].color(x, 0.9)), .black, format) }
            let sound = try InsertFixture.tones([440, 3000, 5000], in: url, from: 0.1, to: 0.9) + InsertFixture.tones([440, 3000, 5000], in: url, from: 3.1, to: 3.9)
            for (level, expected) in zip(sound, [0, 0.3, 0, 0, 0, 0.3]) { XCTAssertEqual(level, expected, accuracy: 0.06, "\(format) \(sound)") }
        }
    }

    /// An HDR clip comes out as the system shows it on an ordinary screen,
    /// neither washed out nor clipped, among pictures that aren't HDR.
    func testAnHDRClipIsToneMapped() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let clip = try await InsertFixture.clip(.init(mark: .red, frames: 2), in: document, at: 0.5, for: 1)
        let url = try XCTUnwrap(document.projectMediaURL(clip.fileName))
        // Four colours side by side; the last is white well above paper white.
        let colors: [[CGFloat]] = [[0.8, 0.1, 0.1], [0.1, 0.5, 0.2], [0.45, 0.45, 0.45], [3, 3, 3]]
        try FileManager.default.removeItem(at: url)
        do { try await Self.writeHLG(colors, frames: 30, to: url) } catch CocoaError.featureUnsupported { throw XCTSkip("no 10-bit HEVC encoder") }
        let info = try await VideoMediaInfo.read(url)
        XCTAssertEqual(info.duration, 1, accuracy: 0.01)
        clip.mediaDuration = info.duration
        use([clip], in: document)

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        let reference = try Shot(try generator.copyCGImage(at: CMTime(value: 15, timescale: 30), actualTime: nil), at: 0)
        for format in ["high", "medium", "gif"] {
            let shots = try InsertFixture.shots(try await InsertFixture.export(document, format, to: directory))
            if format != "gif" { XCTAssertEqual(shots.count, 60, format) }
            let shot = try XCTUnwrap(shots.last { $0.time < 1 })
            for column in colors.indices {
                let x = (CGFloat(column) + 0.5) / 4
                let shown = shot.color(x, 0.5), expected = reference.color(x, 0.5)
                for channel in 0..<3 { XCTAssertEqual(shown[channel], expected[channel], accuracy: 24, "\(format) \(colors[column]): \(shown), not \(expected)") }
            }
            let shades = colors.indices.map { shot.color((CGFloat($0) + 0.5) / 4, 0.5) }
            XCTAssertGreaterThan(shades[0][0], shades[0][1] + 80, "red stays red: \(shades)")
            XCTAssertGreaterThan(shades[1][1], shades[1][0] + 40, "green stays green: \(shades)")
            XCTAssertGreaterThan(shades[3][1], shades[2][1] + 60, "highlights stay brighter than mid gray: \(shades)")
            XCTAssertEqual(shots[format == "gif" ? 1 : 5].mark(), .recording, "the recording around it is as it was")
        }
    }

    private static func writeHLG(_ colors: [[CGFloat]], frames: Int, to url: URL) async throws {
        let size = CGSize(width: 320, height: 180)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020],
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel, AVVideoAverageBitRateKey: 4_000_000],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw CocoaError(.featureUnsupported) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.featureUnsupported) }
        writer.startSession(atSourceTime: .zero)
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020)] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let picture = colors.enumerated().reduce(CIImage.empty()) { below, entry in
            let (index, c) = entry
            let stripe = CGRect(x: size.width / CGFloat(colors.count) * CGFloat(index), y: 0, width: size.width / CGFloat(colors.count), height: size.height)
            return CIImage(color: CIColor(red: c[0], green: c[1], blue: c[2], alpha: 1, colorSpace: space)!).cropped(to: stripe).composited(over: below)
        }
        let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh.rawValue])
        context.render(picture, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.itur_2100_HLG))
        for frame in 0..<frames {
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !input.isReadyForMoreMediaData {
                if ProcessInfo.processInfo.systemUptime > deadline { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: 30))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Joining recordings: twenty of them are as exact as one, and don't take
    /// twenty decoders.
    func testTwentyJoinedClipsStayInStep() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let marks: [Mark] = [.red, .blue, .yellow, .magenta]
        var clips: [VideoInsertSegment] = []
        for index in 0..<20 {
            // 0.3 s at 25 frames a second is 7.5 frames, so no clip starts on
            // a frame of the export by itself.
            clips.append(try await InsertFixture.clip(.init(mark: marks[index % 4], frames: 10, fps: 25, tone: index % 2 == 0 ? 3000 : 5000),
                                                      in: document, at: 1, for: 0.3))
        }
        use(clips, in: document)
        let processed = try VideoRenderPlanner(document: document).processed(project: document.project, from: 0, to: 1, includeAudio: true)
        XCTAssertLessThanOrEqual(processed.composition.tracks(withMediaType: .video).count, 3, "one decoder for the recording and two for all clips")
        for format in ["high", "medium"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let shots = try InsertFixture.shots(url)
            XCTAssertEqual(shots.count, 30 + 20 * 9, format)
            XCTAssertEqual(AVURLAsset(url: url).duration.seconds, 7, accuracy: 0.03, format)
            var wrong: [String] = []
            for (frame, shot) in shots.enumerated() {
                let clip = (frame - 30) / 9, inside = (frame - 30) % 9
                // Frames that fall on an edge between two of the clip's may be either.
                let expected: (Mark, ClosedRange<Int>) = frame < 30 ? (.recording, frame...frame)
                    : (marks[clip % 4], (inside * 25 - 1) / 30...(inside * 25 + 1) / 30)
                if shot.mark() != expected.0 || !expected.1.contains(shot.number()) {
                    wrong.append("\(frame): \(shot.mark()?.rawValue ?? "\(shot.color(0.04, 0.92))") \(shot.number()), not \(expected)")
                }
            }
            XCTAssertEqual(wrong.count, 0, "\(format): " + wrong.prefix(10).joined(separator: "; "))
            for clip in [0, 1, 10, 19] {
                let start = 1 + Double(clip) * 0.3
                let levels = try InsertFixture.tones([440, 3000, 5000], in: url, from: start + 0.08, to: start + 0.22)
                for (level, expected) in zip(levels, [0, clip % 2 == 0 ? 0.3 : 0, clip % 2 == 0 ? 0 : 0.3]) {
                    XCTAssertEqual(level, expected, accuracy: 0.08, "\(format) clip \(clip): \(levels)")
                }
            }
        }
    }

    /// Every bit of the recording may be cut away: what is left are the
    /// clips, and the file is as long as they are.
    func testAnEditOfNothingButInsertsExports() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 15, tone: 5000), in: document, at: 0.5)
        clip.transition = 0.2
        let card = InsertFixture.card(.red, at: 0, for: 0.5)
        card.transition = 0.2
        use([clip, card], in: document) { $0.cuts = [VideoCutSegment(startTime: 0, endTime: 1)] }
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: document.project), 1, accuracy: 0.001)
        for format in ["high", "medium", "gif"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let shots = try InsertFixture.shots(url)
            if format != "gif" { XCTAssertEqual(shots.count, 30, format) }
            XCTAssertEqual(shots.first?.mark(), .red, format)
            XCTAssertEqual(shots.last?.mark(), .blue, "\(format): it stays to the end")
            XCTAssertFalse(shots.contains { $0.mark() == .recording }, "\(format): nothing of the recording is left")
        }
    }

    /// The webcam waits with the recording and goes on with it.
    func testTheWebcamStaysInStepWithTheRecording() async throws {
        let screen = directory.appendingPathComponent("screen.mov"), webcam = directory.appendingPathComponent("webcam.mov")
        try await InsertFixture.write(.init(mark: .recording, frames: 60), to: screen)
        try await InsertFixture.write(.init(mark: .blue, frames: 60), to: webcam)
        let project = VideoProject(sourceDuration: 2, look: VideoLook())
        project.speeds = [VideoSpeedSegment(startTime: 1.4, endTime: 2, speedFactor: 2)]
        project.inserts = [InsertFixture.card(.red, at: 0, for: 0.5), InsertFixture.card(.red, at: 1, for: 0.7), InsertFixture.card(.red, at: 2, for: 0.5)]
        let built = try VideoCompositionBuilder.build(asset: AVURLAsset(url: screen), pieces: VideoRenderPlanner.pieces(project: project, from: 0, to: 2),
                                                      includeAudio: false, camera: AVURLAsset(url: webcam))
        XCTAssertEqual(built.duration, 3.4, accuracy: 0.001)
        let pictures = try InsertFixture.shots(of: built.videoTrack, in: built.composition)
        let faces = try InsertFixture.shots(of: try XCTUnwrap(built.cameraTrack), in: built.composition)
        func shown(_ shots: [Shot], at time: Double) throws -> Int { try XCTUnwrap(shots.last { $0.time <= time }).number() }
        for frame in 0..<102 {
            let time = (Double(frame) + 0.6) / 30, expected: Int
            switch frame {
            case ..<15: expected = 0
            case ..<45: expected = frame - 15
            case ..<66: expected = 30
            case ..<78: expected = frame - 36
            case ..<87: expected = 42 + (frame - 78) * 2 + 1
            default: expected = 59
            }
            XCTAssertEqual(try shown(pictures, at: time), expected, "recording at \(frame)")
            XCTAssertEqual(try shown(faces, at: time), expected, "webcam at \(frame)")
        }
    }

    // MARK: On the canvas

    private func solid(_ mark: Mark) -> VideoBackgroundStyle {
        var style = VideoBackgroundStyle()
        style.kind = .color
        style.color = VideoRGBA(Double(mark.rgb[0]) / 255, Double(mark.rgb[1]) / 255, Double(mark.rgb[2]) / 255)
        return style
    }

    /// Joined recordings of one size line up. A picture of another shape uses
    /// what room there is, and all of it shows.
    func testAFittedPictureIsShownWhole() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.padding = 0.1
        // A recording that runs off the bottom of its canvas. Layouts count
        // from the top, places on the canvas from the bottom.
        let low = VideoSceneLayout(contentSize: CGSize(width: 1600, height: 1000), crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                   canvasSize: CGSize(width: 1800, height: 1000), videoRect: CGRect(x: 100, y: 100, width: 1600, height: 1000),
                                   cornerRadius: 14, drawsBackground: true)
        func place(_ width: CGFloat, _ height: CGFloat, _ layout: VideoSceneLayout) -> CGRect {
            VideoInsertRenderer.fittedRect(for: CGSize(width: width, height: height), in: layout, frame: frame)
        }
        XCTAssertEqual(place(800, 500, low), CGRect(x: 100, y: -100, width: 1600, height: 1000), "where the recording is")
        XCTAssertEqual(place(500, 900, low), CGRect(x: 650, y: 0, width: 500, height: 900), "whole, on the edge")

        // On a wide canvas a portrait recording is a column in the middle. A
        // wide clip isn't squeezed into it.
        frame.aspect = .wide16x9
        let column = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 900, height: 1600),
                                                             crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame))
        let wide = place(1920, 1080, column), canvas = column.canvasSize
        XCTAssertEqual(wide.midX, canvas.width / 2, accuracy: 0.01)
        XCTAssertEqual(wide.minY, 90, accuracy: 0.5, "a tenth of the recording's 900")
        XCTAssertEqual(wide.height, canvas.height - 180, accuracy: 1)
        XCTAssertEqual(wide.width / wide.height, 16.0 / 9, accuracy: 0.001)
    }

    /// Space set side by side: a picture keeps clear of the sides that have
    /// some, and stops at the canvas where the recording runs off it.
    func testAFittedPictureKeepsThePaddingOfEachSide() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.aspect = .wide16x9
        frame.paddingSides = VideoFramePadding(top: 0.1, left: 0.3, bottom: 0.2, right: -0.2)
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 900, height: 1600),
                                                             crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame))
        // 1600 high and the space above and below it, 16:9 wide.
        XCTAssertEqual(layout.canvasSize, CGSize(width: 3324, height: 1870))
        let place = VideoInsertRenderer.fittedRect(for: CGSize(width: 1920, height: 1080), in: layout, frame: frame)
        XCTAssertEqual(place.minY, 180, accuracy: 1, "a fifth of the recording's 900 below")
        XCTAssertEqual(place.maxY, 1780, accuracy: 1, "a tenth above")
        XCTAssertEqual(place.midX, (270 + 3324) / 2, accuracy: 1, "between the space on the left and the canvas's edge")
        XCTAssertEqual(place.width / place.height, 16.0 / 9, accuracy: 0.001)
    }

    /// The fade belongs to the finished video: it comes up on the intro and
    /// goes down on the outro, in the preview as in the file.
    func testTheFadeOfTheWholeEditCoversIntroAndOutro() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        use([InsertFixture.card(.red, at: 0.5, for: 1), InsertFixture.card(.yellow, at: 1.5, for: 1)], in: document) {
            $0.trimStart = 0.5; $0.trimEnd = 1.5; $0.fadeIn = 0.5; $0.fadeOut = 0.5
        }
        // Nil while a colour is on its way.
        let expected: [(time: Double, mark: Mark?)] = [(0, .black), (0.25, nil), (0.6, .red), (1.5, .recording),
                                                       (2.4, .yellow), (2.75, nil), (89.0 / 30, .black)]
        let movie = try InsertFixture.shots(try await InsertFixture.export(document, "medium", to: directory))
        XCTAssertEqual(movie.count, 90)
        // The preview also holds the half second that was trimmed away on either side.
        let shown = try preview(document, at: expected.map { $0.time + 0.5 } + [0.2, 3.8])
        for (index, (time, mark)) in expected.enumerated() {
            for (name, shot) in [("file", movie[Int((time * 30).rounded())]), ("preview", shown[index])] {
                XCTAssertEqual(shot.mark(), mark, "\(name) at \(time): \(shot.color(0.04, 0.92))")
            }
        }
        for shot in shown.suffix(2) { XCTAssertEqual(shot.mark(), .recording, "what was trimmed away isn't faded") }
    }

    /// A fitted insert sits where the recording sits, with its corners and
    /// shadow; a filled one leaves nothing of the background.
    func testAFittedInsertGetsTheProjectsFrame() async throws {
        let size = CGSize(width: 640, height: 360)
        let document = try await InsertFixture.document(in: directory, frames: 30, size: size)
        defer { document.saveNow(synchronously: true) }
        let same = try InsertFixture.still(.magenta, in: document, at: 0.2, for: 0.2, size: CGSize(width: 1280, height: 720))
        let tall = try InsertFixture.still(.red, in: document, at: 0.4, for: 0.2, size: CGSize(width: 300, height: 600))
        let filled = try InsertFixture.still(.red, in: document, at: 0.6, for: 0.2, size: CGSize(width: 300, height: 600))
        filled.fit = .fill
        use([same, tall, filled], in: document) { project in
            project.look.frame.enabled = true
            project.look.frame.background = self.solid(.yellow)
            project.look.frame.padding = 0.2
            project.look.frame.cornerRadius = 64
            project.look.frame.shadow = 0.6
            project.look.frame.border = true
        }
        let shots = try preview(document, at: [0.1, 0.3, 0.7, 1.1])
        let (recording, wide, portrait, cover) = (shots[0], shots[1], shots[2], shots[3])
        XCTAssertEqual([wide.width, wide.height], [784, 504], "20 % of the short side around it")
        // Everything that isn't the picture itself is the same, corners and
        // shadow included.
        func isGround(_ shot: Shot, _ mark: Mark, _ x: Int, _ y: Int) -> Bool {
            let i = (y * shot.width + x) * 4
            let c = (0..<3).map { Int(shot.bytes[i + $0]) }
            // The background's yellow, or darker in the shadow; black and
            // white blocks and the mark's colour are the picture.
            return c[0] > 60 && abs(c[0] - c[1]) < 24 && c[2] < c[0] - 40
        }
        var different = 0, ground = 0
        for y in stride(from: 0, to: 504, by: 1) {
            for x in stride(from: 0, to: 784, by: 1) {
                let a = isGround(recording, .recording, x, y), b = isGround(wide, .magenta, x, y)
                if a { ground += 1 }
                if a != b { different += 1 }
            }
        }
        XCTAssertGreaterThan(ground, 100_000)
        XCTAssertLessThan(different, 400, "the edge of one pixel all around is \(2 * (640 + 360)) pixels")
        for (x, y) in [(0.5, 0.95), (0.5, 0.05), (0.05, 0.5), (0.5, 0.87)] as [(CGFloat, CGFloat)] {
            for channel in 0..<3 { XCTAssertEqual(wide.color(x, y)[channel], recording.color(x, y)[channel], accuracy: 6, "shadow at \(x), \(y)") }
        }
        // The light edge: one pixel wide here, on black as on the recording's black.
        let edge = { (shot: Shot) in shot.color(660.0 / 784, 72.5 / 504) }
        for channel in 0..<3 { XCTAssertEqual(edge(wide)[channel], edge(recording)[channel], accuracy: 16, "border: \(edge(wide)), not \(edge(recording))") }
        XCTAssertLessThan(wide.color(0.5, 0.875)[0], wide.color(0.02, 0.02)[0] - 20, "a shadow under it")
        // As tall as the recording and in the middle.
        XCTAssertEqual(portrait.mark(in: CGRect(x: (392.0 - 90) / 784, y: 72.0 / 504, width: 180.0 / 784, height: 360.0 / 504)), .red)
        XCTAssertEqual(Mark(portrait.color(0.5, 0.80)), .red)
        for x in [0.2, 0.8] { XCTAssertTrue(isGround(portrait, .red, Int(x * 784), 252)) }
        XCTAssertTrue(isGround(portrait, .red, 392, 40))
        XCTAssertTrue(isGround(portrait, .red, (392 - 89), 73), "a rounded corner")
        // Fill: the picture is everywhere, also where the frame's edge was.
        for y in [1, 100, 252, 400, 502] {
            for x in [1, 40, 392, 740, 782] { XCTAssertFalse(isGround(cover, .red, x, y), "\(x), \(y): \(cover.color(CGFloat(x) / 784, CGFloat(y) / 504))") }
        }
    }

    /// The background may be a picture one can see through. Beside a narrow
    /// insert the recording goes with the dissolve; it doesn't stay as it was
    /// until the insert is all there, to vanish at once.
    func testTheRecordingDissolvesAwayOverASeeThroughBackground() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        let tall = try InsertFixture.still(.red, in: document, at: 1, for: 1, size: CGSize(width: 90, height: 180))
        tall.transition = 0.4
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 18))
        try CIContext().writePNGRepresentation(of: clear, to: try XCTUnwrap(document.projectMediaURL("clear.png")),
                                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        use([tall], in: document) { project in
            project.look.frame.enabled = true
            project.look.frame.background.kind = .image
            project.look.frame.background.imageName = "clear.png"
        }
        // A place on the recording, left of the insert.
        let greens = try preview(document, at: [0.5, 1.2, 1.5]).map { $0.color(0.2, 0.7)[1] }
        XCTAssertEqual(greens[0], 170, accuracy: 12, "\(greens)")
        XCTAssertTrue((60...140).contains(greens[1]), "about half of it halfway: \(greens)")
        XCTAssertLessThan(greens[2], 12, "nothing of it once the insert is there: \(greens)")
    }

    /// Everything that belongs to the recording waits while an insert plays.
    func testNothingOfTheRecordingShowsOverAnInsert() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let logo = document.projectMediaURL("overlay.png")!
        try FileManager.default.createDirectory(at: logo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try InsertFixture.picture(.yellow, to: logo)
        let title = InsertFixture.card(.gray, at: 0.5, for: 0.5)
        use([title], in: document) { project in
            project.texts = [VideoTextSegment(startTime: 0, endTime: 1, rect: CGRect(x: 0, y: 0, width: 1, height: 0.4), text: "TEXT", fadeIn: 0, fadeOut: 0)]
            project.overlays = [VideoOverlaySegment(kind: .image, fileName: "overlay.png", displayName: "Logo", startTime: 0, duration: 3, mediaDuration: 0,
                                                    mediaSize: CGSize(width: 320, height: 180), rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), fadeIn: 0, fadeOut: 0)]
            project.captions = [VideoCaptionSegment(startTime: 0, endTime: 1, text: "A caption")]
            project.zooms = [VideoZoomSegment(startTime: 0, endTime: 1)]
        }
        let shots = try InsertFixture.shots(try await InsertFixture.export(document, "high", to: directory))
        XCTAssertEqual(shots.count, 45)
        for frame in [15, 22, 29] {
            let shot = shots[frame]
            var worst = 0
            for i in stride(from: 0, to: shot.bytes.count, by: 4) { for c in 0..<3 { worst = max(worst, abs(Int(shot.bytes[i + c]) - 90)) } }
            XCTAssertLessThan(worst, 8, "only the card is there at \(frame)")
        }
        for frame in [14, 30] { XCTAssertTrue(shots[frame].bytes.contains { $0 > 200 }, "and the text again at \(frame)") }
    }

    // MARK: Cards

    /// Rows and columns of a picture that differ from its top left pixel.
    private func ink(_ shot: Shot) -> CGRect {
        let ground = shot.color(0, 0)
        var box = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1)
        for y in 0..<shot.height {
            for x in 0..<shot.width where (0..<3).contains(where: { abs(Int(shot.bytes[(y * shot.width + x) * 4 + $0]) - ground[$0]) > 30 }) {
                box = (min(box.minX, x), min(box.minY, y), max(box.maxX, x), max(box.maxY, y))
            }
        }
        guard box.maxX >= 0 else { return .zero }
        return CGRect(x: box.minX, y: box.minY, width: box.maxX - box.minX + 1, height: box.maxY - box.minY + 1)
    }

    func testACardsTextFitsAndIsCentred() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30, size: CGSize(width: 960, height: 540))
        defer { document.saveNow(synchronously: true) }
        let titles = ["Setup",
                      "How we moved a thousand customers to the new billing system without anybody noticing",
                      "Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft",
                      String(repeating: "Word after word after word. ", count: 40),
                      "One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight\nNine"]
        let cards = titles.enumerated().map { index, title -> VideoInsertSegment in
            let card = InsertFixture.card(.gray, title: title, at: 0, for: 0.2)
            if index != 2 { card.card.subtitle = "A line that says what it is about" }
            return card
        }
        use(cards, in: document)
        let shots = try preview(document, at: titles.indices.map { Double($0) * 0.2 + 0.1 })
        for (title, shot) in zip(titles, shots) {
            let text = ink(shot)
            XCTAssertGreaterThan(text.width, 100, title)
            // 82 % of the canvas is for text; accents and commas may reach a little past a line.
            XCTAssertGreaterThanOrEqual(text.minX, 960 * 0.09 - 6, title)
            XCTAssertLessThanOrEqual(text.maxX, 960 * 0.91 + 6, title)
            XCTAssertGreaterThanOrEqual(text.minY, 540 * 0.09 - 6, title)
            XCTAssertLessThanOrEqual(text.maxY, 540 * 0.91 + 6, title)
            XCTAssertEqual(text.midX, 480, accuracy: 8, title)
            XCTAssertEqual(text.midY, 270, accuracy: 24, title)
        }
        // A short title is as large as titles are, not as large as fits.
        XCTAssertLessThan(ink(shots[0]).height, 540 * 0.3)
        XCTAssertGreaterThan(ink(shots[1]).height, ink(shots[0]).height, "a long one wraps")
    }

    /// Text is drawn for the size it is exported at, not scaled up to it.
    func testACardIsAsSharpInALargeVideo() throws {
        func edges(_ width: Int, _ height: Int) throws -> Double {
            let image = try XCTUnwrap(VideoInsertCardText.image(.init(title: "HILT", subtitle: "", color: .white, width: width, height: height)))
            let shot = try Shot(try XCTUnwrap(CIContext().createCGImage(image, from: image.extent)), at: 0)
            // Along one row through the letters: how many pixels an edge
            // between text and ground takes.
            let y = shot.height / 2 - shot.height / 10
            let row = (0..<shot.width).map { Int(shot.bytes[(y * shot.width + $0) * 4 + 3]) }
            let between = row.filter { $0 > 12 && $0 < 243 }.count
            let crossings = zip(row, row.dropFirst()).filter { ($0 > 127) != ($1 > 127) }.count
            XCTAssertGreaterThanOrEqual(crossings, 8, "\(width)")
            return Double(between) / Double(crossings)
        }
        for (width, height) in [(960, 540), (1920, 1080), (3840, 2160)] { XCTAssertLessThan(try edges(width, height), 1.6, "\(width)") }
    }
}
