import AVFoundation
import XCTest

/// A file with transparency is what an editing app lays over a picture of its
/// own. Laid over the edit's background it has to give the opaque export
/// again: none of the background may be in it, and nothing else may be gone.
@MainActor
final class VideoTransparentFileTests: XCTestCase {
    private var directory: URL!
    private static let background = VideoRGBA(0.2, 0.6, 0.9)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        VideoRenderPlanner.cameraSegmenter = {
            StubSegmenter(rule: { _, picture in StubSegmenter.mask(of: picture) { r, _, _ in r < 128 } })
        }
    }
    override func tearDown() async throws {
        VideoRenderPlanner.cameraSegmenter = { VisionPersonSegmenter() }
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Pictures

    /// Colors as they are stored: times their opacity, from the top left.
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

        func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 3]) }
        func color(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(bytes[(y * width + x) * 4 + $0]) } }
        var isClear: Bool { bytes.allSatisfy { $0 == 0 } }
        var isOpaque: Bool { stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 } }
    }

    /// The edit's frame at a time of the preview's clock.
    private func picture(_ document: VideoEditorDocument, at time: Double, transparent: Bool) async throws -> Picture {
        var settings = VideoExportSettings()
        settings.format = .prores4444
        settings.transparentBackground = transparent
        let trim = 0...VideoRenderPlanner.outputDuration(project: document.project)
        return try Picture(try await VideoFrameGrab.image(
            try VideoEditorExporter(document: document).frameRequest(at: time, trim: trim, settings: settings)))
    }

    private enum Blend {
        /// As the renderer blends everything it draws.
        case light
        /// As most editing apps do, and as a frame's shadow is drawn.
        case storedValues
    }

    /// How far `clear`, laid over `background`, is from `full` at most, in the
    /// pixels `matters` picks.
    private func difference(_ clear: Picture, over background: VideoRGBA, _ full: Picture, _ blend: Blend = .light,
                            where matters: (CGPoint) -> Bool = { _ in true }) -> (largest: Int, at: CGPoint) {
        guard clear.bytes.count == full.bytes.count else { return (255, .zero) }
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func stored(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        let below: [Double] = [Double(background.r), Double(background.g), Double(background.b)]
        var worst = (largest: 0, at: CGPoint.zero)
        for y in 0..<clear.height {
            for x in 0..<clear.width where matters(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                let alpha = Double(clear.alpha(x, y)) / 255, above = clear.color(x, y), expected = full.color(x, y)
                for c in 0..<3 {
                    let value = Double(above[c]) / 255
                    let mixed: Double
                    switch blend {
                    case .storedValues: mixed = value + below[c] * (1 - alpha)
                    case .light: mixed = alpha == 0 ? below[c] : stored(linear(min(1, value / alpha)) * alpha + linear(below[c]) * (1 - alpha))
                    }
                    let difference = abs(Int((mixed * 255).rounded()) - expected[c])
                    if difference > worst.largest { worst = (difference, CGPoint(x: x, y: y)) }
                }
            }
        }
        return worst
    }

    private func framed(_ project: VideoProject, shadow: Double) {
        project.look.frame.enabled = true
        project.look.frame.padding = 0.15
        project.look.frame.cornerRadius = 24
        project.look.frame.shadow = shadow
        project.look.frame.background.kind = .color
        project.look.frame.background.color = Self.background
    }

    // MARK: Webcam layouts

    /// Recording and webcam next to each other, each with its shadow, and on
    /// the way there.
    func testAMovedRecordingAndWebcamStandOnNothing() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        for shadow in [0.0, 0.7] {
            document.edit([.render, .segments]) { project in
                framed(project, shadow: shadow)
                project.look.camera.shadow = false
                project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.9, layout: .sideBySide, transition: 0.4)]
            }
            let layout = try XCTUnwrap(VideoRenderPlanner(document: document).layout(for: document.project))
            let tiles = CameraStage.tiles(layout: layout, leads: false, split: CGFloat(document.project.cameraLayouts[0].split))
            for time in [0.7, 1.3] {
                let clear = try await picture(document, at: time, transparent: true)
                let full = try await picture(document, at: time, transparent: false)
                XCTAssertTrue(full.isOpaque)
                XCTAssertGreaterThan(full.color(2, 2)[2], 150, "the background is there to be left out")
                guard shadow > 0 else {
                    XCTAssertEqual(clear.alpha(2, 2), 0)
                    let gap = difference(clear, over: Self.background, full)
                    XCTAssertLessThanOrEqual(gap.largest, 3, "\(time) s, at \(gap.at)")
                    continue
                }
                guard time == 1.3 else { continue }
                // Away from the smooth edges, which the renderer blends in
                // linear light, there are only shadows and full pictures. Where two
                // shadows meet, a dark color comes out up to 4 levels darker over
                // the background: sRGB isn't quite a power of light.
                func isEdge(_ p: CGPoint) -> Bool {
                    [tiles.recording, tiles.camera].contains { $0.insetBy(dx: -2, dy: -2).contains(p) && !$0.insetBy(dx: 8, dy: 8).contains(p) }
                }
                let gap = difference(clear, over: Self.background, full, .storedValues, where: { !isEdge($0) })
                XCTAssertLessThanOrEqual(gap.largest, 4, "\(time) s, at \(gap.at)")
                let between = CGPoint(x: (tiles.recording.maxX + tiles.camera.minX) / 2, y: tiles.recording.midY)
                let shade = clear.alpha(Int(between.x), Int(between.y))
                XCTAssertGreaterThan(shade, 40, "both cast a shadow there")
                XCTAssertLessThan(shade, 250)
                XCTAssertLessThanOrEqual(clear.color(Int(between.x), Int(between.y)).max() ?? 255, 2, "a shadow, not background")
            }
        }
    }

    /// Someone whose room was taken out has only the background behind them.
    func testAPersonWithoutARoomStandsOnNothing() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        document.edit([.render, .segments]) { project in
            framed(project, shadow: 0)
            project.look.camera.shadow = false
            project.look.camera.background = .remove
            project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.9, layout: .fullScreen, transition: 0.4)]
        }
        for time in [0.6, 0.7, 0.8, 1.3] {
            let clear = try await picture(document, at: time, transparent: true)
            let gap = difference(clear, over: Self.background, try await picture(document, at: time, transparent: false))
            XCTAssertLessThanOrEqual(gap.largest, 3, "\(time) s, at \(gap.at)")
        }
        // The room is the white bar on the left.
        let filled = try await picture(document, at: 1.3, transparent: true)
        XCTAssertEqual(filled.alpha(2, filled.height / 2), 0)
        XCTAssertEqual(filled.alpha(filled.width / 2, filled.height / 2), 255)
    }

    // MARK: Fades

    /// To nothing, and not to black, which would cover what it is laid over.
    func testAFadeGoesByOpacity() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        document.edit([.render]) { framed($0, shadow: 0) }
        var plain: [Double: Picture] = [:]
        let moments = [0.2, 1.0, 1.8]
        for time in moments { plain[time] = try await picture(document, at: time, transparent: true) }
        document.edit([.render, .timing]) { $0.fadeIn = 0.4; $0.fadeOut = 0.4 }
        for end in [0, 59.0 / 30] {
            let clear = try await picture(document, at: end, transparent: true)
            XCTAssertTrue(clear.isClear, "\(end) s")
            let full = try await picture(document, at: end, transparent: false)
            XCTAssertLessThanOrEqual(full.color(80, 40).max() ?? 255, 1, "black in any other file")
        }
        let x = 160, y = 160
        for (time, level) in [(0.2, 0.5), (1.0, 1), (1.8, (59.0 / 30 - 1.8) / 0.4)] {
            let clear = try await picture(document, at: time, transparent: true), before = try XCTUnwrap(plain[time])
            XCTAssertEqual(Double(clear.alpha(x, y)), 255 * level, accuracy: 1.5, "\(time) s")
            XCTAssertEqual(clear.alpha(2, 2), 0)
            for c in 0..<3 {
                XCTAssertEqual(Double(clear.color(x, y)[c]), Double(before.color(x, y)[c]) * level, accuracy: 2.5, "the picture's own color")
            }
        }
    }

    // MARK: Cards, pictures and clips

    func testInsertsKeepOnlyWhatIsTheirs() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        let tall = try InsertFixture.still(.magenta, in: document, at: 1, for: 1, size: CGSize(width: 90, height: 160))
        tall.transition = 0.4
        let card = InsertFixture.card(.blue, title: "Hello", at: 1, for: 1)
        card.transition = 0.4
        let plainCard = InsertFixture.card(.blue, title: "Hello", at: 1, for: 1)
        plainCard.transition = 0.4
        plainCard.card.usesProjectBackground = true
        plainCard.card.textColor = VideoRGBA(1, 1, 1)

        for shadow in [0.0, 0.7] {
            document.edit([.render, .segments, .timing]) { framed($0, shadow: shadow); $0.inserts = [tall] }
            for time in [1.2, 1.5, 1.8] {
                // The shadow is only like the frame's once it is all there.
                if shadow > 0, time != 1.5 { continue }
                let clear = try await picture(document, at: time, transparent: true)
                let full = try await picture(document, at: time, transparent: false)
                // The recording's height, in the middle, and its smooth edge.
                let height = Double(clear.height) / 1.3, width = height * 90 / 160
                let tallPicture = CGRect(x: (Double(clear.width) - width) / 2, y: (Double(clear.height) - height) / 2, width: width, height: height)
                    .insetBy(dx: -2, dy: -2)
                let gap = shadow > 0 ? difference(clear, over: Self.background, full, .storedValues, where: { !tallPicture.contains($0) })
                    : difference(clear, over: Self.background, full)
                XCTAssertLessThanOrEqual(gap.largest, 3, "the tall picture at \(time) s, at \(gap.at), shadow \(shadow)")
                if shadow == 0 { XCTAssertEqual(clear.alpha(4, clear.height / 2), 0) }
            }
        }

        document.edit([.render, .segments, .timing]) { framed($0, shadow: 0); $0.inserts = [plainCard] }
        for time in [1.2, 1.5] {
            let clear = try await picture(document, at: time, transparent: true)
            let gap = difference(clear, over: Self.background, try await picture(document, at: time, transparent: false))
            XCTAssertLessThanOrEqual(gap.largest, 3, "a title over the background at \(time) s, at \(gap.at)")
            XCTAssertEqual(clear.alpha(4, 4), 0)
        }
        let title = try await picture(document, at: 1.5, transparent: true)
        XCTAssertGreaterThan((0..<title.width).map { title.alpha($0, title.height / 2) }.max() ?? 0, 200, "the title itself is there")

        // A card's own color is part of the picture.
        document.edit([.render, .segments, .timing]) { $0.inserts = [card] }
        let colored = try await picture(document, at: 1.5, transparent: true)
        XCTAssertTrue(colored.isOpaque)
        XCTAssertEqual(InsertFixture.Mark(colored.color(6, 6)), .blue)
    }

    /// Black bars around a clip are the player's, not the edit's: without a
    /// frame they are clear too.
    func testTheRoomBesideAnUnframedPictureIsClear() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        let tall = try InsertFixture.still(.magenta, in: document, at: 1, for: 1, size: CGSize(width: 90, height: 160))
        document.edit([.render, .segments, .timing]) { $0.inserts = [tall] }
        let clear = try await picture(document, at: 1.5, transparent: true), full = try await picture(document, at: 1.5, transparent: false)
        XCTAssertEqual(clear.alpha(10, 100), 0)
        XCTAssertEqual(full.color(10, 100), [0, 0, 0])
        XCTAssertEqual(InsertFixture.Mark(clear.color(clear.width / 2, clear.height - 20)), .magenta)
        let gap = difference(clear, over: .black, full)
        XCTAssertLessThanOrEqual(gap.largest, 2, "at \(gap.at)")
    }
}
