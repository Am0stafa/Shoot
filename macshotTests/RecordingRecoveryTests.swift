import AVFoundation
import XCTest

/// Takes cut short by a crash, a force quit or a power loss, and takes that
/// never reached the user (Quit, a failed finalization), are offered at each
/// launch until the user answers the notice, and never moved or deleted.
final class RecordingRecoveryTests: XCTestCase {
    private var root: URL!
    private var scratch: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = base.appendingPathComponent("Recordings", isDirectory: true)
        scratch = base.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    /// A session folder as `RecordingSessionStore` writes it.
    @discardableResult
    private func session(status: String, createdAt: Date, filename: String = "Take.mp4",
                         name: String = UUID().uuidString, error: String? = nil) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var manifest: [String: Any] = ["version": 1, "createdAt": createdAt, "filename": filename, "status": status]
        if let error { manifest["error"] = error }
        try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        return folder
    }

    private func status(of folder: URL) -> String? { RecordingSessionStore.manifest(in: folder)?.status }

    private func note(of folder: URL) throws -> String? {
        let data = try Data(contentsOf: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return plist["error"] as? String
    }

    /// Every file under the library with its contents, manifests aside.
    private func contents() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator where url.lastPathComponent != RecordingSessionStore.manifestFilename {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            result[url.resolvingSymlinksInPath().path] = try Data(contentsOf: url)
        }
        return result
    }

    /// What a crash leaves behind: the bytes of a take still being written,
    /// copied before `finishWriting` ran. Its completed ten-second fragments play.
    private func writeAbandonedTake(to destination: URL, codec: VideoCodec = .h264) async throws {
        let source = scratch.appendingPathComponent(UUID().uuidString + ".mp4")
        let queue = DispatchQueue(label: "macshot.tests.recovery-writer")
        let writer = try MP4WriterSession.make(queue: queue, url: source, width: 64, height: 64, fps: 30, codec: codec,
                                               recordSystemAudio: false, recordMicAudio: false)
        let pixels = try RecordingMediaFixture.pixels()
        for frame in 0..<600 {
            let time = CMTime(value: Int64(3000 + frame), timescale: 30)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        var abandoned = false
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        repeat {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: source, to: destination)
            if let duration = try? await AVURLAsset(url: destination).load(.duration), duration.isNumeric,
               duration.seconds >= 8 {
                abandoned = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        writer.requestStop(atSourceTime: CMTime(value: 120, timescale: 1))
        try await writer.finish()
        XCTAssertTrue(abandoned, "no fragment was flushed before finishWriting")
    }

    /// An unanswered notice leaves after a minute, so the take comes back at
    /// the next launch; once the user answers, it is retired.
    func testATakeCutOffMidRecordingStaysOnOfferUntilAnsweredAndNothingIsDeleted() async throws {
        let launch = Date()
        let folder = try session(status: "recording", createdAt: launch.addingTimeInterval(-3600))
        let movie = folder.appendingPathComponent("Take.mp4")
        try await writeAbandonedTake(to: movie)
        try Data("pointer data".utf8).write(to: folder.appendingPathComponent(CursorTelemetry.filename))
        try Data("camera".utf8).write(to: folder.appendingPathComponent(VideoCameraRecorder.filename))
        let before = try contents()

        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertEqual(takes.count, 1)
        let take = try XCTUnwrap(takes.first)
        XCTAssertEqual(take.mediaURL.resolvingSymlinksInPath().path, movie.resolvingSymlinksInPath().path)
        XCTAssertEqual(take.directoryURL.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)
        XCTAssertGreaterThanOrEqual(take.duration, 8)
        // Manifests keep whole seconds.
        XCTAssertEqual(take.createdAt.timeIntervalSince1970, launch.addingTimeInterval(-3600).timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(status(of: folder), "undelivered")
        XCTAssertEqual(try note(of: folder), RecordingRecovery.interruptionNote)
        XCTAssertEqual(try contents(), before, "recovery must never move, change or delete the take's files")

        let unanswered = await RecordingRecovery.scan(root: root, createdBefore: launch.addingTimeInterval(600))
        XCTAssertEqual(unanswered, takes, "an unanswered notice comes back at the next launch")

        RecordingRecovery.acknowledge(unanswered)
        XCTAssertEqual(status(of: folder), "interrupted")
        XCTAssertEqual(try note(of: folder), RecordingRecovery.interruptionNote)
        let answered = await RecordingRecovery.scan(root: root, createdBefore: launch.addingTimeInterval(1200))
        XCTAssertTrue(answered.isEmpty, "an answered take is not offered again")
        XCTAssertEqual(try contents(), before)
    }

    func testACutOffHEVCTakeIsOfferedLikeAnyOther() async throws {
        try RecordingMediaFixture.skipWithoutHEVCEncoder()
        let launch = Date()
        let folder = try session(status: "recording", createdAt: launch.addingTimeInterval(-3600))
        let movie = folder.appendingPathComponent("Take.mp4")
        try await writeAbandonedTake(to: movie, codec: .hevc)
        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(takes.first).duration, 8)
        XCTAssertEqual(status(of: folder), "undelivered")
    }

    /// Quit, or a finalization that failed, leaves a movie the user never
    /// got. It is offered like a cut-off take and keeps its own error.
    func testATakeThatNeverReachedTheUserIsOfferedWithItsOwnError() async throws {
        let launch = Date()
        let cause = "The recording encoder did not finish writing in time."
        let folder = try session(status: "undelivered", createdAt: launch.addingTimeInterval(-300), error: cause)
        try FileManager.default.copyItem(at: try await RecordingMediaFixture.mixedMovie(in: scratch),
                                         to: folder.appendingPathComponent("Take.mp4"))
        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertEqual(takes.map { $0.directoryURL.resolvingSymlinksInPath().path }, [folder.resolvingSymlinksInPath().path])
        XCTAssertEqual(status(of: folder), "undelivered")
        XCTAssertEqual(try note(of: folder), cause)
        RecordingRecovery.acknowledge(takes)
        XCTAssertEqual(status(of: folder), "interrupted")
        XCTAssertEqual(try note(of: folder), cause)
        XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.mayOpenMovie, true, "it played, so the library may show it")
    }

    func testOnlySessionsFromEarlierRunsAreConsidered() async throws {
        // Mid-second, like a real launch.
        let launch = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 0.6)
        let movie = try await RecordingMediaFixture.mixedMovie(in: scratch)
        let complete = try session(status: "complete", createdAt: launch.addingTimeInterval(-60))
        let interrupted = try session(status: "interrupted", createdAt: launch.addingTimeInterval(-60))
        // Started by this launch: they may be recording right now. The second
        // one's manifest rounds its start down to before the launch.
        let live = try session(status: "recording", createdAt: launch.addingTimeInterval(2))
        let sameSecond = try session(status: "recording", createdAt: launch.addingTimeInterval(0.3))
        // Ended by this run without reaching the user: the next launch offers it.
        let failedNow = try session(status: "undelivered", createdAt: launch.addingTimeInterval(5))
        let notASession = try session(status: "recording", createdAt: launch.addingTimeInterval(-60), name: "Editor Sources")
        for folder in [complete, interrupted, live, sameSecond, failedNow, notASession] {
            try FileManager.default.copyItem(at: movie, to: folder.appendingPathComponent("Take.mp4"))
        }
        let before = try contents()
        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertTrue(takes.isEmpty)
        XCTAssertEqual(status(of: complete), "complete")
        XCTAssertEqual(status(of: interrupted), "interrupted")
        XCTAssertEqual(status(of: live), "recording", "a take of this launch must never be touched")
        XCTAssertEqual(status(of: sameSecond), "recording", "a take of this launch must never be touched")
        XCTAssertEqual(status(of: failedNow), "undelivered", "a take of this launch must never be touched")
        XCTAssertEqual(status(of: notASession), "recording")
        XCTAssertEqual(try contents(), before)
    }

    func testStaleSessionsWithoutAPlayableMovieAreMarkedButNotOffered() async throws {
        let launch = Date()
        let stale = launch.addingTimeInterval(-60)
        let noMovie = try session(status: "recording", createdAt: stale)
        try Data("pointer data".utf8).write(to: noMovie.appendingPathComponent(CursorTelemetry.filename))
        let damaged = try session(status: "recording", createdAt: stale)
        try Data("not a movie".utf8).write(to: damaged.appendingPathComponent("Take.mp4"))
        let damagedUndelivered = try session(status: "undelivered", createdAt: stale, error: "kept")
        try Data("not a movie".utf8).write(to: damagedUndelivered.appendingPathComponent("Take.mp4"))
        // Names a playable movie outside its own folder: still not offered.
        let escaping = try session(status: "recording", createdAt: stale, filename: "../Take.mp4")
        try FileManager.default.copyItem(at: try await RecordingMediaFixture.mixedMovie(in: scratch),
                                         to: root.appendingPathComponent("Take.mp4"))
        let before = try contents()

        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertTrue(takes.isEmpty)
        for folder in [noMovie, damaged, damagedUndelivered, escaping] {
            XCTAssertEqual(status(of: folder), "interrupted", "a take that does not play is examined once")
            XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.mayOpenMovie, false, "nor does the library open it")
            XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.filename, folder == escaping ? "../Take.mp4" : "Take.mp4")
        }
        XCTAssertEqual(try note(of: damagedUndelivered), "kept")
        XCTAssertEqual(try contents(), before, "an unreadable take is still never deleted")
    }

    /// The scan marks a take before opening its movie, so a movie that takes
    /// the process down is never opened again. A take it can't mark is left
    /// for a later launch rather than opened unguarded.
    func testATakeWhoseManifestCannotBeWrittenIsNotOpened() async throws {
        let launch = Date()
        let folder = try session(status: "recording", createdAt: launch.addingTimeInterval(-60))
        try FileManager.default.copyItem(at: try await RecordingMediaFixture.mixedMovie(in: scratch),
                                         to: folder.appendingPathComponent("Take.mp4"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertTrue(takes.isEmpty)
        XCTAssertEqual(status(of: folder), "recording")
    }

    /// Several takes live in separate folders: selecting their movies opened
    /// one Finder window per take.
    func testShowInFinderOpensOneWindowForSeveralTakes() {
        let takes = (0..<3).map { index in
            let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            return RecordingRecovery.Take(directoryURL: folder, mediaURL: folder.appendingPathComponent("Take \(index).mp4"),
                                          createdAt: Date(timeIntervalSince1970: Double(index)), duration: 1)
        }
        XCTAssertEqual(RecoveredRecordingsNotice.finderSelection(for: [takes[0]]), [takes[0].mediaURL])
        let selection = RecoveredRecordingsNotice.finderSelection(for: takes)
        XCTAssertEqual(selection, takes.map(\.directoryURL))
        XCTAssertEqual(Set(selection.map { $0.deletingLastPathComponent().standardizedFileURL }).count, 1)
    }

    func testTheNewestTakeComesFirstAndNamesTheNotice() async throws {
        let launch = Date()
        let movie = try await RecordingMediaFixture.mixedMovie(in: scratch)
        let older = try session(status: "recording", createdAt: launch.addingTimeInterval(-7200))
        let newer = try session(status: "recording", createdAt: launch.addingTimeInterval(-600))
        for folder in [older, newer] {
            try FileManager.default.copyItem(at: movie, to: folder.appendingPathComponent("Take.mp4"))
        }
        let takes = await RecordingRecovery.scan(root: root, createdBefore: launch)
        XCTAssertEqual(takes.map { $0.directoryURL.resolvingSymlinksInPath().path }, [newer, older].map { $0.resolvingSymlinksInPath().path })
        XCTAssertEqual(try XCTUnwrap(takes.first).duration, 2, accuracy: 0.05)

        let locale = Locale(identifier: "en_US")
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let newest = formatter.string(from: launch.addingTimeInterval(-600))
        let one = try XCTUnwrap(RecoveredRecordingsNotice.message(for: [takes[1]], locale: locale))
        XCTAssertEqual(one, String(format: L("Recovered an unfinished recording from %@."),
                                   formatter.string(from: launch.addingTimeInterval(-7200))))
        let both = try XCTUnwrap(RecoveredRecordingsNotice.message(for: Array(takes.reversed()), locale: locale))
        XCTAssertEqual(both, String(format: L("Recovered %d unfinished recordings. The newest is from %@."), 2, newest))
        XCTAssertNil(RecoveredRecordingsNotice.message(for: [], locale: locale))
    }

    /// The user opened an offered take from the Recordings window, or moved it
    /// to the Trash, while the notice was hidden for a recording. The others
    /// go on waiting: nothing may come up in that recording.
    @MainActor
    func testATakeDealtWithElsewhereLeavesTheNotice() {
        let takes = (0..<2).map { number in
            RecordingRecovery.Take(directoryURL: root.appendingPathComponent("\(number)"), mediaURL: root.appendingPathComponent("\(number)/Take.mp4"),
                                   createdAt: Date(timeIntervalSince1970: Double(number)), duration: 5)
        }
        RecoveredRecordingsNotice.setHidden(true)
        defer {
            takes.forEach { RecoveredRecordingsNotice.withdraw($0.directoryURL) }
            RecoveredRecordingsNotice.setHidden(false)
        }
        RecoveredRecordingsNotice.present(takes)
        XCTAssertEqual(RecoveredRecordingsNotice.offered, takes)
        RecoveredRecordingsNotice.withdraw(takes[0].directoryURL)
        XCTAssertEqual(RecoveredRecordingsNotice.offered, [takes[1]])
        XCTAssertNil(RecoveredRecordingsNotice.panel)
        RecoveredRecordingsNotice.withdraw(root.appendingPathComponent("another take"))
        XCTAssertEqual(RecoveredRecordingsNotice.offered, [takes[1]])
        RecoveredRecordingsNotice.withdraw(takes[1].directoryURL)
        XCTAssertEqual(RecoveredRecordingsNotice.offered, [])
    }

    func testAMissingLibraryFindsNothing() async {
        let takes = await RecordingRecovery.scan(root: root.appendingPathComponent("missing"), createdBefore: Date())
        XCTAssertTrue(takes.isEmpty)
    }
}
