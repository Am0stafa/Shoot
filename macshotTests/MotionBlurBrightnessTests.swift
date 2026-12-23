import XCTest

/// A frame with motion blur is the average of several pictures. Core Image can
/// weight something that all of them share once for each of them, and the frame
/// comes out at a fraction of its brightness, but only with some edits and only
/// while something moves. So finished frames of a real movie are compared with
/// the same frames without motion blur.
@MainActor
final class MotionBlurBrightnessTests: XCTestCase {
    private var directory: URL!
    private var take: FilledTakeFixture!
    private var document: VideoEditorDocument { take.document }
    /// A box and some pixelation: a layer of its own, and a picture of the whole frame.
    private var drawing: VideoAnnotationSegment!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        take = try await FilledTakeFixture.make(in: directory, seconds: 4,
                                                stops: [.init(time: 0, x: 0.2), .init(time: 2, x: 0.8, y: 0.6)], hasWebcam: true)
        let size = FilledTakeFixture.size
        let box = CGRect(x: size.width * 0.46, y: size.height * 0.46, width: size.width * 0.04, height: size.height * 0.08)
        drawing = try .covering([(box, .filledRectangle), (box.offsetBy(dx: box.width, dy: 0), .pixelate)], canvasSize: size, from: 0, to: 4)
    }

    override func tearDown() async throws {
        take?.document.saveNow(synchronously: true)
        take = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private static let canvases: [(name: String, frame: (inout VideoFrameStyle) -> Void)] = [
        ("the recording alone", { $0.enabled = false }),
        ("on a background", { $0.enabled = true }),
        ("on a background, up to its edges", { $0.enabled = true; $0.padding = 0; $0.cornerRadius = 0; $0.shadow = 0 }),
        ("a border and no corners", { $0.enabled = true; $0.cornerRadius = 0; $0.border = true }),
        ("fitted in a square", { $0.aspect = .square }),
        ("filling a square", { $0.aspect = .square; $0.fillsCanvas = true }),
    ]

    private enum Cover { case nothing, censor(VideoCensorSegment.Style), drawing }

    private static let covers: [(name: String, cover: Cover)] = [
        ("nothing covered", .nothing), ("a solid cover", .censor(.solid)), ("pixelated", .censor(.pixelate)), ("blurred", .censor(.blur)),
        ("covered in a drawing", .drawing),
    ]

    private func check(at time: Double, _ name: String, line: UInt = #line) async throws {
        document.edit([.render]) { $0.look.zoom.motionBlur = 0 }
        let sharp = try await take.picture(at: time)
        document.edit([.render]) { $0.look.zoom.motionBlur = 1 }
        let blurred = try await take.picture(at: time)
        XCTAssertGreaterThan(blurred.largestDifference(sharp), 0, "\(name): it doesn't move", line: line)
        // The colors change slowly over the recording. A third of the light is
        // about half of the value.
        for (x, y) in [(0.12, 0.5), (0.3, 0.3), (0.5, 0.2), (0.5, 0.8), (0.7, 0.7), (0.88, 0.5)] {
            let place = CGPoint(x: x * Double(sharp.width), y: y * Double(sharp.height))
            for (a, b) in zip(sharp[place], blurred[place]) {
                XCTAssertEqual(Double(b), Double(a), accuracy: 22, "\(name), at \(x), \(y): \(blurred[place]) instead of \(sharp[place])", line: line)
            }
        }
    }

    private func cover(_ cover: Cover, in project: VideoProject) {
        (project.censors, project.annotations) = ([], [])
        switch cover {
        case .nothing: break
        case .censor(let style):
            project.censors = [VideoCensorSegment(startTime: 0, endTime: 4, rect: CGRect(x: 0.46, y: 0.46, width: 0.08, height: 0.08), style: style, fadeIn: 0, fadeOut: 0)]
        case .drawing: project.annotations = [drawing]
        }
    }

    func testAZoomKeepsTheBrightness() async throws {
        for canvas in Self.canvases {
            for cover in Self.covers {
                document.edit([.render, .segments]) { project in
                    project.look.frame = VideoFrameStyle()
                    canvas.frame(&project.look.frame)
                    self.cover(cover.cover, in: project)
                    project.zooms = [VideoZoomSegment(startTime: 0.5, endTime: 3.5, zoomLevel: 1.5, center: CGPoint(x: 0.3, y: 0.4), fadeIn: 0.4, fadeOut: 0.4)]
                }
                try await check(at: 0.7, "\(canvas.name), \(cover.name)")
            }
        }
    }

    /// With a correction of the colors, and with the pointer over it.
    func testAZoomKeepsTheBrightnessUnderEverythingElse() async throws {
        for cover in Self.covers {
            document.edit([.render, .segments]) { project in
                project.look.cursor = VideoCursorStyle()
                project.look.cursor.appearance = .dot
                project.color = VideoColorAdjustment(brightness: 0.05, contrast: 0.1, saturation: 0.1)
                project.texts = [VideoTextSegment(startTime: 0, endTime: 4, rect: CGRect(x: 0.4, y: 0.46, width: 0.2, height: 0.08), text: "Title", fadeIn: 0, fadeOut: 0)]
                self.cover(cover.cover, in: project)
                project.zooms = [VideoZoomSegment(startTime: 0.5, endTime: 3.5, zoomLevel: 1.5, center: CGPoint(x: 0.3, y: 0.4), fadeIn: 0.4, fadeOut: 0.4)]
            }
            try await check(at: 0.7, cover.name)
        }
    }

    /// The recording glides to one side, and the webcam comes in beside it.
    func testAWebcamLayoutKeepsTheBrightness() async throws {
        for canvas in Self.canvases {
            for cover in Self.covers {
                document.edit([.render, .segments]) { project in
                    project.look.frame = VideoFrameStyle()
                    canvas.frame(&project.look.frame)
                    project.look.camera.show = true
                    self.cover(cover.cover, in: project)
                    project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 3.5, layout: .sideBySide, transition: 0.4)]
                }
                document.edit([.render]) { $0.look.zoom.motionBlur = 0 }
                let sharp = try await take.picture(at: 0.7)
                document.edit([.render]) { $0.look.zoom.motionBlur = 1 }
                let blurred = try await take.picture(at: 0.7)
                XCTAssertGreaterThan(blurred.largestDifference(sharp), 0, "it doesn't move")
                // Where everything is only decides which color shows, not how much light there is.
                func light(_ picture: RenderedFrame) -> Double {
                    var sum = 0
                    for y in stride(from: 0, to: picture.height, by: 4) { for x in stride(from: 0, to: picture.width, by: 4) { sum += picture[x, y].reduce(0, +) } }
                    return Double(sum) / Double((picture.height / 4) * (picture.width / 4) * 3)
                }
                XCTAssertEqual(light(blurred) / light(sharp), 1, accuracy: 0.05, "\(canvas.name), \(cover.name)")
            }
        }
    }
}
