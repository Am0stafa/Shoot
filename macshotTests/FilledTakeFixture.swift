import AVFoundation
import XCTest

/// A take with a pointer, whose pixels say where on the recording they are:
/// red grows to the right and green to the bottom. So a frame of a video, of
/// whatever size, tells which part of the recording it shows.
@MainActor
struct FilledTakeFixture {
    static let size = CGSize(width: 640, height: 360)

    /// The pointer is at a place from `time` on, normalized. It takes a
    /// quarter of a second to get there.
    struct Stop {
        var time: Double
        var x: Double
        var y = 0.5
        /// A tenth of a second after it got there.
        var clicks = false
        var clickTime: Double { time + 0.1 }
    }

    let document: VideoEditorDocument
    private let columns: [Double], rows: [Double]

    /// - Parameter pointerRate: Positions of the pointer a second.
    static func make(in directory: URL, seconds: Int = 8, stops: [Stop], hasWebcam: Bool = false,
                     pointerRate: Int = 60) async throws -> FilledTakeFixture {
        let library = directory.appendingPathComponent("Recordings"), take = library.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
        let map = try map()
        let recorded = try await ExportFixture.movie(in: directory, size: size, frames: seconds * 30) { _, context in
            context.draw(map, in: CGRect(origin: .zero, size: size))
        }
        let movie = take.appendingPathComponent("Recording.mp4")
        try FileManager.default.moveItem(at: recorded, to: movie)
        try writePointer(stops, seconds: seconds, rate: pointerRate, to: take.appendingPathComponent(CursorTelemetry.filename))
        if hasWebcam {
            try await InsertFixture.write(.init(mark: .blue, size: CGSize(width: 160, height: 90), frames: seconds * 30),
                                          to: take.appendingPathComponent(VideoCameraRecorder.filename))
        }
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library,
            cleanupQueue: DispatchQueue(label: "macshot.tests.filled-take"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
        XCTAssertTrue(document.hasPointerData)
        // Whatever look this Mac remembers. Nothing lies on the picture, and
        // nothing is blurred, unless a test asks for it.
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.cursor.show = false
            project.look.cursor.smoothing = 0
            project.look.cursor.motionBlur = 0
            project.look.camera.show = false
            project.look.zoom.motionBlur = 0
        }
        // How the colors come out of this file, on this Mac.
        let whole = try await picture(of: document, at: 0)
        XCTAssertEqual([whole.width, whole.height], [Int(size.width), Int(size.height)])
        func smooth(_ count: Int, _ value: (Int) -> Double) -> [Double] {
            let values = (0..<count).map(value)
            return values.indices.map { i in
                let part = values[max(0, i - 4)...min(count - 1, i + 4)]
                return part.reduce(0, +) / Double(part.count)
            }
        }
        return FilledTakeFixture(
            document: document,
            columns: smooth(whole.width) { x in Double(stride(from: 4, to: whole.height, by: 8).reduce(0) { $0 + whole[x, $1][0] }) / Double(whole.height / 8) },
            rows: smooth(whole.height) { y in Double(stride(from: 4, to: whole.width, by: 8).reduce(0) { $0 + whole[$1, y][1] }) / Double(whole.width / 8) })
    }

    /// Fills a canvas of another shape.
    func fill(_ aspect: VideoAspectRatio = .vertical9x16, follows: Bool = true) {
        document.edit([.render, .segments]) { project in
            project.look.frame.aspect = aspect
            project.look.frame.fillsCanvas = true
            project.look.frame.followsPointer = follows
        }
    }

    // MARK: Pictures

    /// The frame an export shows at a time of the edited video.
    func picture(at time: Double, settings: VideoExportSettings = VideoExportSettings()) async throws -> RenderedFrame {
        try await Self.picture(of: document, at: time, settings: settings)
    }

    /// The same frame in a file of the size that `settings` ask for, before anything
    /// compresses it. `picture` always has the canvas's own pixels.
    func frame(ofFileWith settings: VideoExportSettings, at time: Double) throws -> RenderedFrame {
        let exporter = VideoEditorExporter(document: document)
        let prepared = try exporter.prepare(exporter.options(for: settings), includeAudio: false, frameDuration: document.frameDuration)
        let generator = AVAssetImageGenerator(asset: prepared.processed.composition)
        generator.videoComposition = prepared.composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return RenderedFrame(try generator.copyCGImage(at: CMTime(value: CMTimeValue((time * 30).rounded()), timescale: 30), actualTime: nil))
    }

    private static func picture(of document: VideoEditorDocument, at time: Double,
                                settings: VideoExportSettings = VideoExportSettings()) async throws -> RenderedFrame {
        let end = VideoRenderPlanner.outputDuration(project: document.project)
        return RenderedFrame(try await VideoFrameGrab.image(
            try VideoEditorExporter(document: document).frameRequest(at: time + 0.001, trim: 0...end, settings: settings)))
    }

    /// The place on the recording, in its pixels, that shows around a place of
    /// the picture, both from the top left; the latter as a share of it.
    func place(in picture: RenderedFrame, _ x: Double, _ y: Double) -> CGPoint {
        let reach = max(2, min(picture.width, picture.height) / 40)
        let px = min(max(Int(x * Double(picture.width)), reach), picture.width - 1 - reach)
        let py = min(max(Int(y * Double(picture.height)), reach), picture.height - 1 - reach)
        var red = 0, green = 0
        for dy in -reach...reach {
            for dx in -reach...reach {
                let color = picture[px + dx, py + dy]
                red += color[0]; green += color[1]
            }
        }
        let count = Double((2 * reach + 1) * (2 * reach + 1))
        func position(_ value: Double, in values: [Double]) -> CGFloat {
            guard let next = values.firstIndex(where: { $0 >= value }), next > 0 else { return value <= values[0] ? 0 : CGFloat(values.count) }
            let step = values[next] - values[next - 1]
            return CGFloat(next - 1) + CGFloat(step > 0 ? (value - values[next - 1]) / step : 0) + 0.5
        }
        // The middle of the pixels that were read, whatever `x` and `y` were
        // rounded to.
        let scaleX = CGFloat(x * Double(picture.width)) - CGFloat(px) - 0.5, scaleY = CGFloat(y * Double(picture.height)) - CGFloat(py) - 0.5
        let perPixel = Self.size.height / CGFloat(picture.height)
        return CGPoint(x: position(Double(red) / count, in: columns) + scaleX * perPixel,
                       y: position(Double(green) / count, in: rows) + scaleY * perPixel)
    }

    /// The smallest rectangle around all pixels of a color, from the top left.
    static func box(in picture: RenderedFrame, of isColor: ([Int]) -> Bool) -> CGRect? {
        var left = Int.max, top = Int.max, right = -1, bottom = -1
        for y in 0..<picture.height {
            for x in 0..<picture.width where isColor(picture[x, y]) {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// The smallest rectangle around everything that differs between two pictures.
    static func difference(_ a: RenderedFrame, _ b: RenderedFrame, over limit: Int = 24) -> CGRect? {
        var left = Int.max, top = Int.max, right = -1, bottom = -1
        for y in 0..<a.height {
            for x in 0..<a.width where zip(a[x, y], b[x, y]).contains(where: { abs($0 - $1) > limit }) {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    // MARK: Its files

    private static func map() throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        var bytes = [UInt8](repeating: 60, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                bytes[(y * width + x) * 4] = UInt8(30 + x * 195 / width)
                bytes[(y * width + x) * 4 + 1] = UInt8(30 + y * 195 / height)
                bytes[(y * width + x) * 4 + 3] = 255
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                     space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private static func writePointer(_ stops: [Stop], seconds: Int, rate: Int, to url: URL) throws {
        let writer = try CursorTelemetryWriter(url: url, header: .init(sourcePointSize: size, pixelSize: size, frameRate: 30,
                                                                       cursorHiddenInVideo: true, overlaysInTelemetry: true))
        writer.append(.start(time: 0))
        let step = 1 / Double(rate)
        for tick in 0...(seconds * rate) {
            let time = Double(tick) * step
            let next = stops.firstIndex { $0.time > time }, from = stops[max(0, (next ?? stops.count) - 1)], to = stops[next ?? stops.count - 1]
            let way = next == nil ? 0 : max(0, 1 - (to.time - time) / 0.25)
            let x = Float(from.x + (to.x - from.x) * way), y = Float(from.y + (to.y - from.y) * way)
            writer.append(.move(time: time, x: x, y: y))
            for stop in stops where stop.clicks {
                if (time..<(time + step)).contains(stop.clickTime) {
                    writer.append(.button(time: stop.clickTime, button: .left, down: true, x: Float(stop.x), y: Float(stop.y)))
                } else if (time..<(time + step)).contains(stop.clickTime + 0.1) {
                    writer.append(.button(time: stop.clickTime + 0.1, button: .left, down: false, x: Float(stop.x), y: Float(stop.y)))
                }
            }
        }
        writer.close()
    }
}
