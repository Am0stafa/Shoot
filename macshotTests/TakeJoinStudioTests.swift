import AVFoundation
import XCTest

/// A joined take in Studio: what the editor makes of its parts, seen in an
/// exported file.
@MainActor
final class TakeJoinStudioTests: XCTestCase {
    private var directory: URL!
    private var library: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        library = directory.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func open(_ take: URL) async throws -> VideoEditorDocument {
        let movie = try XCTUnwrap(RecordingSessionStore.manifest(in: take)?.mediaURL(in: take))
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false, workspaceRoot: directory.appendingPathComponent("working"),
                                                       recordingRoot: library, cleanupQueue: DispatchQueue(label: "macshot.tests.join-cleanup"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        return VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                   externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
    }

    /// One part of the joined take: its frames, and where Studio must draw
    /// what. In pixels of the finished picture, from the top left.
    private struct Part {
        let frames: Int
        let box: CGRect
        let pointer: CGPoint
        let drawsPointer: Bool
        /// Nil when the take has no webcam.
        let bubble: CGRect?
        /// The webcam's first own picture. It is held from the cut on.
        var firstPicture = 0
    }

    func testStudioTreatsThePartsAsOneRecording() async throws {
        let screen = CGSize(width: 640, height: 384), camera = CGSize(width: 240, height: 240)
        func pointer(_ take: TakeFixture, hidden: Bool, at x: Float, _ y: Float, points: CGSize) -> TakeFixture {
            var take = take
            var header = take.header(hidden: hidden)
            header.sourcePointSize = points
            take.pointer = (header, [.start(time: 0), .move(time: 0, x: x, y: y), .move(time: take.duration, x: x, y: y)])
            return take
        }
        let takes = [
            // A Retina take with a pointer Studio draws, and a webcam.
            pointer(TakeFixture(frames: 45, size: screen, tint: 200, microphoneBlips: [7], systemBlips: [22],
                                webcam: .init(size: camera, placement: [(0, 0.85, 0.8, 0.3)])),
                    hidden: true, at: 0.1, 0.2, points: CGSize(width: 320, height: 192)),
            // The pointer is in the picture already, and there is no webcam.
            pointer(TakeFixture(frames: 30, size: screen, tint: 200, microphone: false, systemBlips: [10]),
                    hidden: false, at: 0.1, 0.2, points: CGSize(width: 320, height: 192)),
            // A square one at 1x, fitted in the middle. Its camera starts late.
            pointer(TakeFixture(frames: 45, size: CGSize(width: 320, height: 320), tint: 200, microphoneBlips: [20], systemBlips: [],
                                webcam: .init(size: camera, late: 3, placement: [(0, 0.88, 0.17, 0.3)])),
                    hidden: true, at: 0.1, 0.8, points: CGSize(width: 320, height: 320)),
        ]
        var folders: [URL] = []
        for take in takes { folders.append(try await take.write(into: library)) }
        let joined = try await TakeJoiner.join(folders, filename: "Joined", root: library, scratchRoot: directory.appendingPathComponent("Scratch"))

        let document = try await open(joined)
        defer { document.saveNow(synchronously: true) }
        XCTAssertTrue(document.cursorIsEditable)
        XCTAssertNotNil(document.cameraURL)
        XCTAssertNotNil(document.cameraPlacement)
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.cursor.appearance = .dot
            project.look.cursor.size = 1
            project.look.cursor.smoothing = 0
            project.look.cursor.motionBlur = 0
            project.look.camera.shape = .roundedSquare
            project.look.camera.mirror = false
            project.look.camera.shadow = false
            project.look.camera.followsRecording = true
        }
        let url = directory.appendingPathComponent("export.mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: url).export(to: url)
        let export = AVURLAsset(url: url)
        let pictures = try TakeFixture.pictures(of: export)
        XCTAssertEqual(pictures.count, 120)

        // Written out by hand, so nothing the app computes decides what is right.
        let square = CGRect(x: 128, y: 0, width: 384, height: 384)
        let parts = [
            Part(frames: 45, box: CGRect(origin: .zero, size: screen), pointer: CGPoint(x: 64, y: 76.8), drawsPointer: true,
                 bubble: CGRect(x: 544 - 57.6, y: 307.2 - 57.6, width: 115.2, height: 115.2)),
            Part(frames: 30, box: CGRect(origin: .zero, size: screen), pointer: CGPoint(x: 64, y: 76.8), drawsPointer: false, bubble: nil),
            Part(frames: 45, box: square, pointer: CGPoint(x: 128 + 38.4, y: 307.2), drawsPointer: true,
                 bubble: CGRect(x: 128 + 337.9 - 57.6, y: 65.3 - 57.6, width: 115.2, height: 115.2), firstPicture: 3),
        ]
        var frame = 0
        for (index, part) in parts.enumerated() {
            for own in 0..<part.frames {
                defer { frame += 1 }
                guard frame < pictures.count else { return XCTFail("frame \(frame) is missing") }
                let picture = pictures[frame], name = "part \(index), frame \(own)"
                XCTAssertEqual(picture.time.seconds, Double(frame) / 30, accuracy: 0.001, name)
                XCTAssertEqual(picture.number(in: part.box), own, name)
                // The dot is black inside, on the take's light red.
                let dot = picture.color(part.pointer.x, part.pointer.y)[0]
                XCTAssertEqual(dot < 100, part.drawsPointer, "\(name): the pointer is \(part.drawsPointer ? "missing" : "drawn twice"), \(dot)")
                if let bubble = part.bubble {
                    XCTAssertEqual(picture.number(in: bubble), max(own, part.firstPicture), "\(name): webcam")
                } else {
                    // The bubble of the part before would be here.
                    let color = picture.color(544, 307)
                    XCTAssertGreaterThan(color[0], 170, "\(name): a bubble without a webcam")
                    XCTAssertLessThan(color[1], 60, "\(name): a bubble without a webcam")
                }
            }
        }
        // One track with both sounds in it, as in every export.
        let heard = try TakeFixture.blips(in: export, track: try XCTUnwrap(export.tracks(withMediaType: .audio).first))
        let expected = [7.0 / 30, 22.0 / 30, 1.5 + 10.0 / 30, 2.5 + 20.0 / 30]
        XCTAssertEqual(heard.count, expected.count, "\(heard)")
        for (a, b) in zip(heard, expected) { XCTAssertEqual(a, b, accuracy: 0.002) }
    }

    /// Keys and clicks: drawn where the take left them out of its picture,
    /// left alone where they are in it.
    func testKeysAndClicksAreDrawnOnce() async throws {
        let screen = CGSize(width: 640, height: 384), points = CGSize(width: 320, height: 192)
        let command = UInt32(NSEvent.ModifierFlags.command.rawValue)
        func take(hidden: Bool) -> TakeFixture {
            var take = TakeFixture(frames: 60, size: screen, tint: 200, microphone: false, systemAudio: false)
            var header = take.header(hidden: hidden)
            header.sourcePointSize = points
            take.pointer = (header, [
                .start(time: 0), .move(time: 0, x: 0.1, y: 0.2),
                .button(time: 0.5, button: .left, down: true, x: 0.1, y: 0.2), .button(time: 0.6, button: .left, down: false, x: 0.1, y: 0.2),
                .key(time: 0.5, down: true, keyCode: 40, modifiers: command, characters: "k"), .move(time: 2, x: 0.1, y: 0.2),
            ])
            return take
        }
        let folders = [try await take(hidden: false).write(into: library), try await take(hidden: true).write(into: library)]
        let document = try await open(try await TakeJoiner.join(folders, filename: "Joined", root: library, scratchRoot: directory.appendingPathComponent("Scratch")))
        defer { document.saveNow(synchronously: true) }
        XCTAssertTrue(document.overlaysAreEditable)
        document.edit([.render]) { project in
            project.look = VideoLook()
            project.look.cursor.appearance = .dot
            project.look.cursor.size = 1
            project.look.cursor.clickEffect = .ripple
            project.look.keystrokes.shortcutsOnly = true
        }
        let url = directory.appendingPathComponent("export.mp4")
        try await VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: url).export(to: url)
        let pictures = try TakeFixture.pictures(of: AVURLAsset(url: url))
        XCTAssertEqual(pictures.count, 120)

        /// How much of an area isn't the take's plain red.
        func drawn(_ frame: Int, _ area: CGRect) -> Int {
            var count = 0
            for y in stride(from: area.minY, to: area.maxY, by: 2) {
                for x in stride(from: area.minX, to: area.maxX, by: 2) {
                    let color = pictures[frame].color(x, y)
                    if abs(color[0] - 200) > 30 || color[1] > 60 { count += 1 }
                }
            }
            return count
        }
        // Around the pointer, and where the keys are shown.
        let click = CGRect(x: 4, y: 17, width: 120, height: 110), keys = CGRect(x: 240, y: 300, width: 160, height: 80)
        XCTAssertEqual(drawn(20, click), 0, "the first take has all of it in its picture")
        XCTAssertEqual(drawn(20, keys), 0)
        XCTAssertGreaterThan(drawn(60 + 20, click), drawn(60 + 10, click) + 50, "a ripple around the pointer")
        XCTAssertGreaterThan(drawn(60 + 20, keys), 100, "the keys' label")
        XCTAssertEqual(drawn(60 + 10, keys), 0, "not before they were pressed")
    }
}
