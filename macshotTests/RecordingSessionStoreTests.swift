import Foundation
import XCTest

final class RecordingSessionStoreTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testRepeatedDisplayNamesNeverOverwriteAnotherTake() throws {
        let first = try RecordingSessionStore(filename: "Same recording", root: root)
        let second = try RecordingSessionStore(filename: "Same recording", root: root)
        XCTAssertNotEqual(first.mediaURL, second.mediaURL)
        XCTAssertEqual(first.mediaURL.lastPathComponent, second.mediaURL.lastPathComponent)
        try Data("original take".utf8).write(to: first.mediaURL)
        try Data("next take".utf8).write(to: second.mediaURL)
        XCTAssertEqual(try Data(contentsOf: first.mediaURL), Data("original take".utf8))
    }

    func testOnlyAnEmptyCancelledSessionCanBeRemoved() throws {
        let empty = try RecordingSessionStore(filename: "Empty", root: root)
        empty.removeIfEmpty()
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.directoryURL.path))
        let partial = try RecordingSessionStore(filename: "Partial", root: root)
        let bytes = Data("incomplete but recoverable media".utf8)
        try bytes.write(to: partial.mediaURL)
        try partial.update(status: "interrupted", error: CocoaError(.fileWriteOutOfSpace))
        partial.removeIfEmpty()
        XCTAssertEqual(try Data(contentsOf: partial.mediaURL), bytes)
        let data = try Data(contentsOf: partial.directoryURL.appendingPathComponent("session.plist"))
        let metadata = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(metadata["status"] as? String, "interrupted")
        XCTAssertNotNil(metadata["error"])
    }

    /// A finalization failure can leave a session without its movie. The
    /// camera recording, its placement track, the pointer data and the marked
    /// moments are still the take's: only a folder holding nothing but its
    /// manifest goes.
    func testCameraPlacementOrPointerDataKeepsAFolderWithoutAMovie() throws {
        for sidecar in [VideoCameraRecorder.filename, CameraPlacementTrack.filename, CursorTelemetry.filename,
                        RecordingMarkers.filename, "Take.mp4"] {
            let session = try RecordingSessionStore(filename: "Take", root: root)
            let file = session.directoryURL.appendingPathComponent(sidecar)
            try Data("recorded".utf8).write(to: file)
            try session.update(status: RecordingSessionStore.Status.interrupted, error: CocoaError(.fileWriteUnknown))
            session.removeIfEmpty()
            XCTAssertEqual(try Data(contentsOf: file), Data("recorded".utf8), sidecar)
            let manifest = try Data(contentsOf: session.directoryURL.appendingPathComponent(RecordingSessionStore.manifestFilename))
            let metadata = try XCTUnwrap(PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any])
            XCTAssertEqual(metadata["status"] as? String, "interrupted", sidecar)
        }
    }

    /// Pointer data is written from setup on. A start that never wrote a
    /// frame (no permission, an instant stop) left it beside the manifest,
    /// and the folder stayed in the library forever.
    func testAStartThatNeverWroteAFrameLeavesNoFolder() throws {
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), frameRate: 30,
            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        var sampled = try CursorTelemetry.encodeHeader(header)
        for step in 0..<50 { // the pointer moved while the stream never delivered a frame
            CursorTelemetry.encode(.move(time: 100 + Double(step) / 125, x: 0.5, y: Float(step) / 50), into: &sampled)
        }
        let marks = Data(#"{"version": 1, "markers": [{"time": 0}]}"#.utf8)
        for files in [[CursorTelemetry.filename: try CursorTelemetry.encodeHeader(header)],
                      [CursorTelemetry.filename: sampled],
                      // Marked in the instant between the writer's start and its failure.
                      [CursorTelemetry.filename: sampled, RecordingMarkers.filename: marks], [RecordingMarkers.filename: marks]] {
            let session = try RecordingSessionStore(filename: "Take", root: root)
            for (name, data) in files { try data.write(to: session.directoryURL.appendingPathComponent(name)) }
            session.close(status: RecordingSessionStore.Status.interrupted, error: MP4WriterSession.WriterError.noFrames)
            XCTAssertFalse(FileManager.default.fileExists(atPath: session.directoryURL.path))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    /// Anything that was recorded keeps the folder whole, with what describes it.
    func testClosingATakeKeepsEverythingItRecorded() throws {
        for kept in ["Take.mp4", VideoCameraRecorder.filename] {
            let session = try RecordingSessionStore(filename: "Take", root: root)
            let described = [CursorTelemetry.filename, RecordingMarkers.filename]
            for name in described { try Data(name.utf8).write(to: session.directoryURL.appendingPathComponent(name)) }
            try Data("recorded".utf8).write(to: session.directoryURL.appendingPathComponent(kept))
            session.close(status: RecordingSessionStore.Status.undelivered, error: nil)
            for name in described {
                XCTAssertEqual(try Data(contentsOf: session.directoryURL.appendingPathComponent(name)), Data(name.utf8), kept)
            }
            XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.status, "undelivered", kept)
        }
    }

    /// A movie that exists but never reaches the user stays on offer for the
    /// next launch, whether macshot quit or the movie wasn't finalized.
    func testATakeEndsUndeliveredOnlyWhenItsMovieExistsButWasNotDelivered() {
        typealias Status = RecordingSessionStore.Status
        XCTAssertEqual(Status.ending(delivered: true, movieExists: true, failed: false), Status.complete)
        XCTAssertEqual(Status.ending(delivered: true, movieExists: true, failed: true), Status.interrupted,
                       "delivered with a warning")
        XCTAssertEqual(Status.ending(delivered: false, movieExists: true, failed: false), Status.undelivered, "Quit")
        XCTAssertEqual(Status.ending(delivered: false, movieExists: true, failed: true), Status.undelivered,
                       "finalization failed or timed out")
        XCTAssertEqual(Status.ending(delivered: false, movieExists: false, failed: true), Status.interrupted,
                       "nothing was recorded")
    }

    /// The toast names a delivered take's problem as a problem, not a failure.
    func testADeliveredTakeWithAProblemIsNotReportedAsFailed() {
        let warning = MP4WriterSession.WriterError.audioOverload
        XCTAssertEqual(AppDelegate.recordingProblemMessage(warning, delivered: true),
                       String(format: L("Recording finished with a problem: %@"), warning.localizedDescription))
        XCTAssertEqual(AppDelegate.recordingProblemMessage(warning, delivered: false),
                       String(format: L("Recording failed: %@"), warning.localizedDescription))
    }

    func testManifestsReadLenientlyAndAStatusChangeKeepsEveryOtherField() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        let url = session.directoryURL.appendingPathComponent(RecordingSessionStore.manifestFilename)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        plist["addedByANewerVersion"] = ["kept": true]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)

        let manifest = try XCTUnwrap(RecordingSessionStore.manifest(in: session.directoryURL))
        XCTAssertEqual(manifest.status, "recording")
        XCTAssertEqual(manifest.filename, "Take.mp4")
        XCTAssertNotNil(manifest.createdAt)
        XCTAssertEqual(manifest.mediaURL(in: session.directoryURL), session.mediaURL)

        try RecordingSessionStore.setStatus("interrupted", note: "cut off", in: session.directoryURL)
        let updated = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(updated["status"] as? String, "interrupted")
        XCTAssertEqual(updated["error"] as? String, "cut off")
        XCTAssertEqual(updated["filename"] as? String, "Take.mp4")
        XCTAssertEqual(updated["version"] as? Int, 1)
        XCTAssertEqual(updated["createdAt"] as? Date, manifest.createdAt)
        XCTAssertEqual((updated["addedByANewerVersion"] as? [String: Bool])?["kept"], true)

        // Wrong or missing fields leave the rest readable.
        try PropertyListSerialization.data(fromPropertyList: ["status": "recording", "createdAt": "yesterday", "filename": 7],
                                           format: .xml, options: 0).write(to: url)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL),
                       RecordingSessionStore.Manifest(status: "recording", filename: nil, createdAt: nil))
        try Data("not a property list".utf8).write(to: url)
        XCTAssertNil(RecordingSessionStore.manifest(in: session.directoryURL))
        XCTAssertThrowsError(try RecordingSessionStore.setStatus("interrupted", note: nil, in: session.directoryURL))
    }

    func testAManifestNeverNamesAMovieOutsideItsFolder() {
        let folder = root.appendingPathComponent("session", isDirectory: true)
        for name in ["", ".", "..", "../take.mp4", "nested/take.mp4", "/tmp/take.mp4", "take\0.mp4"] {
            XCTAssertNil(RecordingSessionStore.Manifest(status: "recording", filename: name, createdAt: nil).mediaURL(in: folder), name)
        }
        XCTAssertNil(RecordingSessionStore.Manifest(status: "recording", filename: nil, createdAt: nil).mediaURL(in: folder))
        XCTAssertEqual(RecordingSessionStore.Manifest(status: "recording", filename: "Take 1.mp4", createdAt: nil).mediaURL(in: folder),
                       folder.appendingPathComponent("Take 1.mp4"))
    }

    /// The failure toast points at the recording library only when the
    /// take's movie is actually there.
    func testTheLibraryIsMentionedOnlyWhenTheMovieExists() throws {
        let movie = root.appendingPathComponent("take.mp4")
        let cause = MP4WriterSession.WriterError.finalizationTimedOut
        let kept = RecordingEngine.completionError(cause, mediaURL: movie, mediaExists: true) as NSError
        XCTAssertTrue(kept.localizedDescription.hasPrefix(cause.localizedDescription))
        XCTAssertTrue(kept.localizedDescription.hasSuffix(" Original recording data is kept in Show Recordings in Finder."))
        XCTAssertEqual(kept.userInfo[NSURLErrorKey] as? URL, movie)
        XCTAssertEqual(kept.userInfo[NSUnderlyingErrorKey] as? MP4WriterSession.WriterError, cause)
        let missing = RecordingEngine.completionError(cause, mediaURL: movie, mediaExists: false)
        XCTAssertEqual(missing as? MP4WriterSession.WriterError, cause)
        XCTAssertFalse(missing.localizedDescription.contains("Show Recordings in Finder"))
        XCTAssertFalse(cause.localizedDescription.contains("retained"), "the timeout must not claim data was kept")
    }

    func testNamesAreDisplayNamesAndFitTheFilesystem() throws {
        for name in ["Vacation / Demo", String(repeating: "🎬", count: 500), "", "  "] {
            let session = try RecordingSessionStore(filename: name, root: root)
            XCTAssertEqual(session.mediaURL.deletingLastPathComponent(), session.directoryURL)
            XCTAssertLessThanOrEqual(session.mediaURL.lastPathComponent.utf8.count, 204)
            try Data("take".utf8).write(to: session.mediaURL)
        }
    }

    func testOwnershipDoesNotIncludeSiblingDirectoriesOrExternalSources() {
        let root = RecordingSessionStore.rootURL
        XCTAssertTrue(RecordingSessionStore.owns(root.appendingPathComponent("session/take.mp4")))
        XCTAssertFalse(RecordingSessionStore.owns(root.deletingLastPathComponent().appendingPathComponent("Recordings-old/take.mp4")))
        XCTAssertFalse(RecordingSessionStore.owns(URL(fileURLWithPath: "/tmp/my-video.mp4")))
    }

    func testDirectSessionNamesRemoveControlsAndProduceReadableManifests() throws {
        for name in ["Take\0one", "Take\u{1}\u{7F}\u{85}two", "\u{1}\u{7F}", " . .  "] {
            let session = try RecordingSessionStore(filename: name, root: root)
            XCTAssertFalse(session.mediaURL.lastPathComponent.unicodeScalars.contains {
                $0.value < 0x20 || (0x7F...0x9F).contains($0.value)
            })
            let bytes = Data("recording data".utf8)
            try bytes.write(to: session.mediaURL)
            XCTAssertEqual(try Data(contentsOf: session.mediaURL), bytes)
            let manifest = try Data(contentsOf: session.directoryURL.appendingPathComponent("session.plist"))
            let metadata = try XCTUnwrap(PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any])
            XCTAssertEqual(metadata["filename"] as? String, session.mediaURL.lastPathComponent)
        }
    }

    // MARK: Names the user gives

    private func fields(in folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// Older versions find the movie, the project and everything else by the
    /// files' names, so a name goes into the manifest and nowhere else.
    func testANameIsKeptBesideTheTakeAndChangesNothingElse() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        try Data("movie".utf8).write(to: session.mediaURL)
        try session.update(status: RecordingSessionStore.Status.complete, error: nil)
        let before = try fields(in: session.directoryURL)
        XCTAssertNil(RecordingSessionStore.manifest(in: session.directoryURL)?.name)
        XCTAssertEqual(RecordingSessionStore.displayName(forMovie: session.mediaURL, root: root), "Take")

        try RecordingSessionStore.setName("  Demo: v2/final\nfor Ana ", in: session.directoryURL)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.name, "Demo: v2/final for Ana")
        XCTAssertEqual(RecordingSessionStore.displayName(forMovie: session.mediaURL, root: root), "Demo: v2/final for Ana")
        XCTAssertEqual(RecordingSessionStore.suggestedFileName(forMovie: session.mediaURL, root: root), "Demo- v2-final for Ana")
        var after = try fields(in: session.directoryURL)
        after["name"] = nil
        XCTAssertEqual(after as NSDictionary, before as NSDictionary)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: session.directoryURL.path).sorted(),
                       [RecordingSessionStore.manifestFilename, "Take.mp4"].sorted())

        for nothing in [nil, "", " \n "] {
            try RecordingSessionStore.setName("Something", in: session.directoryURL)
            try RecordingSessionStore.setName(nothing, in: session.directoryURL)
            XCTAssertEqual(try fields(in: session.directoryURL) as NSDictionary, before as NSDictionary)
        }
    }

    /// The engine ends a take on its own queue, whatever the user does to it.
    func testATakeNamedWhileItIsBeingRecordedKeepsItsName() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        try Data("movie".utf8).write(to: session.mediaURL)
        try RecordingSessionStore.setName("Launch video", in: session.directoryURL)
        session.close(status: RecordingSessionStore.Status.complete, error: nil)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.name, "Launch video")

        DispatchQueue.concurrentPerform(iterations: 60) { index in
            if index.isMultiple(of: 2) {
                try? session.update(status: RecordingSessionStore.Status.complete, error: nil)
            } else {
                try? RecordingSessionStore.setPlayable(true, in: session.directoryURL)
            }
        }
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.name, "Launch video")
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.isPlayable, true)
    }

    func testANameThatIsNoFileNameFallsBackToTheMovies() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        for name in ["...", ". ."] {
            try RecordingSessionStore.setName(name, in: session.directoryURL)
            XCTAssertEqual(RecordingSessionStore.displayName(forMovie: session.mediaURL, root: root), name)
            XCTAssertEqual(RecordingSessionStore.suggestedFileName(forMovie: session.mediaURL, root: root), "Take")
        }
        let long = String(repeating: "🎬", count: 500)
        try RecordingSessionStore.setName(long, in: session.directoryURL)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.name?.count, RecordingSessionStore.maximumNameLength)
        let suggested = RecordingSessionStore.suggestedFileName(forMovie: session.mediaURL, root: root)
        XCTAssertLessThanOrEqual(suggested.utf8.count, 200)
        XCTAssertTrue(long.hasPrefix(suggested))
    }

    /// Only takes have names of their own: the name in a manifest beside some
    /// other video says nothing about it.
    func testAVideoOutsideTheLibraryIsCalledWhatItsFileIs() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        try RecordingSessionStore.setName("Named", in: session.directoryURL)
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        XCTAssertEqual(RecordingSessionStore.displayName(forMovie: session.mediaURL, root: elsewhere), "Take")
        let odd = URL(fileURLWithPath: "/tmp/a:b.mov")
        XCTAssertEqual(RecordingSessionStore.suggestedFileName(forMovie: odd, root: root), "a:b")
    }

    func testADamagedManifestIsNotReplacedByAName() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        let url = session.directoryURL.appendingPathComponent(RecordingSessionStore.manifestFilename)
        let damaged = Data("not a property list".utf8)
        try damaged.write(to: url)
        XCTAssertThrowsError(try RecordingSessionStore.setName("Named", in: session.directoryURL))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        XCTAssertThrowsError(try RecordingSessionStore.setName("Named", in: root.appendingPathComponent("gone")))
    }

    // MARK: Which movies macshot opens on its own

    func testAMovieIsOpenedUnaskedOnlyWhenNothingSpeaksAgainstIt() {
        typealias Status = RecordingSessionStore.Status
        func may(_ status: String, _ playable: Bool?) -> Bool {
            RecordingSessionStore.Manifest(status: status, filename: "Take.mp4", createdAt: nil, isPlayable: playable).mayOpenMovie
        }
        XCTAssertTrue(may(Status.complete, nil))
        XCTAssertTrue(may(Status.undelivered, nil))
        XCTAssertFalse(may(Status.interrupted, nil), "recovery marks a take before it opens the movie; this one may have taken macshot down")
        XCTAssertTrue(may(Status.interrupted, true))
        for status in [Status.complete, Status.undelivered, Status.interrupted] { XCTAssertFalse(may(status, false), status) }
        for playable in [nil, true, false] as [Bool?] { XCTAssertFalse(may(Status.recording, playable), "it is being written") }
        XCTAssertFalse(may("somethingNewer", nil))
    }

    /// The writer finished this movie, so nothing is wrong with opening it.
    func testATakeHandedOverWithAWarningIsKnownToPlay() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        try Data("movie".utf8).write(to: session.mediaURL)
        session.close(status: RecordingSessionStore.Status.interrupted, error: MP4WriterSession.WriterError.audioOverload)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.isPlayable, true)

        let without = try RecordingSessionStore(filename: "Take", root: root)
        try Data("camera".utf8).write(to: without.directoryURL.appendingPathComponent(VideoCameraRecorder.filename))
        without.close(status: RecordingSessionStore.Status.interrupted, error: MP4WriterSession.WriterError.noFrames)
        XCTAssertNil(RecordingSessionStore.manifest(in: without.directoryURL)?.isPlayable)
    }

    func testOpeningACutOffTakeClearsIt() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        RecordingSessionStore.noteMovieOpened(session.mediaURL, root: root)
        XCTAssertNil(RecordingSessionStore.manifest(in: session.directoryURL)?.isPlayable, "still being recorded")
        try session.update(status: RecordingSessionStore.Status.interrupted, error: nil)
        RecordingSessionStore.noteMovieOpened(session.directoryURL.appendingPathComponent("Take (mixed).mp4"), root: root)
        XCTAssertNil(RecordingSessionStore.manifest(in: session.directoryURL)?.isPlayable, "another movie opened")
        RecordingSessionStore.noteMovieOpened(session.mediaURL, root: root)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.mayOpenMovie, true)
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.status, RecordingSessionStore.Status.interrupted)
    }

    /// What it means is only that the clean-up leaves the take alone.
    func testTheCleanupsNoteChangesNothingElse() throws {
        let folder = try LibraryFixture.take(in: root, fields: ["name": "Demo", "addedByANewerVersion": 7])
        let before = try fields(in: folder), date = Date(timeIntervalSince1970: 1_700_000_500)
        try RecordingSessionStore.setCleanedUp(date, in: folder)
        XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.cleanedUpAt, date)
        try RecordingSessionStore.setCleanedUp(nil, in: folder)
        XCTAssertEqual(try fields(in: folder) as NSDictionary, before as NSDictionary)
        let odd = try LibraryFixture.take(in: root, fields: ["cleanedUpAt": "yesterday"])
        XCTAssertNil(try XCTUnwrap(RecordingSessionStore.manifest(in: odd)).cleanedUpAt)
    }

    // MARK: Which take is being recorded

    private func isBeingRecorded(_ folder: URL, others: Set<pid_t> = []) -> Bool {
        RecordingSessionStore.isBeingRecorded(folder, copies: RunningCopies { others })
    }

    /// A full disk doesn't take the last change of the manifest. Here the
    /// folder takes none.
    func testATakeIsOverEvenIfItsManifestCannotSayIt() throws {
        let ends: [(String, (RecordingSessionStore) -> Void)] = [
            ("closed", { $0.close(status: RecordingSessionStore.Status.complete, error: nil) }),
            ("updated", { try? $0.update(status: RecordingSessionStore.Status.complete, error: nil) }),
            ("setup was cancelled", { $0.removeIfEmpty() }),
        ]
        for (what, end) in ends {
            let session = try RecordingSessionStore(filename: "Take", root: root), folder = session.directoryURL
            try Data("movie".utf8).write(to: session.mediaURL)
            XCTAssertTrue(isBeingRecorded(folder), what)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            let ended = expectation(forNotification: RecordingSessionStore.recordingDidEnd, object: nil)
            end(session)
            wait(for: [ended], timeout: 10)
            XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.status, RecordingSessionStore.Status.recording, what)
            XCTAssertFalse(isBeingRecorded(folder), what)
        }
    }

    func testATakeRunsAsLongAsSomebodyCanFinishIt() throws {
        var session: RecordingSessionStore? = try RecordingSessionStore(filename: "Take", root: root)
        let folder = try XCTUnwrap(session).directoryURL
        try FileManager.default.removeItem(at: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        XCTAssertTrue(isBeingRecorded(folder), "whatever becomes of its manifest")
        try session?.update(status: RecordingSessionStore.Status.recording, error: nil)
        XCTAssertTrue(isBeingRecorded(folder))
        session = nil
        XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.status, RecordingSessionStore.Status.recording)
        XCTAssertFalse(isBeingRecorded(folder), "nobody is left to finish it")
    }

    /// Two copies run for a while when macshot restarts.
    func testATakeOfAnotherCopyRunsAsLongAsThatCopyDoes() throws {
        let session = try RecordingSessionStore(filename: "Take", root: root)
        XCTAssertEqual(try fields(in: session.directoryURL)["process"] as? Int, Int(getpid()))
        XCTAssertEqual(RecordingSessionStore.manifest(in: session.directoryURL)?.process, getpid())
        try session.update(status: RecordingSessionStore.Status.undelivered, error: nil)
        XCTAssertNil(try fields(in: session.directoryURL)["process"], "nobody records it any more")

        func take(_ fields: [String: Any]) throws -> URL {
            try LibraryFixture.take(in: root, status: RecordingSessionStore.Status.recording, fields: fields)
        }
        let theirs = try take(["process": 4711])
        XCTAssertTrue(isBeingRecorded(theirs, others: [4711]))
        XCTAssertFalse(isBeingRecorded(theirs, others: [815]))
        XCTAssertFalse(isBeingRecorded(theirs))
        for unknown in try [take([:]), take(["process": "somebody"]), take(["process": Int.max])] {
            XCTAssertTrue(isBeingRecorded(unknown, others: [815]), "an earlier version, which didn't say who it is")
            XCTAssertFalse(isBeingRecorded(unknown))
        }
        try RecordingSessionStore.setStatus(RecordingSessionStore.Status.interrupted, note: nil, in: theirs)
        XCTAssertFalse(isBeingRecorded(theirs, others: [4711]))
        XCTAssertNil(try fields(in: theirs)["process"])
    }

    /// Studio showed it, so it plays and no launch has to offer it.
    func testOpeningATakeWhoseEndWasNeverWrittenDownSettlesIt() throws {
        let folder = try LibraryFixture.take(in: root, status: RecordingSessionStore.Status.recording, fields: ["process": Int(getpid())])
        RecordingSessionStore.noteMovieOpened(folder.appendingPathComponent("Take.mp4"), root: root)
        let manifest = try XCTUnwrap(RecordingSessionStore.manifest(in: folder))
        XCTAssertEqual(manifest.status, RecordingSessionStore.Status.interrupted)
        XCTAssertTrue(manifest.mayOpenMovie)
    }
}
