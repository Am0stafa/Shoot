import AVFoundation
import XCTest

/// A cover that follows what it hides, in finished videos: every frame of the
/// recording with the secret has to be, pixel for pixel, the one of a
/// recording in which the secret never was.
@MainActor
final class FollowedCensorTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let size = SecretPage.journeySize, frames = SecretPage.journeyFrames

    /// The cover as following would have made it.
    private func cover(_ page: SecretPage) throws -> VideoCensorSegment {
        let seen = page.journeyInSight, first = try XCTUnwrap(seen.first), last = try XCTUnwrap(seen.last)
        XCTAssertGreaterThan(first, 9)
        XCTAssertLessThan(last, 85)
        let censor = VideoCensorSegment(startTime: Double(first) / 30 - 0.1, endTime: Double(last + 1) / 30 + 0.1, style: .solid)
        censor.path = VideoCensorPath(keys: seen.map { .init(time: Double($0) / 30, rect: page.journeyPlace($0)) })
        censor.finding = "email"
        return censor
    }

    private func documents(_ page: SecretPage, webcam: Bool = false) async throws -> [VideoEditorDocument] {
        let pair = try await TwinFixture.documents(in: directory, size: Self.size, frames: Self.frames, webcam: webcam) { context, frame, showing in
            page.draw(SecretPage.journey(frame), showing: showing, in: context)
        }
        return [pair.secret, pair.clean]
    }

    private func check(_ name: String, _ documents: [VideoEditorDocument], _ cover: VideoCensorSegment, _ settings: VideoExportSettings = VideoExportSettings(),
                       edit: (VideoProject) -> Void) throws {
        let before = documents.map { $0.project.encoded() }
        defer {
            for (document, data) in zip(documents, before) {
                document.edit([.timing, .segments, .render]) { project in
                    guard let old = VideoProject.decode(data) else { return XCTFail("the project comes back") }
                    project.zooms = old.zooms; project.cuts = old.cuts; project.speeds = old.speeds; project.freezes = old.freezes
                    project.inserts = old.inserts; project.cameraLayouts = old.cameraLayouts; project.look = old.look; project.crop = old.crop
                    project.trimStart = old.trimStart; project.trimEnd = old.trimEnd; project.censors = []
                }
            }
        }
        for document in documents { document.edit([.timing, .segments, .render], edit) }
        let open = try TwinFixture.differences(documents[0], documents[1], settings: settings)
        XCTAssertGreaterThan(open.all.count, 20, "\(name): the secret shows without the cover")
        for document in documents { document.edit([.segments, .render]) { $0.censors = [cover] } }
        var covered = try TwinFixture.differences(documents[0], documents[1], settings: settings)
        // The first time a process draws a film, two or three of its frames are
        // one level of 255 off, compared with the very same film too, and never
        // again. What shows through a cover shows every time.
        if !covered.all.isEmpty, covered.all.allSatisfy({ $0.most <= 1 }) {
            covered = try TwinFixture.differences(documents[0], documents[1], settings: settings)
        }
        XCTAssertEqual(covered.frames, open.frames)
        XCTAssertTrue(covered.all.isEmpty, "\(name): \(covered.all.count) of \(covered.frames) frames show some of it: \(covered.all.prefix(4))")
    }

    func testEveryFrameHidesWhatScrollsAndMoves() async throws {
        let page = SecretPage(), documents = try await documents(page)
        let cover = try cover(page)
        try check("as recorded", documents, cover) { _ in }
        try check("trimmed, cut, faster, slower and frozen", documents, cover) { project in
            project.trimStart = 0.4
            project.trimEnd = 2.7
            project.cuts = [VideoCutSegment(startTime: 0.95, endTime: 1.11), VideoCutSegment(startTime: 1.7, endTime: 1.8)]
            project.speeds = [VideoSpeedSegment(startTime: 0.6, endTime: 0.9, speedFactor: 0.5), VideoSpeedSegment(startTime: 2.0, endTime: 2.4, speedFactor: 3)]
            project.freezes = [VideoFreezeSegment(atTime: 1.55, holdDuration: 0.3)]
        }
        try check("zoomed with motion blur, in a frame", documents, cover) { project in
            project.zooms = [VideoZoomSegment(startTime: 0.5, endTime: 1.6, zoomLevel: 2.4, center: CGPoint(x: 0.4, y: 0.6)),
                             VideoZoomSegment(startTime: 1.8, endTime: 2.6, zoomLevel: 1.7, center: CGPoint(x: 0.6, y: 0.3))]
            project.look.frame.enabled = true
            project.look.frame.padding = 0.08
            project.look.frame.cornerRadius = 18
            project.look.zoom.motionBlur = 1
        }
        try check("under cards that dissolve", documents, cover) { project in
            project.inserts = [0.7, 1.55, 2.1].map { time in
                let card = InsertFixture.card(.blue, at: time, for: 0.6)
                card.transition = 0.25
                return card
            }
        }
        try check("cropped", documents, cover) { $0.crop = CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.5) }
        for (width, height) in [(410, 256), (160, 100), (110, 68)] {
            var small = VideoExportSettings()
            small.mp4Resolution = try XCTUnwrap(.custom(width, height))
            small.frameRate = try XCTUnwrap(VideoExportFrameRate(storedValue: "60"))
            try check("\(width) pixels wide, at 60 frames a second", documents, cover, small) { _ in }
        }
    }

    func testEveryFrameHidesItNextToAWebcam() async throws {
        let page = SecretPage(), documents = try await documents(page, webcam: true), cover = try cover(page)
        try check("with a webcam bubble", documents, cover) { _ in }
        try check("beside the webcam, and under it", documents, cover) { project in
            project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.4, layout: .sideBySide, transition: 0.3),
                                     VideoCameraLayoutSegment(startTime: 1.7, endTime: 2.3, layout: .fullScreen, transition: 0.25)]
        }
    }

    /// The first and the last frame of it, and those next to them, as pictures.
    func testFramesSavedAsPicturesAndGIFsHideIt() async throws {
        let page = SecretPage(), documents = try await documents(page), cover = try cover(page)
        for document in documents { document.edit([.segments, .render]) { $0.censors = [cover] } }
        let seen = page.journeyInSight
        for frame in Set([seen[0] - 1, seen[0], seen[0] + 1, 46, seen[seen.count - 1], seen[seen.count - 1] + 1]).sorted() {
            var pictures: [CGImage] = []
            for document in documents {
                pictures.append(try await VideoFrameGrab.image(VideoEditorExporter(document: document)
                    .frameRequest(at: Double(frame) / 30, trim: 0...3, settings: VideoExportSettings())))
            }
            XCTAssertNil(try TwinFixture.difference(pictures[0], pictures[1]), "frame \(frame)")
        }
        var gifs: [Data] = []
        for document in documents { gifs.append(try Data(contentsOf: await InsertFixture.export(document, "gif", to: directory))) }
        XCTAssertEqual(gifs[0], gifs[1], "the same file, byte for byte")
    }

    /// A loupe keeps the frame it was drawn on. By the time the drawing shows, which
    /// was moved in the timeline since, the page has scrolled on.
    func testALoupeHidesItWhereItWasWhenItWasDrawn() async throws {
        let page = SecretPage(), documents = try await documents(page), cover = try cover(page)
        let drawn = 40, place = page.place(SecretPage.journey(drawn))
        XCTAssertFalse(place.intersects(page.place(SecretPage.journey(57)).insetBy(dx: -4, dy: -4)))
        var loupes: [VideoAnnotationSegment] = []
        for document in documents { loupes.append(try await .magnifying(place, on: document, at: Double(drawn) / 30, from: 1.9, to: 2.8)) }
        try check("with a loupe", documents, cover) { project in
            project.annotations = [project === documents[0].project ? loupes[0] : loupes[1]]
        }
    }
}
