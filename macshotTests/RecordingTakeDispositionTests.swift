import XCTest

/// Restart and Discard: what becomes of the take, and the one place that may
/// move a recording out of the library.
final class RecordingTakeDispositionTests: XCTestCase {

    // MARK: - Decisions

    func testOnlyRestartRecordsAgainAndOnlyAKeptTakeIsDelivered() {
        XCTAssertEqual(TakeDisposition.deliver.ending(quitting: false),
                       .init(delivers: true, movesToTrash: false, recordsAgain: false))
        XCTAssertEqual(TakeDisposition.discard.ending(quitting: false),
                       .init(delivers: false, movesToTrash: true, recordsAgain: false))
        XCTAssertEqual(TakeDisposition.restart.ending(quitting: false),
                       .init(delivers: false, movesToTrash: true, recordsAgain: true))
    }

    /// Quit while a take ends: nothing new starts, a take that was given up
    /// is still given up, and one that wasn't waits for the next launch.
    func testQuittingNeverStartsAnotherTakeAndNeverTrashesOneThatWasKept() {
        XCTAssertEqual(TakeDisposition.restart.ending(quitting: true),
                       .init(delivers: false, movesToTrash: true, recordsAgain: false))
        XCTAssertEqual(TakeDisposition.discard.ending(quitting: true),
                       .init(delivers: false, movesToTrash: true, recordsAgain: false))
        XCTAssertEqual(TakeDisposition.deliver.ending(quitting: true),
                       .init(delivers: false, movesToTrash: false, recordsAgain: false))
    }

    /// Quit right after Stop, while the movie is finalized: the take is left
    /// for the next launch. A take that opens in the editor waits for no
    /// audio merge or prompt that would keep it on offer, so Quit has to.
    func testQuitRightAfterStoppingLeavesTheTakeOnOffer() {
        typealias Status = RecordingSessionStore.Status
        func status(quitting: Bool, awaitsConfirmation: Bool) -> String {
            let delivery = TakeDelivery(isFinished: true, isQuitting: quitting, awaitsConfirmation: awaitsConfirmation)
            return Status.ending(delivered: delivery == .now, movieExists: true, failed: false)
        }
        XCTAssertEqual(status(quitting: true, awaitsConfirmation: false), Status.undelivered)
        XCTAssertEqual(status(quitting: true, awaitsConfirmation: true), Status.undelivered)
        XCTAssertEqual(status(quitting: false, awaitsConfirmation: true), Status.undelivered, "until it is confirmed")
        XCTAssertEqual(status(quitting: false, awaitsConfirmation: false), Status.complete)
        XCTAssertEqual(TakeDelivery(isFinished: false, isQuitting: false, awaitsConfirmation: true), .never,
                       "nothing to confirm without a movie")
    }

    func testUntilTheFirstFrameATakeCanOnlyBeCalledOff() {
        let available = TakeAction.allCases.filter { $0.isAvailable(hasStarted: false, isPaused: false) }
        XCTAssertEqual(Set(available), [.stop, .discard])
    }

    func testPauseAndResumeDependOnTheTakeAndTheToggleWorksBothWays() {
        XCTAssertTrue(TakeAction.pause.isAvailable(hasStarted: true, isPaused: false))
        XCTAssertFalse(TakeAction.pause.isAvailable(hasStarted: true, isPaused: true))
        XCTAssertFalse(TakeAction.resume.isAvailable(hasStarted: true, isPaused: false))
        XCTAssertTrue(TakeAction.resume.isAvailable(hasStarted: true, isPaused: true))
        for paused in [false, true] {
            XCTAssertTrue(TakeAction.togglePause.isAvailable(hasStarted: true, isPaused: paused))
            XCTAssertTrue(TakeAction.restart.isAvailable(hasStarted: true, isPaused: paused))
            XCTAssertTrue(TakeAction.markMoment.isAvailable(hasStarted: true, isPaused: paused))
        }
    }

    /// Raycast, Alfred and Shortcuts commands use these names.
    func testEveryTakeActionHasItsLink() {
        let links: [String: TakeAction] = [
            "stop-recording": .stop, "pause-recording": .pause, "resume-recording": .resume,
            "toggle-pause-recording": .togglePause, "restart-recording": .restart, "discard-recording": .discard,
            "mark-moment": .markMoment,
        ]
        for (link, action) in links { XCTAssertEqual(TakeAction(urlAction: link), action, link) }
        XCTAssertEqual(links.count, TakeAction.allCases.count)
        XCTAssertNil(TakeAction(urlAction: "record"))
        XCTAssertNil(TakeAction(urlAction: ""))
    }

    // MARK: - The Trash

    private var root: URL!
    private var trashCan: URL!

    override func setUpWithError() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("take-disposition-\(UUID().uuidString)")
        root = scratch.appendingPathComponent("Recordings", isDirectory: true)
        trashCan = scratch.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashCan, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    /// Stands in for the user's Trash.
    private func trash(_ url: URL) throws -> URL? {
        let place = trashCan.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: place)
        return place
    }

    private func moveTake(at folder: URL) throws -> URL? {
        try RecordingTrash.moveTake(at: folder, root: root, trash: trash)
    }

    func testAGivenUpTakeLeavesTheLibraryWhole() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        for name in ["Take.mp4", CursorTelemetry.filename, VideoCameraRecorder.filename] {
            try Data(name.utf8).write(to: session.directoryURL.appendingPathComponent(name))
        }
        let other = try RecordingSessionStore(filename: "Other", root: root)
        let recorded = try Set(FileManager.default.contentsOfDirectory(atPath: session.directoryURL.path))

        let trashed = try XCTUnwrap(try moveTake(at: session.directoryURL))

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [other.directoryURL.lastPathComponent])
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: trashed.path)), recorded,
                       "everything the take recorded can be put back")
        XCTAssertEqual(try Data(contentsOf: trashed.appendingPathComponent("Take.mp4")), Data("Take.mp4".utf8))
    }

    /// Discard before the first frame: the engine has already tidied up.
    func testATakeThatRecordedNothingHasNothingToMove() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        session.close(status: RecordingSessionStore.Status.interrupted, error: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.directoryURL.path))
        XCTAssertNil(try moveTake(at: session.directoryURL))
    }

    func testNothingButATakeIsEverMoved() throws {
        let take = try RecordingSessionStore(filename: "Take", root: root).directoryURL
        let nested = take.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let named = root.appendingPathComponent("Holiday videos", isDirectory: true)
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        // A sibling whose path only starts like the library's.
        let lookalike = root.deletingLastPathComponent()
            .appendingPathComponent("Recordings copy/\(UUID().uuidString)", isDirectory: true)
        for folder in [nested, named, elsewhere, lookalike] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Named like a take, but it leads out of the library.
        let link = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let climbing = take.appendingPathComponent("../../\(elsewhere.lastPathComponent)")

        for refused in [root!, root.deletingLastPathComponent(), nested, named, elsewhere, lookalike, link, climbing] {
            XCTAssertThrowsError(try moveTake(at: refused), refused.path)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashCan.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    /// A take that can't be moved is still in the library, not half gone.
    func testAFailedMoveKeepsTheTake() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        try Data("movie".utf8).write(to: session.mediaURL)
        XCTAssertThrowsError(try RecordingTrash.moveTake(at: session.directoryURL, root: root) { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertEqual(try Data(contentsOf: session.mediaURL), Data("movie".utf8))
    }

    /// Discard while the take is still being set up. Quit can be waiting for
    /// this answer, so there is one even when there is nothing to move.
    @MainActor
    func testDiscardingATakeThatNeverStartedStillAnswers() async throws {
        let area = CGRect(x: 0, y: 0, width: 100, height: 100)
        let configuration = try RecordingConfiguration(
            displayID: UInt32.max, rect: area, displayBounds: area, backingScale: 1, frameRate: 30,
            microphone: false, systemAudio: false, microphoneDeviceID: nil, excludedWindows: [], filename: "unused")
        let engine = RecordingEngine()
        let ended = expectation(description: "the take ended")
        engine.onCompletion = { _, _ in ended.fulfill() }
        engine.startRecording(configuration: configuration)
        engine.stopRecording()
        await fulfillment(of: [ended], timeout: 5)

        let answered = expectation(description: "nothing to move")
        engine.trashFinishedTake { result in
            if case .success(let trashed) = result {
                XCTAssertNil(trashed)
            } else {
                XCTFail("\(result)")
            }
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
    }
}
