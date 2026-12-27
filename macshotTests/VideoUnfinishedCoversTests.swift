import AVFoundation
import XCTest

/// Files that are asked for while a box still finds out where to go, or while
/// somebody still looks for what has to be hidden.
@MainActor
final class VideoUnfinishedCoversTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private static let waiting = "Following a box first..."

    private func settings(_ format: VideoExportFormat) -> VideoExportSettings {
        var settings = VideoExportSettings()
        settings.format = format
        settings.gifFPS = 10
        return settings
    }

    /// Every output there is, each asked for now.
    private struct Outputs {
        let movie: VideoExportJob, movieURL: URL
        let gif: VideoAfterCovers<GIFExporter.Request>, gifURL: URL
        let frame: VideoAfterCovers<VideoFrameGrab.Request>

        @MainActor func make() async throws -> (movie: [CVPixelBuffer], gif: Data, frame: CGImage) {
            try await movie.export(to: movieURL)
            try await GIFExporter.export(try await gif.make { _ in }) { _ in }
            return (try ExportedMovie.read(movieURL).frames(), try Data(contentsOf: gifURL), try await VideoFrameGrab.image(try await frame.make { _ in }))
        }
    }

    private func outputs(of document: VideoEditorDocument, frameAt time: Double) throws -> Outputs {
        let exporter = VideoEditorExporter(document: document), name = directory.appendingPathComponent(UUID().uuidString)
        let movie = name.appendingPathExtension("mov"), gif = name.appendingPathExtension("gif")
        return Outputs(movie: try exporter.mp4Job(settings(.prores422), outputURL: movie), movieURL: movie,
                       gif: try exporter.gifJob(settings(.gif), outputURL: gif), gifURL: gif,
                       frame: try exporter.frameJob(at: time, trim: 0...document.duration, settings: settings(.mp4)))
    }

    /// A box is drawn, told to follow, and everything is exported at once. Each
    /// output waits, and none shows what the box is there for, whatever happens
    /// to the edit or to the editor meanwhile.
    func testEveryOutputWaitsForABoxThatStillFollows() async throws {
        let page = SecretPage()
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: SecretPage.journeyFrames) { context, frame, showing in
            page.draw(SecretPage.journey(frame), showing: showing, in: context)
        }
        let document = pair.secret, cover = VideoCensorSegment(startTime: 1.2, endTime: 1.5, rect: page.journeyPlace(40), style: .solid)
        document.edit([.segments, .render]) { $0.censors = [cover] }
        let exporter = VideoEditorExporter(document: document), time = 55.0 / 30
        XCTAssertNil(try exporter.mp4Job(settings(.mp4), outputURL: directory.appendingPathComponent("a.mp4")).waitsFor)

        let follower = VideoCoverFollower(document: document), done = expectation(description: "followed")
        var outcome: VideoCoverFollower.Outcome?
        follower.onFinish = { outcome = $1; done.fulfill() }
        follower.follow(cover.id, from: 40.0 / 30 + 0.01, reach: .whileVisible)
        let first = try outputs(of: document, frameAt: time)
        XCTAssertEqual(first.movie.waitsFor, Self.waiting)
        XCTAssertNil(first.movie.frames, "nobody knows yet what it writes")
        XCTAssertEqual(first.gif.status, Self.waiting)
        XCTAssertNil(first.gif.ready)
        XCTAssertEqual(first.frame.status, Self.waiting)
        // What forgets to wait makes nothing.
        XCTAssertThrowsError(try first.frame.now())
        XCTAssertThrowsError(try exporter.prepare(exporter.options(for: settings(.mp4)), includeAudio: false, frameDuration: document.frameDuration))
        // A box can't hide a sound, and this recording has none.
        XCTAssertThrowsError(try exporter.mp4Job(settings(.audio), outputURL: directory.appendingPathComponent("a.m4a"))) {
            XCTAssertEqual($0.localizedDescription, "This video has no sound to export.")
        }
        // The edit goes on: that is of no concern to a file that was asked for before.
        document.edit(.all) { $0.censors = []; $0.trimEnd = 2 }
        XCTAssertNil(try exporter.mp4Job(settings(.mp4), outputURL: directory.appendingPathComponent("b.mp4")).waitsFor, "nothing is missing without the box")
        let files = try await first.make()
        await fulfillment(of: [done], timeout: 100)
        XCTAssertEqual(outcome, .changedMeanwhile)

        // Once more, and this time the window closes while the files wait.
        document.undo()
        XCTAssertEqual(document.project.censors.count, 1)
        follower.onFinish = { XCTFail("nobody is left to tell: \($1)") }
        follower.follow(cover.id, from: 40.0 / 30 + 0.01, reach: .whileVisible)
        let second = try outputs(of: document, frameAt: time)
        XCTAssertEqual(second.movie.waitsFor, Self.waiting)
        follower.tearDown()
        let closed = try await second.make()
        XCTAssertNil(document.project.censors.first?.path, "a closed editor saves nothing")

        // What the recording without the secret makes of the finished cover.
        let again = VideoCoverFollower(document: document), finished = expectation(description: "finished")
        again.onFinish = { outcome = $1; finished.fulfill() }
        again.follow(cover.id, from: 40.0 / 30 + 0.01, reach: .whileVisible)
        await fulfillment(of: [finished], timeout: 100)
        guard case .followed = outcome else { return XCTFail("\(String(describing: outcome))") }
        pair.clean.edit([.segments, .render]) { $0.censors = VideoProject.decode(document.project.encoded())?.censors ?? [] }
        let expected = try await outputs(of: pair.clean, frameAt: time).make()
        XCTAssertEqual(expected.movie.count, SecretPage.journeyFrames)
        for (made, name) in [(files, "edited meanwhile"), (closed, "closed meanwhile")] {
            XCTAssertEqual(made.movie.count, expected.movie.count, name)
            let different = try zip(made.movie, expected.movie).enumerated().filter { try TwinFixture.difference($1.0, $1.1) != nil }.map(\.offset)
            XCTAssertEqual(different, [], "\(name): these frames of the movie show some of it")
            XCTAssertEqual(made.gif, expected.gif, name)
            XCTAssertNil(try TwinFixture.difference(made.frame, expected.frame), name)
        }
    }

    private func follow(_ document: VideoEditorDocument, _ id: UUID, _ follower: VideoCoverFollower, meanwhile: () throws -> Void) async throws {
        let done = expectation(description: "it says how it went")
        follower.onFinish = { _, _ in done.fulfill() }
        follower.follow(id, from: 0.01, reach: .item)
        try meanwhile()
        await fulfillment(of: [done], timeout: 100)
    }

    /// It was stopped, it was lost on the way, there was nothing to follow: a
    /// file that waited isn't written, and says why.
    func testAFileThatCantHaveItsCoverIsNotMade() async throws {
        let page = SecretPage(secretLine: 9), other = SecretPage(lines: 40, lineHeight: 34, fontSize: 21, secretLine: 3)
        let window = CGRect(x: 60, y: 50, width: 480, height: 300), view = SecretPage.View(window: window)
        let movie = try await TwinFixture.movie(in: directory, size: SecretPage.journeySize, frames: 60) { context, frame in
            if (24..<36).contains(frame) { other.draw(.init(window: window, scroll: 300), showing: true, in: context) } else { page.draw(view, showing: true, in: context) }
        }
        let document = try await ExportFixture.document(movie, in: directory), place = page.place(view).insetBy(dx: -4, dy: -4)
        let id = UUID(), box = CGRect(x: place.minX / 640, y: place.minY / 400, width: place.width / 640, height: place.height / 400)
        func reset(_ change: (VideoProject) -> Void = { _ in }) {
            document.edit(.all) { project in
                project.censors = [VideoCensorSegment(id: id, startTime: 0, endTime: 2, rect: box)]
                project.cuts = []
                change(project)
            }
        }
        let exporter = VideoEditorExporter(document: document), follower = VideoCoverFollower(document: document)
        func job() throws -> (VideoExportJob, URL) {
            let url = directory.appendingPathComponent(UUID().uuidString + ".mov")
            return (try exporter.mp4Job(settings(.prores422), outputURL: url), url)
        }
        func assertFails(_ job: (VideoExportJob, URL), _ reason: String, line: UInt = #line) async {
            do {
                try await job.0.export(to: job.1)
                XCTFail("it was made", line: line)
            } catch { XCTAssertEqual(error.localizedDescription, reason, line: line) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.1.path), line: line)
        }

        // Another page is there for a while.
        reset()
        var waiting: (VideoExportJob, URL)?
        try await follow(document, id, follower) { waiting = try job() }
        await assertFails(try XCTUnwrap(waiting), "The box couldn't follow from 0:00.80 to 0:01.20. Check it there.")
        XCTAssertEqual(document.project.censors[0].unsure.count, 1, "the timeline shows the same")
        XCTAssertNil(try job().0.waitsFor, "the user could look at it by now")
        // Nobody sees that part in this one.
        reset { $0.cuts = [VideoCutSegment(startTime: 0.7, endTime: 1.3)] }
        try await follow(document, id, follower) { waiting = try job() }
        let made = try XCTUnwrap(waiting)
        XCTAssertNotNil(made.0.waitsFor)
        try await made.0.export(to: made.1)
        XCTAssertEqual(try ExportedMovie.read(made.1).duration, 1.4, accuracy: 0.05)

        reset()
        try await follow(document, id, follower) {
            waiting = try job()
            follower.cancel()
            XCTAssertNil(try job().0.waitsFor, "the next one has the box as it is")
        }
        await assertFails(try XCTUnwrap(waiting), "Following a box was stopped. Follow it again, or export with the box as it is.")

        // The box was put somewhere else: what is found is of no use for it.
        reset()
        try await follow(document, id, follower) {
            document.edit([.render]) { $0.censors[0].rect.origin.x += 0.1 }
            XCTAssertThrowsError(try job()) { XCTAssertEqual($0.localizedDescription, "The box was changed meanwhile. Follow again.") }
            XCTAssertTrue(document.unfinishedCovers.areMissing(in: document.project))
        }
    }

    func testAFileSaysThatThereWasNothingToFollow() async throws {
        let document = try await ExportFixture.document(try await ExportFixture.movie(in: directory, frames: 10), in: directory)
        document.edit(.all) { $0.censors = [VideoCensorSegment(startTime: 0, endTime: 1, rect: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1))] }
        let url = directory.appendingPathComponent("never.mp4"), follower = VideoCoverFollower(document: document)
        var job: VideoExportJob?
        try await follow(document, document.project.censors[0].id, follower) {
            job = try VideoEditorExporter(document: document).mp4Job(settings(.mp4), outputURL: url)
        }
        do {
            try await job?.export(to: url)
            XCTFail("it was made")
        } catch { XCTAssertEqual(error.localizedDescription, "There is nothing in this box to follow. Make it a little larger.") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// The same for a search that may find something to hide. An unedited
    /// recording would be copied as it is; not while it is being searched.
    func testARecordingIsNotCopiedWhileItIsSearched() async throws {
        let movie = try await ExportFixture.movie(in: directory, frames: 30)
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.render]) { $0.look = VideoLook() }
        let exporter = VideoEditorExporter(document: document), settings = settings(.mp4)
        XCTAssertTrue(exporter.copiesSource(settings))
        var stopped = Flag()
        var work: VideoUnfinishedCovers.Work? = document.unfinishedCovers.begin(status: "Looking...", halt: { [stopped] in stopped.raise() }) { _ in true }
        XCTAssertFalse(exporter.copiesSource(settings))
        let url = directory.appendingPathComponent("searched.mp4")
        var job: VideoExportJob? = try exporter.mp4Job(settings, outputURL: url)
        XCTAssertEqual(job?.waitsFor, "Looking...")
        var reported: [Double] = [], started = 0
        async let made: Void? = job?.export(to: url, progress: { reported.append($0) }, onStart: { _ in started += 1 })
        for share in [0.25, 0.75] {
            work?.report(share)
            while (reported.last ?? 0) < share { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        XCTAssertEqual(started, 0)
        work?.end(.success { project, _ in project.censors = [VideoCensorSegment(startTime: 0, endTime: 1, rect: CGRect(x: 0, y: 0, width: 1, height: 1), style: .solid)] })
        try await made
        XCTAssertEqual(started, 1)
        let frames = try ExportedMovie.read(url).frames()
        XCTAssertEqual(frames.count, 30)
        XCTAssertTrue(frames.allSatisfy { ExportedMovie.number(of: $0) < 0 }, "what was found is hidden")
        XCTAssertTrue(document.project.censors.isEmpty, "only the file got it")
        XCTAssertTrue(exporter.copiesSource(settings), "nothing is missing any more")

        // It goes on as long as a file waits, also when the editor has closed.
        stopped = Flag()
        work = document.unfinishedCovers.begin(status: "Looking...", halt: { [stopped] in stopped.raise() }) { _ in true }
        job = try exporter.mp4Job(settings, outputURL: directory.appendingPathComponent("never.mp4"))
        work = nil
        XCTAssertFalse(stopped.isRaised)
        job = nil
        XCTAssertTrue(stopped.isRaised, "nobody needs it now")
        XCTAssertTrue(exporter.copiesSource(settings))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var value = false
        nonisolated var isRaised: Bool { lock.withLock { value } }
        nonisolated func raise() { lock.withLock { value = true } }
    }
}
