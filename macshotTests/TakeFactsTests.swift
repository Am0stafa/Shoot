import XCTest

/// Lengths, sizes and pictures of the takes on screen, read a few at a time.
@MainActor
final class TakeFactsLoaderTests: XCTestCase {

    /// Reads that wait until the test lets them go.
    private final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [String] = []
        private var gates: [String: DispatchSemaphore] = [:]
        var picture: CGImage?
        var fails: Set<String> = []
        /// Those whose movie isn't even opened.
        var refuses: Set<String> = []

        var names: [String] { lock.withLock { started } }

        private func gate(_ name: String) -> DispatchSemaphore {
            lock.withLock {
                let gate = gates[name] ?? DispatchSemaphore(value: 0)
                gates[name] = gate
                return gate
            }
        }

        func read(_ take: RecordedTake) throws -> TakeFacts {
            lock.withLock { started.append(take.name) }
            gate(take.name).wait()
            if refuses.contains(take.name) { throw TakeFactsLoader.NotOpened() }
            if fails.contains(take.name) { throw CocoaError(.fileReadCorruptFile) }
            return TakeFacts(duration: 5, size: CGSize(width: 64, height: 40), picture: picture)
        }

        func letGo(_ name: String) { gate(name).signal() }
    }

    private func take(_ name: String, state: RecordedTake.State = .ready, byteCount: Int64 = 10) -> RecordedTake {
        var take = RecordedTake(id: name, folder: URL(fileURLWithPath: "/nowhere/\(name)"))
        take.name = name
        take.state = state
        take.version = .init(path: "/nowhere/\(name)/movie.mp4", byteCount: byteCount, modified: .distantPast)
        return take
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("waited for " + what) }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// The user has scrolled to the ones asked for last.
    func testAFewAreReadAtATimeTheLastOnesAskedForFirst() async {
        let reader = Reader()
        let loader = TakeFactsLoader(limit: 2, read: reader.read)
        var delivered: [String] = []
        var requests: [String: UUID?] = [:]
        for name in ["a", "b", "c", "d", "e"] { requests[name] = loader.load(take(name)) { _ in delivered.append(name) } }
        await wait("two reads") { reader.names.count == 2 }
        XCTAssertEqual(Set(reader.names), ["a", "b"])
        loader.cancel(requests["e"]!)
        reader.letGo("a")
        await wait("the third read") { reader.names.count == 3 }
        XCTAssertEqual(reader.names.last, "d", "e has left the screen")
        XCTAssertEqual(delivered, ["a"])
        ["b", "d", "c"].forEach(reader.letGo)
        await wait("the rest") { delivered.count == 4 }
        XCTAssertFalse(delivered.contains("e"))
    }

    func testOnlyMoviesThatMayBeOpenedAreRead() async {
        let reader = Reader()
        let loader = TakeFactsLoader(read: reader.read)
        for state in [RecordedTake.State.recording, .doubtful, .withoutMovie, .unreadable] {
            var answers: [TakeFacts?] = []
            XCTAssertNil(loader.load(take("a", state: state)) { answers.append($0) })
            XCTAssertEqual(answers.count, 1)
        }
        XCTAssertEqual(reader.names, [])
    }

    /// A movie that never comes back would hold up all the others.
    func testAMovieThatIsStuckGivesItsPlaceAway() async {
        let reader = Reader()
        let loader = TakeFactsLoader(limit: 1, patience: 0.05, read: reader.read)
        var delivered: [String] = []
        for name in ["stuck", "next"] { loader.load(take(name)) { _ in delivered.append(name) } }
        await wait("the next one") { reader.names == ["stuck", "next"] }
        reader.letGo("next")
        await wait("its facts") { delivered == ["next"] }
        reader.letGo("stuck")
        await wait("the late facts") { delivered == ["next", "stuck"] }
        loader.load(take("after")) { _ in delivered.append("after") }
        reader.letGo("after")
        await wait("one more") { delivered.last == "after" }
    }

    /// Whenever the window comes forward it asks for everything it misses.
    func testAMovieIsNotReadTwiceAtATime() async {
        let reader = Reader()
        let loader = TakeFactsLoader(limit: 1, patience: 0.05, read: reader.read)
        var delivered: [String] = []
        let first = loader.load(take("stuck")) { _ in delivered.append("asked first") }
        for name in ["next", "stuck", "next"] { loader.load(take(name)) { _ in delivered.append(name) } }
        await wait("the next one") { reader.names == ["stuck", "next"] }
        loader.cancel(first)
        reader.letGo("next")
        await wait("its facts") { delivered == ["next", "next"] }
        loader.load(take("stuck")) { _ in delivered.append("asked last") }
        reader.letGo("stuck")
        await wait("the late facts") { delivered == ["next", "next", "stuck", "asked last"] }
        XCTAssertEqual(reader.names, ["stuck", "next"])
    }

    func testAMovieThatDoesntOpenIsTriedAgainOnlyWhenItChanges() async {
        let reader = Reader()
        reader.fails = ["a"]
        reader.letGo("a")
        let loader = TakeFactsLoader(read: reader.read)
        var answers = 0
        loader.load(take("a")) { XCTAssertNil($0); answers += 1 }
        await wait("the failure") { answers == 1 }
        XCTAssertTrue(loader.hasFailed(take("a")))
        loader.load(take("a")) { XCTAssertNil($0); answers += 1 }
        XCTAssertEqual(answers, 2, "answered at once")
        XCTAssertEqual(reader.names, ["a"])

        reader.fails = []
        reader.letGo("a")
        let changed = take("a", byteCount: 11)
        XCTAssertFalse(loader.hasFailed(changed))
        loader.load(changed) { XCTAssertNotNil($0); answers += 1 }
        await wait("the changed movie") { answers == 3 }
    }

    /// Nothing is known about a movie that wasn't opened, such as when a full
    /// disk doesn't take the note that comes first.
    func testAMovieThatWasntOpenedIsTriedAgainWhenItIsAskedForAgain() async {
        let reader = Reader()
        reader.refuses = ["a"]
        reader.letGo("a")
        let loader = TakeFactsLoader(read: reader.read)
        var answers: [TakeFacts?] = []
        loader.load(take("a")) { answers.append($0) }
        await wait("no facts") { answers.count == 1 }
        XCTAssertNil(answers[0])
        XCTAssertFalse(loader.hasFailed(take("a")))
        XCTAssertNil(RecordingTexts.problem(of: take("a"), movieFailed: loader.hasFailed(take("a"))))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(reader.names, ["a"], "nobody asked again")

        reader.refuses = []
        reader.letGo("a")
        loader.load(take("a")) { answers.append($0) }
        await wait("the facts") { answers.count == 2 }
        XCTAssertEqual(answers[1]?.duration, 5)
        XCTAssertEqual(reader.names, ["a", "a"])
    }

    /// The same with a real movie and a journal that can't write.
    func testWithoutAJournalNoMovieIsCalledUnreadable() async throws {
        let root = try LibraryFixture.root(for: self), place = root.deletingLastPathComponent().appendingPathComponent("Full disk")
        let take = RecordingLibraryScan.take(in: try await TakeFixture(frames: 15, microphone: false, systemAudio: false).write(into: root))
        let broken = RecordingLibraryScan.take(in: try LibraryFixture.take(in: root))
        let notifications = NotificationCenter()
        let journal = TakeReadingJournal(folder: place, root: root, copies: RunningCopies { [] }, notifications: notifications)
        let loader = TakeFactsLoader { try TakeFactsLoader.readNoted($0, journal: journal) }
        func facts(_ take: RecordedTake) async -> TakeFacts? {
            await withCheckedContinuation { continuation in loader.load(take) { continuation.resume(returning: $0) } }
        }
        for take in [take, broken] {
            let nothing = await facts(take)
            XCTAssertNil(nothing)
            XCTAssertFalse(loader.hasFailed(take))
        }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let found = await facts(take), none = await facts(broken)
        XCTAssertEqual(try XCTUnwrap(found).duration, 0.5, accuracy: 0.05)
        XCTAssertNil(none)
        XCTAssertTrue(loader.hasFailed(broken), "this one was opened")

        // Quitting closes the journal, and says nothing about a movie either.
        notifications.post(name: NSApplication.willTerminateNotification, object: nil)
        let late = RecordingLibraryScan.take(in: try LibraryFixture.take(in: root))
        let nothing = await facts(late)
        XCTAssertNil(nothing)
        XCTAssertFalse(loader.hasFailed(late))
    }

    /// Hundreds of takes must not mean hundreds of pictures in memory. Their
    /// numbers stay, so the window's texts do too.
    func testOnlyTheLatestPicturesAreKept() async throws {
        let reader = Reader()
        reader.picture = try XCTUnwrap(ImageProbe.solidImage(width: 4, height: 4).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let loader = TakeFactsLoader(picturesKept: 2, read: reader.read)
        var count = 0
        for name in ["a", "b", "c"] {
            reader.letGo(name)
            loader.load(take(name)) { _ in count += 1 }
            let expected = ["a": 1, "b": 2, "c": 3][name]!
            await wait(name) { count == expected }
        }
        XCTAssertNil(loader.facts(of: take("a"))?.picture)
        XCTAssertEqual(loader.facts(of: take("a"))?.duration, 5)
        XCTAssertNotNil(loader.facts(of: take("b"))?.picture)
        XCTAssertNotNil(loader.facts(of: take("c"))?.picture)
        // Scrolled back to: read once more, and another one goes.
        loader.load(take("b")) { _ in count += 1 }
        XCTAssertEqual(count, 4, "kept, so it comes at once")
        reader.letGo("a")
        loader.load(take("a")) { _ in count += 1 }
        await wait("a again") { count == 5 }
        XCTAssertEqual(reader.names, ["a", "b", "c", "a"])
        XCTAssertNil(loader.facts(of: take("c"))?.picture, "the one seen longest ago")
        XCTAssertNotNil(loader.facts(of: take("b"))?.picture)
    }

    func testAMovieWithoutAPictureIsNotReadAgain() async {
        let reader = Reader()
        reader.letGo("a")
        let loader = TakeFactsLoader(read: reader.read)
        var count = 0
        loader.load(take("a")) { _ in count += 1 }
        await wait("the facts") { count == 1 }
        loader.load(take("a")) { XCTAssertEqual($0?.duration, 5); count += 1 }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(reader.names, ["a"])
    }
}

/// What is read from a real movie.
final class TakeFactsTests: XCTestCase {
    func testLengthSizeAndPictureOfARecording() async throws {
        let root = try LibraryFixture.root(for: self)
        let folder = try await TakeFixture(frames: 60, size: CGSize(width: 640, height: 384), tint: 200).write(into: root)
        let take = RecordingLibraryScan.take(in: folder)
        XCTAssertEqual(take.state, .ready)
        let facts = try TakeFacts.read(XCTUnwrap(take.movie))
        XCTAssertEqual(facts.duration, 2, accuracy: 0.05)
        XCTAssertEqual(facts.size, CGSize(width: 640, height: 384))
        let picture = try XCTUnwrap(facts.picture)
        XCTAssertLessThanOrEqual(picture.width, Int(TakeFacts.pictureSize.width))
        XCTAssertEqual(Double(picture.width) / Double(picture.height), 640 / 384, accuracy: 0.02)
        let corner = try XCTUnwrap(NSBitmapImageRep(cgImage: picture).colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(corner.redComponent, 0.5, "the take's own shade of red")
        XCTAssertThrowsError(try TakeFacts.read(folder.appendingPathComponent("session.plist")))
    }
}

/// A movie that takes macshot down is opened by itself only once.
final class TakeReadingJournalTests: XCTestCase {
    private var root: URL!
    private var place: URL { root.deletingLastPathComponent() }
    /// The other copies of macshot that run.
    private let others = Others()

    private final class Others: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<pid_t> = []
        var running: Set<pid_t> {
            get { lock.withLock { ids } }
            set { lock.withLock { ids = newValue } }
        }
    }

    override func setUpWithError() throws { root = try LibraryFixture.root(for: self) }

    private func journal(_ process: pid_t = 100, notifications: NotificationCenter = NotificationCenter()) -> TakeReadingJournal {
        TakeReadingJournal(root: root, process: process, copies: RunningCopies { [others] in others.running.subtracting([process]) }, notifications: notifications)
    }

    /// Without a process: the one list the first versions had.
    private func list(_ process: pid_t? = 100) -> URL {
        place.appendingPathComponent("recordings-being-read" + (process.map { "-\($0)" } ?? "") + ".plist")
    }

    private func names(_ process: pid_t? = 100) -> [String]? {
        (try? Data(contentsOf: list(process))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String] }
    }

    private func leave(_ names: [String], by process: pid_t?) throws {
        try PropertyListSerialization.data(fromPropertyList: names, format: .xml, options: 0).write(to: list(process))
    }

    private func state(_ folder: URL) -> RecordedTake.State { RecordingLibraryScan.take(in: folder).state }

    func testTheTakeIsOnDiskOnlyWhileItsMovieIsRead() throws {
        let folder = try LibraryFixture.take(in: root), other = try LibraryFixture.take(in: root)
        let reading = journal()
        XCTAssertNil(names())
        let result = try reading.noting(folder) { () -> Int in
            XCTAssertEqual(names(), [folder.lastPathComponent])
            try reading.noting(other) { XCTAssertEqual(names(), [folder, other].map(\.lastPathComponent).sorted()) }
            XCTAssertEqual(names(), [folder.lastPathComponent])
            return 5
        }
        XCTAssertEqual(result, 5)
        XCTAssertNil(names())
        XCTAssertThrowsError(try reading.noting(folder) { throw CocoaError(.fileReadCorruptFile) })
        XCTAssertNil(names(), "an error is an answer: macshot is still there")
        XCTAssertEqual(RecordingSessionStore.manifest(in: folder)?.isPlayable, nil)
    }

    /// Left by a process that is gone, by one that had the same id as this one,
    /// or by a version that had one list for all.
    func testAMovieAnEarlierLaunchWentDownWithIsNotOpenedAgain() throws {
        let fine = try LibraryFixture.take(in: root)
        for process in [99, 100, nil] as [pid_t?] {
            let folder = try LibraryFixture.take(in: root), what = process.map { "process \($0)" } ?? "no process"
            XCTAssertEqual(state(folder), .ready, what)
            try leave([folder.lastPathComponent, "../elsewhere", UUID().uuidString], by: process)
            _ = journal()
            XCTAssertEqual(state(folder), .doubtful, what)
            XCTAssertEqual(state(fine), .ready, what)
            XCTAssertNil(names(process), "settled")
            // The user opened it in Studio, and it plays.
            RecordingSessionStore.noteMovieOpened(folder.appendingPathComponent("Take.mp4"), root: root)
            XCTAssertEqual(state(folder), .ready, what)
        }
    }

    /// "Restart macshot" starts the next copy while the last one still reads.
    func testAnotherCopysMoviesAreLeftAloneUntilItIsGone() throws {
        let theirs = try LibraryFixture.take(in: root), ours = try LibraryFixture.take(in: root), old = try LibraryFixture.take(in: root)
        others.running = [1, 2]
        let outgoing = journal(1)
        try outgoing.noting(theirs) {
            try leave([old.lastPathComponent], by: nil)
            let next = journal(2)
            XCTAssertEqual(state(theirs), .ready, "nothing is wrong with it")
            XCTAssertEqual(names(1), [theirs.lastPathComponent])
            try next.noting(ours) {
                XCTAssertEqual(names(1), [theirs.lastPathComponent])
                XCTAssertEqual(names(2), [ours.lastPathComponent])
                next.settle()
                XCTAssertEqual(names(2), [ours.lastPathComponent], "never its own")
            }
            XCTAssertEqual(state(old), .ready, "whoever wrote it may still run")
            next.close()
            XCTAssertEqual(names(1), [theirs.lastPathComponent])
        }
        XCTAssertNil(names(1))
        XCTAssertEqual(state(theirs), .ready)

        // It goes down later, with a movie open.
        let next = journal(2)
        try leave([theirs.lastPathComponent], by: 1)
        next.settle()
        XCTAssertEqual(state(theirs), .ready)
        others.running = [2]
        next.settle()
        XCTAssertEqual(state(theirs), .doubtful)
        XCTAssertEqual(state(old), .doubtful)
        XCTAssertNil(names(1))
        XCTAssertNil(names(nil))
        XCTAssertEqual(state(ours), .ready)
    }

    /// Process 1 always runs, and is never macshot.
    func testAProcessIdThatNowBelongsToAnotherProgramKeepsNothing() throws {
        let folder = try LibraryFixture.take(in: root)
        try leave([folder.lastPathComponent], by: 1)
        _ = TakeReadingJournal(root: root, copies: .system, notifications: NotificationCenter())
        XCTAssertEqual(state(folder), .doubtful)
        XCTAssertNil(names(1))
    }

    /// Otherwise the movie would be opened again as soon as there is space.
    func testAListStaysUntilWhatItSaysIsWrittenDown() throws {
        let folder = try LibraryFixture.take(in: root)
        try leave([folder.lastPathComponent], by: 99)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let reading = journal()
        XCTAssertEqual(names(99), [folder.lastPathComponent])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        reading.settle()
        XCTAssertEqual(state(folder), .doubtful)
        XCTAssertNil(names(99))
    }

    /// Quitting in the middle of a movie says nothing about it.
    func testQuittingLeavesNothingBehind() throws {
        let folder = try LibraryFixture.take(in: root)
        let notifications = NotificationCenter()
        let reading = journal(notifications: notifications)
        try reading.noting(folder) {
            notifications.post(name: NSApplication.willTerminateNotification, object: nil)
            XCTAssertNil(names())
        }
        XCTAssertThrowsError(try reading.noting(folder) { XCTFail("macshot is quitting") })
        XCTAssertNil(names())
    }

    func testWithoutANoteTheMovieIsNotOpened() throws {
        let folder = try LibraryFixture.take(in: root)
        let reading = TakeReadingJournal(folder: root.appendingPathComponent("no such folder"), root: root)
        XCTAssertThrowsError(try reading.noting(folder) { XCTFail("opened without a note") })
    }
}
