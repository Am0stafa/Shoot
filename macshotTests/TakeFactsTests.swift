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
        let take = RecordingLibraryScan.take(in: folder, launchedAt: Date())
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
    private var journal: URL { root.deletingLastPathComponent().appendingPathComponent("being-read.plist") }

    override func setUpWithError() throws { root = try LibraryFixture.root(for: self) }

    private func names() -> [String]? {
        (try? Data(contentsOf: journal)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String] }
    }

    func testTheTakeIsOnDiskOnlyWhileItsMovieIsRead() throws {
        let folder = try LibraryFixture.take(in: root), other = try LibraryFixture.take(in: root)
        let reading = TakeReadingJournal(url: journal, root: root)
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

    func testAMovieAnEarlierLaunchWentDownWithIsNotOpenedAgain() throws {
        let folder = try LibraryFixture.take(in: root), fine = try LibraryFixture.take(in: root)
        XCTAssertEqual(RecordingLibraryScan.take(in: folder, launchedAt: Date()).state, .ready)
        try PropertyListSerialization.data(fromPropertyList: [folder.lastPathComponent, "../elsewhere", UUID().uuidString], format: .xml, options: 0).write(to: journal)
        _ = TakeReadingJournal(url: journal, root: root)
        XCTAssertEqual(RecordingLibraryScan.take(in: folder, launchedAt: Date()).state, .doubtful)
        XCTAssertEqual(RecordingLibraryScan.take(in: fine, launchedAt: Date()).state, .ready)
        XCTAssertNil(names(), "settled")
        // The user opened it in Studio, and it plays.
        RecordingSessionStore.noteMovieOpened(folder.appendingPathComponent("Take.mp4"), root: root)
        XCTAssertEqual(RecordingLibraryScan.take(in: folder, launchedAt: Date()).state, .ready)
    }

    /// Quitting in the middle of a movie says nothing about it.
    func testQuittingLeavesNothingBehind() throws {
        let folder = try LibraryFixture.take(in: root)
        let notifications = NotificationCenter()
        let reading = TakeReadingJournal(url: journal, root: root, notifications: notifications)
        try reading.noting(folder) {
            notifications.post(name: NSApplication.willTerminateNotification, object: nil)
            XCTAssertNil(names())
        }
        XCTAssertThrowsError(try reading.noting(folder) { XCTFail("macshot is quitting") })
        XCTAssertNil(names())
    }

    func testWithoutANoteTheMovieIsNotOpened() throws {
        let folder = try LibraryFixture.take(in: root)
        let reading = TakeReadingJournal(url: root.appendingPathComponent("no such folder/being-read.plist"), root: root)
        XCTAssertThrowsError(try reading.noting(folder) { XCTFail("opened without a note") })
    }
}
