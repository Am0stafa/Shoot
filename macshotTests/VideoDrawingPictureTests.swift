import AVFoundation
import XCTest

/// The picture a drawing is drawn on. A loupe or a blur keeps a piece of it for
/// the whole drawing, so it must not show what the video hides.
@MainActor
final class VideoDrawingPictureTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Mark = InsertFixture.Mark
    /// Places in the lower half of the picture, where the recording is one
    /// colour, as fractions from the top left.
    private let censored = CGRect(x: 0.05, y: 0.6, width: 0.1, height: 0.2), covered = CGRect(x: 0.25, y: 0.6, width: 0.1, height: 0.2)
    private let outlined = CGRect(x: 0.45, y: 0.6, width: 0.1, height: 0.2), titled = CGRect(x: 0.65, y: 0.55, width: 0.3, height: 0.4)

    private func box(_ place: CGRect, on canvas: CGSize, _ change: (Annotation) -> Void = { _ in }) -> Annotation {
        let result = Annotation(tool: .rectangle, startPoint: NSPoint(x: place.minX * canvas.width, y: (1 - place.maxY) * canvas.height),
                                endPoint: NSPoint(x: place.maxX * canvas.width, y: (1 - place.minY) * canvas.height), color: .black, strokeWidth: 8)
        change(result)
        return result
    }

    private func drawing(_ annotations: [Annotation], from start: Double, to end: Double, on canvas: CGSize) throws -> VideoAnnotationSegment {
        VideoAnnotationSegment(startTime: start, endTime: end, canvasSize: canvas, annotationData: try XCTUnwrap(VideoAnnotationSegment.data(for: annotations)))
    }

    private func mark(_ picture: CGImage, _ place: CGRect) throws -> Mark? { Mark(try InsertFixture.Shot(picture, at: 0).color(place.midX, place.midY)) }

    func testItHidesWhatTheVideoHidesAndNothingElse() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60), exporter = VideoEditorExporter(document: document)
        let canvas = VideoAnnotationSegment.canvasSize(forContent: document.contentSize)
        let censor = VideoCensorSegment(startTime: 0.5, endTime: 1.5, rect: censored, style: .solid, fadeIn: 0.5, fadeOut: 0.5)
        // Its lines are thick enough to be seen in the middle of the place.
        let earlier = try drawing([box(covered, on: canvas) { $0.rectFillStyle = .fill }, box(outlined, on: canvas) { $0.strokeWidth = 40 }],
                                  from: 0.5, to: 1.5, on: canvas)
        let title = VideoTextSegment(startTime: 0, endTime: 2)
        title.text = "Title"
        title.rect = titled
        document.edit([.segments, .render]) { project in
            project.censors = [censor]
            project.annotations = [earlier]
            project.texts = [title]
        }
        for (time, hidden) in [(0.4, false), (0.5, true), (1, true), (1.5, true), (1.6, false)] {
            let picture = try await exporter.recordingPicture(at: time)
            XCTAssertEqual(try mark(picture, censored), hidden ? .black : .recording, "Studio's censor at \(time) s, however far it has faded in")
            XCTAssertEqual(try mark(picture, covered), hidden ? .black : .recording, "another drawing's box at \(time) s")
            XCTAssertEqual(try mark(picture, outlined), .recording, "its other lines would be drawn on twice")
            let shot = try InsertFixture.Shot(picture, at: time)
            for x in stride(from: titled.minX, to: titled.maxX, by: 0.01) {
                XCTAssertEqual(Mark(shot.color(x, titled.midY)), .recording, "so would a text")
            }
        }
        // Opened again, a drawing has its own boxes on the canvas.
        let picture = try await exporter.recordingPicture(at: 0.5, reopening: earlier.id)
        XCTAssertEqual(try mark(picture, covered), .recording)
        XCTAssertEqual(try mark(picture, censored), .black)
    }

    /// Nothing the edit does to the picture moves what is drawn on, and it has
    /// the colors that the recording has in the video.
    func testItIsTheWholeRecordingAsTheVideoShowsIt() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        for brightness in [0, 0.4] {
            document.edit([.render, .segments, .timing]) { project in
                project.color = VideoColorAdjustment(brightness: brightness)
                project.look.frame.enabled = false
                project.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                (project.zooms, project.cuts, project.trimStart, project.fadeIn) = ([], [], 0, 0)
            }
            let shown = try XCTUnwrap(try InsertFixture.preview(document, at: [1]).first).color(0.5, 0.75)
            document.edit([.render, .segments, .timing]) { project in
                project.look.frame.enabled = true
                project.crop = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
                project.zooms = [VideoZoomSegment(startTime: 0, endTime: 2)]
                project.cuts = [VideoCutSegment(startTime: 0.2, endTime: 0.4)]
                project.trimStart = 0.5
                project.fadeIn = 1.5
            }
            let picture = try await VideoEditorExporter(document: document).recordingPicture(at: 1)
            XCTAssertEqual([picture.width, picture.height], [320, 180])
            let shot = try InsertFixture.Shot(picture, at: 1)
            XCTAssertEqual(shot.number(), 30)
            for (channel, value) in shot.color(0.5, 0.75).enumerated() {
                XCTAssertEqual(value, shown[channel], accuracy: 2, "brightness \(brightness), channel \(channel)")
            }
        }
    }

    /// Where the webcam fills the picture, a drawing lies on it, and so does what
    /// it hides. One from before hides a part of the recording.
    func testOnTheWebcamItHidesWhatIsHiddenThere() async throws {
        let take = try await CameraTakeFixture.make(in: directory), document = take.document
        defer { document.saveNow(synchronously: true) }
        let canvas = VideoAnnotationSegment.canvasSize(forContent: document.contentSize)
        let before = CGRect(x: 0.3, y: 0.3, width: 0.1, height: 0.2), there = CGRect(x: 0.6, y: 0.3, width: 0.1, height: 0.2)
        let drawings = try [drawing([box(before, on: canvas) { $0.rectFillStyle = .fill }], from: 0.2, to: 2, on: canvas),
                            drawing([box(there, on: canvas) { $0.rectFillStyle = .fill }], from: 0.6, to: 2, on: canvas)]
        document.edit([.render, .segments]) { project in
            project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.8, layout: .fullScreen, transition: 0.2)]
            project.annotations = drawings
        }
        let exporter = VideoEditorExporter(document: document)
        func color(_ picture: CGImage, _ place: CGRect) -> [Int] {
            RenderedFrame(picture)[Int(place.midX * CGFloat(picture.width)), Int(place.midY * CGFloat(picture.height))]
        }
        func red(_ picture: CGImage, _ place: CGRect) -> Int { color(picture, place)[0] }
        func green(_ picture: CGImage, _ place: CGRect) -> Int { color(picture, place)[1] }
        let picture = try await exporter.webcamPicture(at: 1)
        XCTAssertGreaterThan(green(picture, before), 60, "the webcam")
        XCTAssertLessThan(green(picture, there), 10, "hidden")
        let again = try await exporter.webcamPicture(at: 1, reopening: drawings[1].id)
        XCTAssertGreaterThan(green(again, there), 60)
        // Behind the webcam and after it, both hide a part of the recording.
        let after = try await exporter.recordingPicture(at: 1.9)
        for (place, name) in [(before, "before"), (there, "on the webcam")] {
            XCTAssertLessThan(red(after, place), 10, "what was hidden \(name)")
            XCTAssertGreaterThan(red(after, place.offsetBy(dx: 0, dy: 0.3)), 60, "the recording")
        }
    }

    // MARK: What is hidden later

    private static let points = CGSize(width: 320, height: 180)
    /// What a loupe magnifies, and its lens, in canvas points.
    private static let spot = NSRect(x: 40, y: 20, width: 40, height: 40), lens = NSRect(x: 200, y: 5, width: 80, height: 80)

    /// Quarters of a picture, from the lower left and row by row.
    private static let quarters: [Mark] = [.red, .blue, .yellow, .magenta]
    private static func lensPicture() -> NSImage {
        let side = 160
        return ImageProbe.makeImage(width: side, height: side) { context in
            for (index, mark) in quarters.enumerated() {
                context.setFillColor(mark.color)
                context.fill(CGRect(x: index % 2 * side / 2, y: index / 2 * side / 2, width: side / 2, height: side / 2))
            }
        }
    }

    /// A drawing whose loupe has that picture in its lens.
    private func loupeDrawing(from start: Double, to end: Double, with others: [Annotation] = []) throws -> VideoAnnotationSegment {
        let lens = Self.lens
        let loupe = Annotation(tool: .loupe, startPoint: lens.origin, endPoint: NSPoint(x: lens.maxX, y: lens.maxY), color: .black, strokeWidth: lens.width)
        loupe.loupeMagnification = 2
        loupe.loupeSourceRect = Self.spot
        loupe.bakedBlurNSImage = Self.lensPicture()
        return try drawing([loupe] + others, from: start, to: end, on: Self.points)
    }

    /// A place on the recording, given in canvas points from its lower left corner.
    private func place(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        let size = Self.points
        return CGRect(x: x / size.width, y: 1 - (y + height) / size.height, width: width / size.width, height: height / size.height)
    }
    private func censor(_ place: CGRect, _ style: VideoCensorSegment.Style, from start: Double = 0, to end: Double = 2) -> VideoCensorSegment {
        VideoCensorSegment(startTime: start, endTime: end, rect: place, style: style)
    }

    /// The colors at canvas points of the frame at 1 s.
    private func colors(of document: VideoEditorDocument, at points: [NSPoint], _ edit: (VideoProject) -> Void) throws -> [[Int]] {
        document.edit([.segments, .render]) { project in
            (project.annotations, project.censors) = ([], [])
            edit(project)
        }
        let shot = try XCTUnwrap(try InsertFixture.preview(document, at: [1]).first), size = Self.points
        return points.map { shot.color($0.x / size.width, 1 - $0.y / size.height) }
    }

    /// In a lens it is painted over at the place it had on the lens's own frame.
    /// The rest of the lens stays as it was.
    func testALensHidesWhatIsHiddenLaterAndNothingElse() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60), drawing = try loupeDrawing(from: 0.5, to: 1.5), lens = Self.lens
        drawing.pictureTime = 1.4
        let middles = (0..<4).map { index in NSPoint(x: lens.midX + (index % 2 == 0 ? -20 : 20), y: lens.midY + (index < 2 ? -20 : 20)) }
        func check(_ expected: [Mark], _ name: String, line: UInt = #line, _ edit: (VideoProject) -> Void) throws {
            let shown = try colors(of: document, at: middles) { project in
                project.annotations = [drawing]
                edit(project)
            }
            XCTAssertEqual(shown.map { Mark($0) }, expected, name, line: line)
        }
        /// A quarter of the spot.
        func quarter(_ column: Int, _ row: Int) -> CGRect { place(40 + CGFloat(column) * 20, 20 + CGFloat(row) * 20, 20, 20) }

        try check(Self.quarters, "nothing hidden") { _ in }
        try check([.black, .blue, .yellow, .magenta], "a solid cover") { $0.censors = [self.censor(quarter(0, 0), .solid)] }
        try check([.black, .blue, .yellow, .magenta], "and a blur on it") { $0.censors = [.solid, .blur].map { self.censor(quarter(0, 0), $0) } }
        try check(Self.quarters, "beside the spot") { $0.censors = [self.censor(self.place(84, 20, 20, 20), .solid)] }
        try check(Self.quarters, "over before the lens shows") { $0.censors = [self.censor(quarter(0, 0), .solid, to: 0.4)] }
        try check(Self.quarters, "not begun when it goes") { $0.censors = [self.censor(quarter(0, 0), .solid, from: 1.6)] }

        let gray = try XCTUnwrap(NSColor(cgColor: Mark.gray.color))
        func box() -> Annotation { self.box(quarter(1, 1), on: Self.points) { $0.rectFillStyle = .fill; $0.color = gray } }
        let other = try self.drawing([box()], from: 0, to: 2, on: Self.points)
        try check([.red, .blue, .yellow, .gray], "a box of another drawing, in its color") { $0.annotations.append(other) }
        let same = try loupeDrawing(from: 0.5, to: 1.5, with: [box()])
        try check([.red, .blue, .yellow, .gray], "a box of the same drawing") { $0.annotations = [same] }

        // It went from one quarter to the next, and on after the frame of the lens.
        let following = censor(quarter(0, 0), .solid)
        following.path = VideoCensorPath(keys: [VideoCensorPath.Key(time: 0, rect: quarter(0, 0)), VideoCensorPath.Key(time: 1.2, rect: quarter(1, 0)),
                                                VideoCensorPath.Key(time: 1.45, rect: quarter(1, 1))])
        try check([.red, .black, .yellow, .magenta], "a cover that follows") { $0.censors = [following] }
    }

    /// Blur and Pixelate show something of what they cover, so a lens gets no more
    /// of it than one color.
    func testALensShowsOneColorWhereTheVideoIsBlurred() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60), drawing = try loupeDrawing(from: 0, to: 2), lens = Self.lens
        let lower = [-24, -4, 4, 24].map { NSPoint(x: lens.midX + $0, y: lens.midY - 20) }, upper = [-20, 20].map { NSPoint(x: lens.midX + $0, y: lens.midY + 20) }
        for style in [VideoCensorSegment.Style.blur, .pixelate] {
            let shown = try colors(of: document, at: lower + upper) { project in
                project.annotations = [drawing]
                project.censors = [self.censor(self.place(40, 20, 40, 20), style)]
            }
            for color in shown.prefix(4) {
                for (value, middle) in zip(color, [125, 45, 125]) { XCTAssertEqual(value, middle, accuracy: 12, "\(style): \(color)") }
            }
            XCTAssertEqual(shown.suffix(2).map { Mark($0) }, [.yellow, .magenta], "\(style)")
        }
    }
}
