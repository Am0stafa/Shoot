import AVFoundation
import XCTest

/// What a drawing covers can't be seen anywhere in a finished video: its frames
/// are, pixel for pixel, those of a recording in which it never was.
@MainActor
final class VideoDrawingSecrecyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let size = CGSize(width: 640, height: 400), frames = 90
    /// The page stands still. Only the camera moves.
    private static let view = SecretPage.View(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: 160)
    private let page = SecretPage()
    private var secret: CGRect { page.place(Self.view) }

    /// The secret comes up after 0.4 seconds.
    private func documents(webcam: Bool = false) async throws -> [VideoEditorDocument] {
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: Self.frames, webcam: webcam) { [page] context, frame, showing in
            page.draw(Self.view, showing: showing && frame >= 12, in: context)
        }
        return [pair.secret, pair.clean]
    }

    /// A box over `place` with some room around it, as somebody would draw it.
    private func cover(_ place: CGRect, from start: Double = 0.3, to end: Double = 3, tool: AnnotationTool = .filledRectangle) throws -> VideoAnnotationSegment {
        try .covering([(place.insetBy(dx: -8, dy: -8), tool)], canvasSize: Self.size, from: start, to: end)
    }

    private static let canvases: [(name: String, frame: (inout VideoFrameStyle) -> Void)] = [
        ("the recording alone", { $0.enabled = false }),
        ("in a frame", { $0.enabled = true; $0.padding = 0.08; $0.cornerRadius = 18 }),
        ("filling a square", { $0.aspect = .square; $0.fillsCanvas = true }),
    ]

    /// - Parameter times: When nothing may be seen, on the finished video's clock.
    private func check(_ name: String, _ documents: [VideoEditorDocument], _ cover: VideoAnnotationSegment, during times: ClosedRange<Double> = 0...10,
                       line: UInt = #line, edit: (VideoProject) -> Void) throws {
        for document in documents {
            document.edit([.timing, .segments, .render]) { project in
                (project.zooms, project.cuts, project.cameraLayouts, project.annotations) = ([], [], [], [])
                project.look = VideoLook()
                edit(project)
            }
        }
        func differences() throws -> [TwinFixture.Difference] {
            try TwinFixture.differences(documents[0], documents[1], line: line).all.filter { times.contains($0.time) }
        }
        XCTAssertGreaterThan(try differences().count, 20, "\(name): it shows without the cover", line: line)
        for document in documents { document.edit([.segments, .render]) { $0.annotations = [cover] } }
        var covered = try differences()
        // See `TwinFixture.differences`: other frames of these films do differ.
        if !covered.isEmpty, covered.allSatisfy({ $0.most <= 1 }) { covered = try differences() }
        XCTAssertTrue(covered.isEmpty, "\(name): \(covered.count) frames show some of it: \(covered.prefix(4))", line: line)
    }

    // MARK: The camera's motion blur

    /// Moves as fast as Snappy ones, with all the motion blur there is.
    private static func zooms(_ project: VideoProject) {
        project.look.zoom.transition = .snappy
        project.look.zoom.motionBlur = 1
        project.zooms = [VideoZoomSegment(startTime: 0.5, endTime: 1.4, zoomLevel: 2.4, center: CGPoint(x: 0.75, y: 0.3), fadeIn: 0.3, fadeOut: 0.3),
                         VideoZoomSegment(startTime: 1.5, endTime: 2.7, zoomLevel: 1.8, center: CGPoint(x: 0.2, y: 0.7), fadeIn: 0.3, fadeOut: 0.3)]
    }

    func testNothingSticksOutBesideACoverWhileTheCameraMoves() async throws {
        let documents = try await documents()
        for tool in [AnnotationTool.filledRectangle, .pixelate] {
            for (name, frame) in Self.canvases {
                try check("\(name), \(tool)", documents, cover(secret, tool: tool)) { project in
                    frame(&project.look.frame)
                    Self.zooms(project)
                }
            }
        }
    }

    func testNothingSticksOutBesideACoverWhileTheRecordingMakesRoom() async throws {
        let documents = try await documents(webcam: true)
        for (name, frame) in Self.canvases {
            try check(name, documents, cover(secret)) { project in
                frame(&project.look.frame)
                Self.zooms(project)
                project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.6, endTime: 1.3, layout: .sideBySide, transition: 0.3),
                                         VideoCameraLayoutSegment(startTime: 1.8, endTime: 2.6, layout: .fullScreen, transition: 0.3)]
            }
        }
    }

    // MARK: Where the webcam fills the picture

    /// What is under the cover comes back from behind the webcam, and then moves.
    func testACoverThatStartsOnTheWebcamStaysOnWhatItHides() async throws {
        let documents = try await documents(webcam: true)
        func layout(_ start: Double, _ transition: Double) -> VideoCameraLayoutSegment {
            VideoCameraLayoutSegment(startTime: start, endTime: 1, layout: .fullScreen, transition: transition)
        }
        let situations: [(String, VideoAnnotationSegment, VideoCameraLayoutSegment, [VideoCutSegment])] = [
            ("its start was pulled into the layout", try cover(secret, from: 0.6), layout(0, 0.3), []),
            ("the layout was added over its start", try cover(secret), layout(0.25, 0.1), []),
            ("what was between them is cut", try cover(secret), layout(0.6, 0.1), [VideoCutSegment(startTime: 0.3, endTime: 0.6)]),
        ]
        for (name, frame) in Self.canvases {
            for (situation, cover, layout, cuts) in situations {
                try check("\(name), \(situation)", documents, cover) { project in
                    frame(&project.look.frame)
                    project.look.zoom.motionBlur = 0
                    project.cuts = cuts
                    project.zooms = [VideoZoomSegment(startTime: 1.2, endTime: 2, zoomLevel: 2, center: CGPoint(x: 0.2, y: 0.4), fadeIn: 0.3, fadeOut: 0.3)]
                    project.cameraLayouts = [layout, VideoCameraLayoutSegment(startTime: 2.1, endTime: 2.8, layout: .sideBySide, transition: 0.25)]
                }
            }
        }
    }

    /// Somebody may have covered something that the webcam shows: a badge, a
    /// screen behind them. It is hidden on the webcam's way in and out too.
    func testWhatTheWebcamShowsIsHiddenAsLongAsItFillsThePicture() async throws {
        let badge = CGRect(x: 120, y: 84, width: 60, height: 14)
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: 75, webcam: true, drawWebcam: { context, _, showing in
            context.setFillColor(CGColor(srgbRed: 0.3, green: 0.5, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
            guard showing else { return }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            for x in stride(from: badge.minX, to: badge.maxX, by: 6) { context.fill(CGRect(x: x, y: 200 - badge.maxY, width: 3, height: badge.height)) }
        }) { [page] context, _, _ in page.draw(Self.view, showing: false, in: context) }
        let documents = [pair.secret, pair.clean]
        for mirrored in [false, true] {
            // The webcam's picture is as wide as the canvas.
            let left = mirrored ? 320 - badge.maxX : badge.minX
            let cover = try cover(CGRect(x: left * 2, y: badge.minY * 2, width: badge.width * 2, height: badge.height * 2), from: 0.5, to: 2)
            for (name, show, zoom) in [("a bubble", true, 1.0), ("a bubble framed closer", true, 1.8), ("no bubble", false, 1)] {
                // The bubble shows it before and afterwards.
                try check("\(name), mirrored: \(mirrored)", documents, cover, during: show ? 0.501...1.999 : 0...10) { project in
                    project.look.camera.show = show
                    project.look.camera.mirror = mirrored
                    project.look.camera.shape = .roundedRect
                    project.look.camera.size = 0.5
                    project.look.camera.zoom = zoom
                    project.look.camera.focus = CGPoint(x: 0.45, y: 0.4)
                    project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 2, layout: .fullScreen, transition: 0.5)]
                }
            }
        }
    }

    /// A text or picture that starts on the webcam keeps its place when the
    /// webcam has left, and what was drawn over it stays on it.
    func testWhatWasCoveredOnTheWebcamStaysCovered() async throws {
        let place = CGRect(x: 0.55, y: 0.2, width: 0.3, height: 0.12)
        let covered = CGRect(x: place.minX * Self.size.width, y: place.minY * Self.size.height, width: place.width * Self.size.width, height: place.height * Self.size.height)
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: Self.frames, webcam: true) { [page] context, _, _ in
            page.draw(Self.view, showing: false, in: context)
        }
        for (document, words) in zip([pair.secret, pair.clean], ["4821 7730", "nothing"]) {
            document.edit([.segments, .render]) {
                $0.texts = [VideoTextSegment(startTime: 0.6, endTime: 3, rect: place, text: words, fadeIn: 0.2, fadeOut: 0.2)]
            }
        }
        for (name, frame) in Self.canvases {
            try check(name, [pair.secret, pair.clean], cover(covered, from: 0.6)) { project in
                frame(&project.look.frame)
                project.zooms = [VideoZoomSegment(startTime: 1.2, endTime: 2, zoomLevel: 2, center: CGPoint(x: 0.2, y: 0.4), fadeIn: 0.3, fadeOut: 0.3)]
                project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.3, endTime: 1, layout: .fullScreen, transition: 0.2),
                                         VideoCameraLayoutSegment(startTime: 2.1, endTime: 2.8, layout: .sideBySide, transition: 0.25)]
            }
        }
    }

    /// Once the webcam is its bubble again, the speaker has no box on them.
    func testACoverIsNotOnTheWebcamAfterwards() async throws {
        let document = try await documents(webcam: true)[0]
        func picture(at time: Double) async throws -> CGImage {
            try await VideoFrameGrab.image(VideoEditorExporter(document: document).frameRequest(at: time, trim: 0...3, settings: VideoExportSettings()))
        }
        document.edit([.segments, .render]) {
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.25, endTime: 1, layout: .fullScreen, transition: 0.1)]
        }
        let times = [0.7, 1.05, 2]
        var open: [CGImage] = []
        for time in times { open.append(try await picture(at: time)) }
        let segment = try cover(secret)
        document.edit([.segments, .render]) { $0.annotations = [segment] }
        let area = secret.insetBy(dx: -8, dy: -8)
        for (time, before) in zip(times, open) {
            let after = try await picture(at: time)
            let changed = try XCTUnwrap(TwinFixture.difference(before, after), "there at \(time) s")
            XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(changed) && changed.insetBy(dx: -1, dy: -1).contains(area), "\(changed) instead of \(area) at \(time) s")
        }
    }

    // MARK: Loupes

    /// Its lens keeps the frame it was drawn on, with the secret on it.
    func testALoupeShowsNothingThatIsCoveredLater() async throws {
        let documents = try await documents(), area = secret.insetBy(dx: -8, dy: -8), size = Self.size
        var loupes: [VideoAnnotationSegment] = []
        for document in documents { loupes.append(try await .magnifying(secret, on: document, at: 1, from: 1, to: 2.4)) }
        func differences(_ edit: (VideoProject) -> Void) throws -> [TwinFixture.Difference] {
            for (document, loupe) in zip(documents, loupes) {
                document.edit([.segments, .render]) { project in
                    (project.annotations, project.censors) = ([loupe], [])
                    edit(project)
                }
            }
            return try TwinFixture.differences(documents[0], documents[1]).all
        }
        XCTAssertGreaterThan(try differences { _ in }.count, 20, "it shows")

        func censor(from start: Double) -> VideoCensorSegment {
            VideoCensorSegment(startTime: start, endTime: 3, rect: CGRect(x: area.minX / size.width, y: area.minY / size.height,
                                                                         width: area.width / size.width, height: area.height / size.height), style: .solid)
        }
        // Drawn half as large in another place, then put over it on the stage.
        let small = CGRect(x: 40, y: 300, width: area.width / 2, height: area.height / 2)
        let moved = try VideoAnnotationSegment.covering([(small, .filledRectangle)], canvasSize: size, from: 0, to: 3)
        moved.offset = CGPoint(x: (area.midX - small.midX) / size.width, y: (area.midY - small.midY) / size.height)
        (moved.scale, moved.rotation) = (2, .pi)
        let box = try cover(secret)
        let cases: [(name: String, from: Double, edit: (VideoProject) -> Void)] = [
            ("Studio's cover", 0, { $0.censors = [censor(from: 0)] }),
            ("one that begins while the lens is there", 1.49, { $0.censors = [censor(from: 1.5)] }),
            ("a box in a later drawing", 0, { $0.annotations.append(box) }),
            ("a box in an earlier drawing", 0, { $0.annotations.insert(box, at: 0) }),
            ("a box that was moved there", 0, { $0.annotations.append(moved) }),
        ]
        for (name, from, edit) in cases {
            var shown = try differences(edit).filter { $0.time > from }
            // See `TwinFixture.differences`: other frames of these films do differ.
            if !shown.isEmpty, shown.allSatisfy({ $0.most <= 1 }) { shown = try differences(edit).filter { $0.time > from } }
            XCTAssertTrue(shown.isEmpty, "\(name): \(shown.count) frames show some of it: \(shown.prefix(3))")
        }
    }
}
