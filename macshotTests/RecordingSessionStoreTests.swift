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
}
