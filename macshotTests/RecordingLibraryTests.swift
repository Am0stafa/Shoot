import XCTest

/// A take's folder with files that hold anything but video: enough for what
/// the library reads by itself.
enum LibraryFixture {
    /// - Parameters:
    ///   - fields: What its manifest says beyond (or instead of) the usual.
    ///   - manifest: Whether it has one.
    ///   - files: Their sizes in bytes, by path in the folder.
    @discardableResult
    static func take(in root: URL, name: String = "Take", createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
                     status: String = RecordingSessionStore.Status.complete, fields: [String: Any] = [:], manifest: Bool = true,
                     files: [String: Int]? = nil) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, count) in files ?? ["\(name).mp4": 1000] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: count).write(to: file)
        }
        guard manifest else { return folder }
        let usual: [String: Any] = ["version": 1, "createdAt": createdAt, "filename": name + ".mp4", "status": status]
        try PropertyListSerialization.data(fromPropertyList: usual.merging(fields) { $1 }, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        return folder
    }

    /// A folder for a library that goes when the test is over.
    static func root(for test: XCTestCase) throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return root
    }
}

/// What the Recordings window lists, read from the folders alone.
final class RecordingLibraryScanTests: XCTestCase {
    private func pointer(hidden: Bool) throws -> Data {
        try CursorTelemetry.encodeHeader(TakeFixture().header(hidden: hidden))
    }

    func testTakesAreListedNewestFirstWithWhatTheirFoldersHold() throws {
        let root = try LibraryFixture.root(for: self)
        let old = try LibraryFixture.take(in: root, name: "Old", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let rich = try LibraryFixture.take(in: root, name: "Rich", createdAt: Date(timeIntervalSince1970: 1_700_000_200), fields: ["name": "Demo for the team"],
                                           files: ["Rich.mp4": 5000, "camera.mp4": 700, "Rich.project.json": 30, "markers.json": 20])
        try pointer(hidden: true).write(to: rich.appendingPathComponent("cursor.mstl"))
        let plain = try LibraryFixture.take(in: root, name: "Plain", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        try pointer(hidden: false).write(to: plain.appendingPathComponent("cursor.mstl"))

        let takes = try RecordingLibraryScan.takes(in: root)
        XCTAssertEqual(takes.map(\.id), [rich, plain, old].map(\.lastPathComponent))
        XCTAssertEqual(takes.map(\.name), ["Demo for the team", "Plain", "Old"])
        XCTAssertEqual(takes.map(\.isNamed), [true, false, false])
        XCTAssertEqual(takes.map(\.state), [.ready, .ready, .ready])
        XCTAssertEqual(takes.map(\.hasWebcam), [true, false, false])
        XCTAssertEqual(takes.map(\.hasMarkers), [true, false, false])
        XCTAssertEqual(takes.map(\.hasEdits), [true, false, false])
        XCTAssertEqual(takes.map(\.pointer), [.editable, .inPicture, .none])
        XCTAssertEqual(takes[2].createdAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(takes[0].movie?.lastPathComponent, "Rich.mp4")
        XCTAssertNotNil(takes[0].editedAt)
    }

    /// Of a joined take the header says "not hidden" as soon as one part shows
    /// the pointer, but the others can still be restyled.
    func testAJoinedTakeWithOneEditablePointerCountsAsEditable() throws {
        let root = try LibraryFixture.root(for: self)
        let folder = try LibraryFixture.take(in: root)
        var header = TakeFixture().header(hidden: false)
        header.parts = [.init(start: 0, cursorHiddenInVideo: false, overlaysInTelemetry: false, pixelsPerPoint: nil),
                        .init(start: 2, cursorHiddenInVideo: true, overlaysInTelemetry: true, pixelsPerPoint: nil)]
        try CursorTelemetry.encodeHeader(header).write(to: folder.appendingPathComponent("cursor.mstl"))
        XCTAssertEqual(RecordingLibraryScan.take(in: folder).pointer, .editable)
    }

    func testSizeCountsEverythingButStudiosCopyOfTheMovie() throws {
        let root = try LibraryFixture.root(for: self)
        let folder = try LibraryFixture.take(in: root, files: [
            "Take.mp4": 5000, "camera.mp4": 700, "Imported/logo.png": 60,
            // The working copy shares its space with the movie.
            "Editor Sources/A/Take.mp4": 5000,
            // What Save replaced, kept as a backup.
            "Editor Sources/B/Take.mp4": 4000,
        ])
        let manifest = try Data(contentsOf: folder.appendingPathComponent("session.plist")).count
        XCTAssertEqual(RecordingLibraryScan.take(in: folder).byteCount, Int64(5000 + 700 + 60 + 4000 + manifest))
    }

    /// Merging the audio of a take leaves a second movie beside the first, and
    /// its edits are in that one's project.
    func testTheMovieThatWasEditedIsTheOneToOpen() throws {
        let root = try LibraryFixture.root(for: self)
        let folder = try LibraryFixture.take(in: root, files: ["Take.mp4": 5000, "Take (mixed).mp4": 4000, "Take (mixed).project.json": 30])
        let take = RecordingLibraryScan.take(in: folder)
        XCTAssertEqual(take.movie?.lastPathComponent, "Take.mp4", "what was recorded")
        XCTAssertEqual(take.movieToOpen?.lastPathComponent, "Take (mixed).mp4")
        XCTAssertTrue(take.hasEdits)
        XCTAssertEqual(take.name, "Take")
    }

    /// macshot opens a movie by itself only when it has reason to believe that
    /// it opens.
    func testOnlyMoviesKnownToOpenAreReady() throws {
        let root = try LibraryFixture.root(for: self)
        typealias Status = RecordingSessionStore.Status
        func state(_ status: String = Status.complete, fields: [String: Any] = [:], manifest: Bool = true, files: [String: Int]? = nil) throws -> RecordedTake.State {
            RecordingLibraryScan.take(in: try LibraryFixture.take(in: root, status: status, fields: fields, manifest: manifest, files: files)).state
        }
        XCTAssertEqual(try state(), .ready)
        XCTAssertEqual(try state(Status.undelivered), .ready)
        XCTAssertEqual(try state(Status.interrupted, fields: ["playable": true]), .ready)
        XCTAssertEqual(try state(Status.recording, fields: ["process": Int(getpid())]), .doubtful, "this process records nothing")
        XCTAssertEqual(try state(Status.interrupted), .doubtful, "cut off, and it hasn't opened since")
        XCTAssertEqual(try state(fields: ["playable": false]), .doubtful, "macshot went down while reading it")
        XCTAssertEqual(try state(manifest: false), .doubtful, "nothing says how it ended")
        XCTAssertEqual(try state(files: ["Renamed.mp4": 5]), .doubtful, "not the movie the manifest speaks of")
        XCTAssertEqual(try state(files: [:]), .withoutMovie)
        XCTAssertEqual(try state(files: ["camera.mp4": 5]), .withoutMovie, "a webcam file is not the take")
    }

    /// What a manifest says can be out of date: its last change may not have
    /// reached a full disk, or its macshot may be gone.
    func testOnlyATakeThatIsReallyRecordedSaysSo() throws {
        let root = try LibraryFixture.root(for: self)
        let store = try RecordingSessionStore(filename: "Take", root: root)
        XCTAssertEqual(RecordingLibraryScan.take(in: store.directoryURL).state, .recording)
        try Data("movie".utf8).write(to: store.mediaURL)
        store.close(status: RecordingSessionStore.Status.complete, error: nil)
        XCTAssertEqual(RecordingLibraryScan.take(in: store.directoryURL).state, .ready)

        // "Restart macshot": the copy that is on its way out ends its take.
        let folder = try LibraryFixture.take(in: root, status: RecordingSessionStore.Status.recording, fields: ["process": 4711])
        XCTAssertEqual(RecordingLibraryScan.take(in: folder, copies: RunningCopies { [4711] }).state, .recording)
        XCTAssertEqual(RecordingLibraryScan.take(in: folder, copies: RunningCopies { [815] }).state, .doubtful)
        XCTAssertTrue(RecordingLibraryScan.take(in: folder, copies: RunningCopies { [] }).canOpen)
        let nothing = try LibraryFixture.take(in: root, status: RecordingSessionStore.Status.recording, fields: ["process": 4711], files: [:])
        XCTAssertEqual(RecordingLibraryScan.take(in: nothing, copies: RunningCopies { [] }).state, .withoutMovie)
    }

    func testATakeWithoutAManifestIsNamedAfterItsMovieAndDatedByItsFolder() throws {
        let root = try LibraryFixture.root(for: self)
        let folder = try LibraryFixture.take(in: root, manifest: false, files: ["Lost.mp4": 5000, "small.mp4": 10])
        let take = RecordingLibraryScan.take(in: folder)
        XCTAssertEqual(take.name, "Lost")
        XCTAssertEqual(try XCTUnwrap(take.createdAt).timeIntervalSinceNow, 0, accuracy: 60)
    }

    /// Hidden silently, a folder that can't be read would look deleted.
    func testAFolderThatCantBeReadIsListedAsSuch() throws {
        let root = try LibraryFixture.root(for: self)
        let locked = try LibraryFixture.take(in: root)
        try LibraryFixture.take(in: root, name: "Fine")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let takes = try RecordingLibraryScan.takes(in: root)
        XCTAssertEqual(takes.count, 2)
        let take = try XCTUnwrap(takes.first { $0.id == locked.lastPathComponent })
        XCTAssertEqual(take.state, .unreadable)
        XCTAssertFalse(take.canOpen)
    }

    func testOnlyTakesAreListed() throws {
        let root = try LibraryFixture.root(for: self)
        let take = try LibraryFixture.take(in: root)
        let elsewhere = try LibraryFixture.take(in: root.deletingLastPathComponent().appendingPathComponent("Elsewhere"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("My folder"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent(UUID().uuidString))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(UUID().uuidString), withDestinationURL: elsewhere)
        XCTAssertEqual(try RecordingLibraryScan.takes(in: root).map(\.id), [take.lastPathComponent])
    }

    func testAMissingLibraryIsEmptyAndOneThatCantBeReadIsAProblem() throws {
        let root = try LibraryFixture.root(for: self)
        XCTAssertEqual(try RecordingLibraryScan.takes(in: root.appendingPathComponent("Never made")), [])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        XCTAssertThrowsError(try RecordingLibraryScan.takes(in: root))
    }
}

/// Finding takes by name and date.
final class TakeSearchTests: XCTestCase {
    /// Tuesday, 22 December 2026, 14:05 in Berlin.
    private let date = ISO8601DateFormatter().date(from: "2026-12-22T13:05:00Z")!
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private func finds(_ query: String, name: String = "Checkout démo", _ language: String = "en_GB") -> Bool {
        TakeSearch(query, locale: Locale(identifier: language), timeZone: berlin).matches(name: name, date: date)
    }

    func testByNameWhereverTheWordsAre() {
        for query in ["", "  ", "check", "DEMO", "demo checkout", "out"] { XCTAssertTrue(finds(query), query) }
        for query in ["checkin", "demo login"] { XCTAssertFalse(finds(query), query) }
    }

    func testByDateHoweverItIsWritten() {
        for query in ["22 december", "december 2026", "dec", "tuesday", "tue", "22 dec demo", "2026-12-22", "2026-12", "22/12/2026", "14:05"] {
            XCTAssertTrue(finds(query), query)
        }
        for query in ["23 december", "wednesday", "2025", "2026-11", "ecember"] { XCTAssertFalse(finds(query), query) }
        XCTAssertFalse(finds("6"), "the end of 2026 is no date")
        XCTAssertTrue(finds("dienstag dezember", "de_DE"))
        XCTAssertTrue(finds("12月22日", "ja_JP"))
        XCTAssertTrue(finds("22日", "ja_JP"), "written without spaces")
    }

    func testTodayAndYesterday() {
        let search = TakeSearch("yesterday", locale: Locale(identifier: "en_US"))
        XCTAssertTrue(search.matches(name: "Take", date: Calendar.current.date(byAdding: .day, value: -1, to: Date())))
        XCTAssertFalse(search.matches(name: "Take", date: Date()))
        XCTAssertTrue(TakeSearch("today", locale: Locale(identifier: "en_US")).matches(name: "Take", date: Date()))
    }

    func testATakeWithoutADateIsStillFoundByName() {
        XCTAssertTrue(TakeSearch("take").matches(name: "Take", date: nil))
        XCTAssertFalse(TakeSearch("2026").matches(name: "Take", date: nil))
    }
}

/// The list behind the window, which follows the folder.
@MainActor
final class RecordingLibraryTests: XCTestCase {

    func testTheListFollowsTheFolder() async throws {
        let root = try LibraryFixture.root(for: self)
        let first = try LibraryFixture.take(in: root)
        let library = RecordingLibrary(root: root)
        XCTAssertFalse(library.isLoaded)
        var changes = 0
        library.onChange = { changes += 1 }
        await library.refreshed()
        XCTAssertTrue(library.isLoaded)
        XCTAssertEqual(library.takes.map(\.id), [first.lastPathComponent])
        XCTAssertEqual(library.byteCount, library.takes[0].byteCount)
        XCTAssertEqual(changes, 1)
        await library.refreshed()
        XCTAssertEqual(changes, 1, "nothing new")

        try FileManager.default.removeItem(at: first)
        await library.refreshed()
        XCTAssertEqual(library.takes, [])
        XCTAssertEqual(changes, 2)
    }

    /// The list a folder had before would lie.
    func testAFolderThatCantBeReadAnyMoreShowsWhyInsteadOfTheOldList() async throws {
        let root = try LibraryFixture.root(for: self)
        try LibraryFixture.take(in: root)
        let library = RecordingLibrary(root: root)
        await library.refreshed()
        XCTAssertEqual(library.takes.count, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        await library.refreshed()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertEqual(library.takes, [])
        XCTAssertNotNil(library.problem)
        await library.refreshed()
        XCTAssertEqual(library.takes.count, 1)
        XCTAssertNil(library.problem)
    }

    /// A take that ends while the window is open, and one renamed elsewhere.
    func testChangesInTheFolderAreNoticedWhileTheWindowIsOpen() async throws {
        let root = try LibraryFixture.root(for: self)
        let library = RecordingLibrary(root: root)
        library.start()
        defer { library.stop() }
        await library.refreshed()
        func wait(_ what: String, until condition: @escaping () -> Bool) async {
            let done = expectation(description: what)
            library.onChange = { if condition() { done.fulfill(); library.onChange = {} } }
            if condition() { done.fulfill(); library.onChange = {} }
            await fulfillment(of: [done], timeout: 30)
        }
        let take = try LibraryFixture.take(in: root)
        await wait("a new take") { library.takes.map(\.id) == [take.lastPathComponent] && library.takes[0].state == .ready }
        try RecordingSessionStore.setName("Renamed", in: take)
        await wait("a new name") { library.takes.first?.name == "Renamed" }
    }
}
