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
}
