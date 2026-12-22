import AVFoundation
import XCTest

/// Camera layouts in finished files: the camera stays in sync through cuts
/// and speed, and every exported frame is the one the preview shows.
@MainActor
final class VideoExportCameraLayoutTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Everything but the white bar is the person; no test loads the model.
        VideoRenderPlanner.cameraSegmenter = {
            StubSegmenter(rule: { _, picture in StubSegmenter.mask(of: picture) { r, _, _ in r < 128 } })
        }
    }

    override func tearDown() async throws {
        VideoRenderPlanner.cameraSegmenter = { VisionPersonSegmenter() }
        try? FileManager.default.removeItem(at: directory)
    }

    private func export(_ document: VideoEditorDocument, _ quality: VideoQuality) async throws -> AVAsset {
        var settings = VideoExportSettings()
        settings.quality = quality
        let url = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        try await VideoEditorExporter(document: document).mp4Job(settings, outputURL: url).export(to: url)
        return AVURLAsset(url: url)
    }

    /// Reads frames of one movie or composition.
    private struct Frames {
        let generator: AVAssetImageGenerator
        init(_ asset: AVAsset, _ composition: AVVideoComposition? = nil) {
            generator = CameraTakeFixture.generator(asset)
            generator.videoComposition = composition
        }
        func at(_ time: Double) throws -> RenderedFrame {
            RenderedFrame(try generator.copyCGImage(at: CMTime(value: Int64((time * 6000).rounded()), timescale: 6000), actualTime: nil))
        }
    }

    /// The whole recording as the preview plays it.
    private func rendered(_ document: VideoEditorDocument) throws -> Frames {
        let planner = VideoRenderPlanner(document: document)
        let processed = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false)
        return Frames(processed.composition, try planner.videoComposition(project: document.project, processed: processed, options: .init()))
    }

    func testLayoutsStayInSyncThroughCutsAndSpeed() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        // What every camera frame looks like when nothing is cut.
        document.edit([.render, .segments]) {
            $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 2, layout: .fullScreen, transition: 0)]
        }
        let whole = try rendered(document)
        let cameraLevels = try (0..<60).map { try whole.at(Double($0) / 30)[160, 100][1] }
        XCTAssertGreaterThan(Set(cameraLevels).count, 50, "frames can hardly be told apart")
        XCTAssertLessThan(zip(cameraLevels, take.cameraLevels).map { abs($0 - $1) }.max() ?? 255, 5)

        document.edit([.render, .segments, .timing]) { project in
            project.cuts = [VideoCutSegment(startTime: 0.5, endTime: 0.8)]
            project.speeds = [VideoSpeedSegment(startTime: 1.2, endTime: 1.8, speedFactor: 2)]
            project.cameraLayouts = [
                VideoCameraLayoutSegment(startTime: 0.1, endTime: 1.1, layout: .fullScreen, transition: 0),
                VideoCameraLayoutSegment(startTime: 1.1, endTime: 1.95, layout: .sideBySide, transition: 0),
            ]
        }
        let planner = VideoRenderPlanner(document: document)
        let layout = try XCTUnwrap(planner.layout(for: document.project))
        let tiles = CameraStage.tiles(layout: layout, leads: false, split: CGFloat(VideoCameraLayoutSegment.defaultSplit))
        let processed = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: false)
        let mapping = VideoTimelineMapping(entries: processed.timeMap)
        let count = Int((2 - 0.3 - 0.3) * 30)

        /// Which frames of the take an output frame shows.
        func check(_ image: RenderedFrame, number: Int, accuracy: Double, _ what: String) {
            let source = mapping.sourceTime(at: Double(number) / 30)
            guard source > 0.101, source < 1.94 else { return }
            XCTAssertEqual(CGSize(width: image.width, height: image.height), layout.canvasSize)
            /// Frames between the one at `point` and the one that belongs there.
            func assertInStep(_ point: CGPoint, _ levels: [Int], channel: Int, _ message: String) {
                let level = image[point][channel], nearest = levels.map { abs($0 - level) }.min()
                // Two frames may have come out of the encoder alike.
                let off = levels.indices.filter { abs(levels[$0] - level) == nearest }.map { abs(Double($0) - source * 30) }.min() ?? 99
                XCTAssertLessThanOrEqual(off, accuracy, message)
            }
            if source < 1.099 {
                // Corner to corner, the recording nowhere.
                for point in [CGPoint(x: 60, y: 4), CGPoint(x: layout.canvasSize.width - 4, y: layout.canvasSize.height - 4)] {
                    assertInStep(point, cameraLevels, channel: 1, "\(what), \(source) s")
                    XCTAssertLessThan(image[point][0], 32, "\(what), \(source) s")
                }
            } else {
                assertInStep(CGPoint(x: tiles.recording.midX, y: tiles.recording.midY), take.recordingLevels, channel: 0,
                             "recording, \(what), \(source) s")
                assertInStep(CGPoint(x: tiles.camera.midX, y: tiles.camera.midY), cameraLevels, channel: 1,
                             "camera, \(what), \(source) s")
            }
        }
        let composition = Frames(processed.composition, try planner.videoComposition(project: document.project, processed: processed, options: .init()))
        for number in 0..<count {
            check(try composition.at(Double(number) / 30), number: number, accuracy: 0.1, "rendered")
        }
        // An encoder leaves flat color alone while it hardly changes: that looks
        // like a frame or two.
        for quality in [VideoQuality.high, .medium] {
            let movie = try await export(document, quality), frames = Frames(movie)
            XCTAssertEqual(movie.duration.seconds, 2 - 0.3 - 0.3, accuracy: 0.04)
            for number in stride(from: 1, to: count, by: 4) {
                check(try frames.at((Double(number) + 0.5) / 30), number: number, accuracy: 3.1, "\(quality)")
            }
        }
    }

    /// The preview plays the whole recording at once and exports only the
    /// kept part, each with a planner of its own: a frame must not depend on it.
    func testEveryExportedFrameIsThePreviewsFrame() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        for aspect in [VideoAspectRatio.wide16x9, .vertical9x16] {
            document.edit([.render, .segments, .timing]) { project in
                project.trimStart = 0.2
                project.look.frame.enabled = true
                project.look.frame.aspect = aspect
                project.look.camera.position = .topLeft
                project.cuts = [VideoCutSegment(startTime: 0.9, endTime: 1.1)]
                project.zooms = [VideoZoomSegment(startTime: 1.2, endTime: 1.7, zoomLevel: 2, center: CGPoint(x: 0.3, y: 0.3),
                                                  fadeIn: 0.1, fadeOut: 0.1)]
                project.cameraLayouts = [
                    VideoCameraLayoutSegment(startTime: 0.4, endTime: 0.85, layout: .fullScreen, transition: 0.2),
                    VideoCameraLayoutSegment(startTime: 0.85, endTime: 1.6, layout: .sideBySide, transition: 0.2, side: .leading, split: 0.5),
                    VideoCameraLayoutSegment(startTime: 1.75, endTime: 1.9, layout: .hidden, transition: 0.1),
                ]
            }
            let project = document.project
            func composition(from start: Double, to end: Double, exact: Bool) throws
                -> (frames: Frames, mapping: VideoTimelineMapping) {
                let planner = VideoRenderPlanner(document: document)
                let processed = try planner.processed(project: project, from: start, to: end, includeAudio: false)
                var options = VideoRenderPlanner.Options()
                options.exactPointer = exact
                return (Frames(processed.composition, try planner.videoComposition(project: project, processed: processed, options: options)),
                        VideoTimelineMapping(entries: processed.timeMap))
            }
            let preview = try composition(from: 0, to: document.duration, exact: false)
            let export = try composition(from: project.trimStart, to: project.trimEnd, exact: true)
            // In frames' middles: before, moving, inside, between and after layouts.
            for number in [6, 14, 20, 26, 36, 47, 53, 55, 59] {
                let source = (Double(number) + 0.5) / 30
                let a = try preview.frames.at(preview.mapping.compositionTime(at: source))
                let b = try export.frames.at(export.mapping.compositionTime(at: source))
                XCTAssertLessThanOrEqual(a.largestDifference(b), 1, "\(aspect.label) at \(source) s")
            }
        }
    }

    /// Webcams start a moment after the screen and stop a moment before it.
    /// A camera that opens and closes the video must not flash the recording.
    func testAFullScreenCameraCoversTheVeryEndsOfATake() async throws {
        let take = try await CameraTakeFixture.make(in: directory, camera: 2..<57)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        document.edit([.render, .segments]) { $0.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0, endTime: 2, transition: 0.3)] }
        let movie = Frames(try await export(document, .high))
        // The first picture (frame 2) and the last one (frame 56) hold.
        let whole = try rendered(document)
        for (time, frame) in [(0.01, 2), (0.05, 2), (1.0, 30), (1.93, 56), (1.98, 56)] {
            let pixel = try movie.at(time)[100, 20], expected = try whole.at((Double(frame) + 0.5) / 30)[100, 20]
            XCTAssertLessThan(pixel[0], 60, "the recording shows at \(time) s")
            // An encoder leaves flat color alone while it hardly changes: a few
            // frames, 3 levels each.
            XCTAssertEqual(pixel[1], expected[1], accuracy: 12, "frame \(frame) at \(time) s")
        }
    }

    /// The camera without its room, over the recording it lies on.
    func testExportsRemoveTheRoomBehindThePerson() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        document.edit([.render]) { project in
            project.look.camera.background = .remove
            project.look.camera.position = .center
            project.look.camera.size = 0.5
            project.look.camera.shadow = false
        }
        let layout = try XCTUnwrap(VideoRenderPlanner(document: document).layout(for: document.project))
        let rect = VideoSceneRenderer.webcamRect(style: document.project.look.camera, placement: nil, layout: layout, zoom: 1, time: 0)
        XCTAssertEqual(rect.width / rect.height, 16.0 / 9, accuracy: 0.001, "the whole picture, whatever the shape")
        for quality in [VideoQuality.high, .medium] {
            let movie = Frames(try await export(document, quality))
            for number in [0, 1, 31, 59] {
                let image = try movie.at((Double(number) + 0.5) / 30)
                let person = image[Int(rect.midX), Int(rect.midY)], room = image[Int(rect.minX + rect.width * 0.03), Int(rect.midY)]
                XCTAssertGreaterThan(person[1], person[0], "frame \(number), \(quality): \(person)")
                XCTAssertEqual(room[0], take.recordingLevels[number], accuracy: 6, "the recording where the white bar was: \(room)")
                XCTAssertLessThan(room[1], 60)
            }
        }
    }

    /// A card covers the webcam too. Nobody is looked for under it, and after
    /// it the camera goes on with the recording.
    func testNobodyIsLookedForUnderAnInsert() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        let segmenter = StubSegmenter(rule: { _, picture in StubSegmenter.mask(of: picture) { r, _, _ in r < 128 } })
        VideoRenderPlanner.cameraSegmenter = { segmenter }
        document.edit([.render, .segments, .timing]) { project in
            project.trimEnd = 1
            project.look.camera.background = .remove
            project.look.camera.position = .center
            project.look.camera.size = 0.5
            project.look.camera.shadow = false
            project.inserts = [InsertFixture.card(.blue, at: 0.5, for: 3)]
        }
        let movie = Frames(try await export(document, .medium))
        for (time, frame) in [(0.25, 7), (3.75, 22)] {
            let image = try movie.at(time + 0.5 / 30)
            XCTAssertEqual(image[10, 10][0], take.recordingLevels[frame], accuracy: 6, "the recording at \(time) s")
            XCTAssertEqual(image[160, 100][1], take.cameraLevels[frame], accuracy: 8, "the webcam at \(time) s")
        }
        for point in [CGPoint(x: 10, y: 10), CGPoint(x: 160, y: 100)] {
            XCTAssertEqual(InsertFixture.Mark(try movie.at(2)[point]), .blue, "nothing but the card")
        }
        XCTAssertGreaterThanOrEqual(segmenter.count, 28)
        XCTAssertLessThan(segmenter.count, 40, "a second of webcam, and three seconds of card")
    }

    func testAnExportThatFindsNobodySaysWhatToDo() async throws {
        struct Broken: Error {}
        VideoRenderPlanner.cameraSegmenter = { StubSegmenter(rule: { _, _ in throw Broken() }) }
        let take = try await CameraTakeFixture.make(in: directory, frames: 12)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        document.edit([.render]) { $0.look.camera.background = .blur }
        for quality in [VideoQuality.high, .medium] {
            do {
                _ = try await export(document, quality)
                XCTFail("\(quality) wrote the room")
            } catch {
                XCTAssertEqual(error.localizedDescription, CameraMatteError.unavailable.localizedDescription, "\(quality): \(error)")
            }
        }
    }

    /// The model may have to be compiled first, for longer than a reader may
    /// stand still: every format waits for it before it reads.
    func testExportsWaitForTheModelBeforeTheyRead() async throws {
        let take = try await CameraTakeFixture.make(in: directory, frames: 12)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        var segmenters: [StubSegmenter] = [], model = Gate()
        defer { model.open() }
        VideoRenderPlanner.cameraSegmenter = {
            let segmenter = StubSegmenter(gate: model)
            segmenters.append(segmenter)
            return segmenter
        }
        /// Runs `work` with a model that takes longer than a frame may.
        func whileLoading<T>(_ work: () async throws -> T) async throws -> T {
            let gate = Gate()
            model = gate
            Task { try await Task.sleep(nanoseconds: 1_600_000_000); gate.open() }
            return try await work()
        }
        _ = try await export(document, .medium)
        XCTAssertTrue(segmenters.isEmpty, "nothing to find")
        document.edit([.render]) { $0.look.camera.background = .blur }
        for quality in [VideoQuality.high, .medium] {
            let movie = try await whileLoading { try await export(document, quality) }
            XCTAssertEqual(movie.duration.seconds, 0.4, accuracy: 0.04)
        }
        var settings = VideoExportSettings()
        settings.format = .gif
        let gif = directory.appendingPathComponent("take.gif")
        try await whileLoading { try await GIFExporter.export(VideoEditorExporter(document: document).gifRequest(settings, outputURL: gif)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: gif.path))
        XCTAssertEqual(segmenters.count, 3)

        // While it waits the export runs, and Cancel ends it: the model isn't
        // there before this test is over.
        model = Gate()
        let url = directory.appendingPathComponent("cancelled.mp4")
        let job = try VideoEditorExporter(document: document).mp4Job(VideoExportSettings(), outputURL: url)
        let ended = expectation(description: "ended")
        let running = MediaExportCoordinator.shared.start(title: "cancelled.mp4", status: "Exporting...") { _, _ in
            try await job.export(to: url)
        } completion: { result in
            if case .failure(let error) = result { XCTAssertTrue(error is CancellationError, "\(error)") } else { XCTFail("finished") }
            ended.fulfill()
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(running.canCancel)
        running.cancel()
        await fulfillment(of: [ended], timeout: 40)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// Dragging a layout must stay as smooth as dragging a zoom.
    /// Someone draws over the webcam where it fills the picture. What they see
    /// then is what the video shows there, in the same place.
    func testADrawingOnTheWebcamIsDrawnOverTheWebcam() async throws {
        let take = try await CameraTakeFixture.make(in: directory)
        let document = take.document
        defer { document.saveNow(synchronously: true) }
        let planner = VideoRenderPlanner(document: document)
        XCTAssertFalse(planner.liesOnWebcam(startingAt: 1))
        for (crop, padding) in [(CGRect(x: 0, y: 0, width: 1, height: 1), 0.0), (CGRect(x: 0, y: 0, width: 1, height: 1), 0.1),
                                (CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6), 0)] {
            document.edit([.render, .segments, .timing]) { project in
                project.crop = crop
                project.look.frame.enabled = padding > 0
                project.look.frame.padding = padding
                project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.8, layout: .fullScreen, transition: 0.2)]
                // Neither moves what the webcam shows at a time of the recording.
                project.cuts = [VideoCutSegment(startTime: 0.1, endTime: 0.3)]
                project.speeds = [VideoSpeedSegment(startTime: 0.6, endTime: 0.8, speedFactor: 2)]
                project.fadeIn = 1.5
            }
            XCTAssertFalse(planner.liesOnWebcam(startingAt: 0.4))
            XCTAssertTrue(planner.liesOnWebcam(startingAt: 0.5))
            XCTAssertFalse(planner.liesOnWebcam(startingAt: 1.9))
            let exporter = VideoEditorExporter(document: document), layout = try XCTUnwrap(planner.layout(for: document.project))
            let place = layout.canvasRect(forContent: CGRect(x: 0, y: 0, width: 1, height: 1))
            let picture = RenderedFrame(try await exporter.webcamPicture(at: 40.0 / 30))
            XCTAssertEqual([picture.width, picture.height], [Int(place.width.rounded()), Int(place.height.rounded())])
            document.edit([.render, .timing]) { $0.fadeIn = 0 }
            // 0.2 s cut and 0.1 s saved before it.
            let time = 40.0 / 30 - 0.3, end = VideoRenderPlanner.outputDuration(project: document.project)
            let shown = RenderedFrame(try await VideoFrameGrab.image(
                try exporter.frameRequest(at: time, trim: 0...end, settings: VideoExportSettings())))
            for (x, y) in [(0.5, 0.5), (0.3, 0.3), (0.7, 0.65), (0.27, 0.5)] {
                let p = CGPoint(x: x * Double(picture.width), y: y * Double(picture.height))
                let there = CGPoint(x: place.minX.rounded() + p.x, y: place.minY.rounded() + p.y)
                XCTAssertEqual(picture[p][1], shown[there][1], accuracy: 1, "at \(x), \(y), crop \(crop), padding \(padding)")
            }
            XCTAssertEqual(picture[picture.width / 2, picture.height / 2][1], take.cameraLevels[40], accuracy: 6, "the webcam's frame")
            if crop.width < 1 { XCTAssertEqual(picture[2, 2], [0, 0, 0], "beyond the canvas") }
        }
    }

    func testLayoutsOnlyRedrawThePreview() async throws {
        let whole = try await CameraTakeFixture.make(in: directory)
        let late = try await CameraTakeFixture.make(in: directory, camera: 2..<60)
        for (take, swaps) in [(whole, 0), (late, 1)] {
            let document = take.document
            let playback = VideoEditorPlayback(document: document)
            defer { playback.tearDown(); document.saveNow(synchronously: true) }
            let start = playback.itemGeneration
            let segment = VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.5)
            document.edit([.render, .segments]) { $0.cameraLayouts = [segment] }
            playback.rebuild()
            XCTAssertEqual(playback.itemGeneration, start + swaps, "only a camera that starts late needs its held frame")
            for end in stride(from: 1.4, to: 0.9, by: -0.1) {
                document.edit([.render, .segments]) { $0.cameraLayouts[0].endTime = end }
                playback.rebuild()
            }
            document.edit([.render, .segments]) { $0.cameraLayouts[0].layout = .sideBySide }
            document.edit([.render]) { $0.look.camera.background = .blur }
            playback.rebuild()
            XCTAssertEqual(playback.itemGeneration, start + swaps)
        }
    }
}
