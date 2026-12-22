import AppKit
import Quartz
import XCTest

/// The Recordings window without a screen: it is never ordered in, and its
/// questions, its editors and its Trash are answered here.
@MainActor
final class RecordingsWindowTests: XCTestCase {
    private var root: URL!
    private var library: RecordingLibrary!
    private var controller: RecordingsWindowController!
    private var opened: [String] = []
    private var trashed: [String] = []
    private var alerts: [NSAlert] = []
    private var answer = NSApplication.ModalResponse.alertFirstButtonReturn

    override func setUp() async throws {
        _ = NSApplication.shared
        root = try LibraryFixture.root(for: self)
        library = RecordingLibrary(root: root)
        // Every take is 90 seconds long, whatever its file holds.
        controller = RecordingsWindowController(library: library, loader: TakeFactsLoader { _ in
            TakeFacts(duration: 90, size: CGSize(width: 1920, height: 1080), picture: nil)
        })
        controller.openEditor = { [unowned self] in self.opened.append($0.lastPathComponent) }
        controller.trash = { [unowned self] folder in
            self.trashed.append(folder.lastPathComponent)
            try FileManager.default.removeItem(at: folder)
            return nil
        }
        controller.present = { [unowned self] alert, reply in
            self.alerts.append(alert)
            reply(self.answer)
        }
        controller.window.contentView?.layoutSubtreeIfNeeded()
    }

    override func tearDown() async throws {
        controller = nil
        library = nil
    }

    @discardableResult
    private func take(_ name: String, day: Double, status: String = RecordingSessionStore.Status.complete, fields: [String: Any] = [:],
                      files: [String: Int]? = nil) throws -> String {
        try LibraryFixture.take(in: root, name: name, createdAt: Date(timeIntervalSince1970: 1_700_000_000 + day * 86_400), status: status,
                                fields: fields, files: files).lastPathComponent
    }

    private func names() -> [String] {
        let grid = controller.view.grid
        return (0..<grid.numberOfItems(inSection: 0)).compactMap { index in
            (grid.dataSource?.collectionView(grid, itemForRepresentedObjectAt: IndexPath(item: index, section: 0)) as? RecordingCardItem)?.card.take?.name
        }
    }

    private func press(_ keyCode: UInt16, _ characters: String = "") {
        controller.view.grid.keyDown(with: TestKeyEvent.keyDown(characters: characters, keyCode: keyCode))
    }

    // MARK: What is shown

    func testTheNewestIsFirstAndTheTotalIsOnTop() async throws {
        try take("Older", day: 1)
        try take("Newer", day: 2)
        await library.refreshed()
        XCTAssertEqual(names(), ["Newer", "Older"])
        XCTAssertEqual(controller.view.summaryText, "2 recordings  ·  " + RecordingTexts.bytes(library.byteCount))
        XCTAssertNil(controller.view.messageText)
    }

    func testSearchingShowsWhatWasFoundAndHowMany() async throws {
        try take("Checkout", day: 1)
        try take("Login", day: 2)
        try take("Login again", day: 3)
        await library.refreshed()
        controller.view.searchField.stringValue = "login"
        controller.view.onSearch()
        XCTAssertEqual(names(), ["Login again", "Login"])
        XCTAssertEqual(controller.view.summaryText, "2 of 3 recordings")
        controller.view.searchField.stringValue = "nothing like it"
        controller.view.onSearch()
        XCTAssertEqual(names(), [])
        XCTAssertEqual(controller.view.messageText, L("No recording with that name or date"))
        controller.view.searchField.stringValue = ""
        controller.view.onSearch()
        XCTAssertEqual(names().count, 3)
    }

    func testAnEmptyLibraryAndOneThatCantBeReadSaySo() async throws {
        XCTAssertNil(controller.view.messageText, "nothing is known yet")
        await library.refreshed()
        XCTAssertEqual(controller.view.messageText, L("No recordings yet"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        await library.refreshed()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertTrue(try XCTUnwrap(controller.view.messageText).hasPrefix("The recordings folder can't be read"))
    }

    /// A take that ends while others are selected must not change which.
    func testTheSelectionStaysWithItsTakes() async throws {
        let old = try take("Old", day: 1)
        try take("Middle", day: 2)
        await library.refreshed()
        controller.view.select([old])
        try take("New", day: 3)
        await library.refreshed()
        XCTAssertEqual(names(), ["New", "Middle", "Old"])
        XCTAssertEqual(controller.view.selectedIDs, [old])
        try FileManager.default.removeItem(at: root.appendingPathComponent(old))
        await library.refreshed()
        XCTAssertEqual(controller.view.selectedIDs, [])
        XCTAssertFalse(controller.view.trashButton.isEnabled)
    }

    func testCardsFillTheRowAtEveryWidth() {
        for width in stride(from: CGFloat(300), through: 2400, by: 7) {
            let card = RecordingsView.cardWidth(inWidth: width)
            XCTAssertGreaterThanOrEqual(card, 196)
            let columns = ((width - 40 + 14) / (card + 14)).rounded(.down)
            XCTAssertLessThanOrEqual(columns * card + (columns - 1) * 14, width - 40)
            if width > 440 { XCTAssertGreaterThan(columns * card + (columns - 1) * 14, width - 40 - columns, "no room is left over at \(width)") }
        }
    }

    // MARK: Keys

    func testReturnOpensAndArrowsStartWithTheFirst() async throws {
        try take("Older", day: 1)
        let newer = try take("Newer", day: 2)
        await library.refreshed()
        press(124)
        XCTAssertEqual(controller.view.selectedIDs, [newer])
        press(36, "\r")
        XCTAssertEqual(opened, ["Newer.mp4"])
        XCTAssertEqual(alerts.count, 0)
    }

    /// The Delete key is easy to hit, so it always asks.
    func testDeleteAsksBeforeATakeGoesToTheTrash() async throws {
        let id = try take("Take", day: 1)
        await library.refreshed()
        controller.view.select([id])
        answer = .alertSecondButtonReturn
        press(51)
        XCTAssertEqual(alerts.map(\.messageText), ["Move \"Take\" to the Trash?"])
        XCTAssertEqual(trashed, [])
        answer = .alertFirstButtonReturn
        press(51)
        XCTAssertEqual(trashed, [id])
    }

    func testCommandFGoesToTheSearchFieldAndDownBackToTheCards() async throws {
        let id = try take("Take", day: 1)
        await library.refreshed()
        let window = controller.window
        XCTAssertTrue(window.performKeyEquivalent(with: TestKeyEvent.keyDown(characters: "f", keyCode: TestKeyEvent.Code.f, modifiers: .command)))
        XCTAssertNotNil(controller.view.searchField.currentEditor(), "typing goes into the search field")
        XCTAssertTrue(controller.view.control(controller.view.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(window.firstResponder === controller.view.grid)
        XCTAssertEqual(controller.view.selectedIDs, [id])
    }

    // MARK: Trash

    func testOnePlainTakeGoesWithoutAQuestionAndOthersAskFirst() async throws {
        let plain = try take("Plain", day: 1), edited = try take("Edited", day: 2, files: ["Edited.mp4": 5, "Edited.project.json": 3])
        let others = try [take("A", day: 3), take("B", day: 4)]
        await library.refreshed()
        controller.view.select([plain])
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(alerts.count, 0)
        XCTAssertEqual(trashed, [plain])
        await library.refreshed()
        XCTAssertEqual(names(), ["B", "A", "Edited"])

        controller.view.select([edited])
        controller.view.trashButton.performClick(nil)
        XCTAssertTrue(alerts.last?.informativeText.contains(L("Its edits go with it.")) == true)
        controller.view.select(others)
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertEqual(alerts.last?.messageText, "Move 2 recordings to the Trash?")
        XCTAssertEqual(Set(trashed), Set([plain, edited] + others))
    }

    func testARefusalNamesTheTakeAndTheReasonAndMovesTheOthers() async throws {
        let busy = try take("Busy", day: 1), free = try take("Free", day: 2)
        await library.refreshed()
        let hold = ScratchHold(folder: root.appendingPathComponent(busy))
        controller.view.select([busy])
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(alerts.map(\.messageText), ["\"Busy\" was not moved to the Trash"])
        XCTAssertEqual(alerts[0].informativeText, RecordingTexts.reason(.copying))
        controller.view.select([busy, free])
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(alerts.count, 3, "the question, then the refusal")
        XCTAssertEqual(trashed, [free])
        await library.refreshed()
        XCTAssertEqual(names(), ["Busy"])
        withExtendedLifetime(hold) {}
    }

    func testATakeTheTrashDoesntTakeStaysListed() async throws {
        let id = try take("Take", day: 1)
        await library.refreshed()
        controller.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        controller.view.select([id])
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(alerts.map(\.messageText), ["\"Take\" was not moved to the Trash"])
        await library.refreshed()
        XCTAssertEqual(names(), ["Take"])
    }

    func testEveryTakeThatStaysIsNamedWithItsOwnReason() async throws {
        let busy = try take("Busy", day: 1), stuck = try take("Stuck", day: 2), free = try take("Free", day: 3)
        await library.refreshed()
        let hold = ScratchHold(folder: root.appendingPathComponent(busy))
        let move = try XCTUnwrap(controller.trash)
        controller.trash = { folder in
            guard folder.lastPathComponent != stuck else { throw CocoaError(.fileWriteNoPermission) }
            return try move(folder)
        }
        controller.view.select([busy, stuck, free])
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(trashed, [free])
        XCTAssertEqual(alerts.last?.messageText, "2 recordings were not moved to the Trash")
        XCTAssertEqual(alerts.last?.informativeText,
                       "Stuck: " + CocoaError(.fileWriteNoPermission).localizedDescription + "\nBusy: " + RecordingTexts.reason(.copying))
        withExtendedLifetime(hold) {}
    }

    // MARK: Opening

    func testATakeThatWasCutOffAsksBeforeItOpens() async throws {
        let id = try take("Cut off", day: 1, status: RecordingSessionStore.Status.interrupted)
        await library.refreshed()
        controller.view.select([id])
        answer = .alertSecondButtonReturn
        press(36, "\r")
        XCTAssertEqual(alerts.map(\.messageText), ["Open \"Cut off\"?"])
        XCTAssertEqual(opened, [])
        answer = .alertFirstButtonReturn
        press(36, "\r")
        XCTAssertEqual(opened, ["Cut off.mp4"])
    }

    /// A full disk takes neither the end of its manifest nor any other change,
    /// so nothing in the folder tells the window. Nobody watches it here.
    func testATakeThatEndsOnAFullDiskDoesntStayBeingRecorded() async throws {
        let store = try RecordingSessionStore(filename: "Take", root: root), folder = store.directoryURL
        try Data(repeating: 7, count: 1000).write(to: store.mediaURL)
        await library.refreshed()
        XCTAssertEqual(library.takes.map(\.state), [.recording])
        XCTAssertFalse(library.takes[0].canOpen)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        store.close(status: RecordingSessionStore.Status.complete, error: nil)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while library.takes.map(\.state) == [.recording], ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(library.takes.map(\.state), [.doubtful])
        controller.view.select([folder.lastPathComponent])
        press(36, "\r")
        XCTAssertEqual(alerts.map(\.messageText), ["Open \"Take\"?"], "like one that was cut off")
        XCTAssertEqual(opened, ["Take.mp4"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        controller.view.trashButton.performClick(nil)
        XCTAssertEqual(trashed, [folder.lastPathComponent])
    }

    /// While a disk is full macshot can't note which movie it opens, so it
    /// opens none. The takes are the same afterwards: only the window can ask.
    func testMoviesThatWereNotOpenedAreTriedAgainWhenTheWindowComesForward() async throws {
        final class Disk: @unchecked Sendable {
            private let lock = NSLock()
            private var full = true, count = 0
            var looks: Int { lock.withLock { count } }
            func clear() { lock.withLock { full = false } }
            func isFull() -> Bool { lock.withLock { count += 1; return full } }
        }
        let disk = Disk(), facts = TakeFacts(duration: 90, size: CGSize(width: 1920, height: 1080), picture: nil)
        controller = RecordingsWindowController(library: library, loader: TakeFactsLoader { _ in
            if disk.isFull() { throw TakeFactsLoader.NotOpened() }
            return facts
        })
        controller.window.contentView?.layoutSubtreeIfNeeded()
        try take("Take", day: 1)
        await library.refreshed()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(controller.view.grid.visibleItems().first as? RecordingCardItem).card
        func shows(_ facts: TakeFacts?) async throws -> Bool {
            let text = RecordingTexts.description(of: library.takes[0], facts: facts, movieFailed: false)
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while card.toolTip != text, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
            return card.toolTip == text
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while disk.looks == 0, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let isPlain = try await shows(nil)
        XCTAssertTrue(isPlain, "nothing is said about the movie")
        XCTAssertEqual(disk.looks, 1, "and nobody asks over and over")
        disk.clear()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        let isRead = try await shows(facts)
        XCTAssertTrue(isRead)
    }

    func testSeveralWithOneThatWasCutOffAskOnce() async throws {
        let ids = try [take("Fine", day: 1), take("Cut off", day: 2, status: RecordingSessionStore.Status.interrupted)]
        await library.refreshed()
        controller.view.select(ids)
        answer = .alertSecondButtonReturn
        press(36, "\r")
        XCTAssertEqual(alerts.map(\.messageText), ["Open 2 recordings?"])
        XCTAssertEqual(opened, [])
        answer = .alertFirstButtonReturn
        press(36, "\r")
        XCTAssertEqual(Set(opened), ["Fine.mp4", "Cut off.mp4"])
    }

    /// Opening it is an answer to the notice that offers it at every launch.
    func testOpeningATakeThatIsOnOfferAnswersTheOffer() async throws {
        let id = try take("Offered", day: 1, status: RecordingSessionStore.Status.undelivered, fields: ["playable": true])
        await library.refreshed()
        controller.view.select([id])
        press(36, "\r")
        XCTAssertEqual(opened, ["Offered.mp4"])
        let folder = root.appendingPathComponent(id), deadline = ProcessInfo.processInfo.systemUptime + 10
        while RecordingSessionStore.manifest(in: folder)?.status != RecordingSessionStore.Status.interrupted {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("still on offer") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testManyTakesAskBeforeTheyOpen() async throws {
        let ids = try (0..<6).map { try take("Take \($0)", day: Double($0)) }
        await library.refreshed()
        controller.view.select(ids)
        answer = .alertSecondButtonReturn
        press(36, "\r")
        XCTAssertEqual(alerts.map(\.messageText), ["Open 6 recordings?"])
        XCTAssertEqual(opened, [])
        controller.view.select(Array(ids.prefix(2)))
        press(36, "\r")
        XCTAssertEqual(Set(opened), ["Take 0.mp4", "Take 1.mp4"])
    }

    // MARK: Names

    func testRenamingKeepsTheFilesAndAnEmptyNameGoesBack() async throws {
        let id = try take("Take", day: 1), folder = root.appendingPathComponent(id)
        await library.refreshed()
        controller.view.select([id])
        func rename(to name: String) async {
            controller.present = { alert, reply in
                (alert.accessoryView as? NSTextField)?.stringValue = name
                reply(.alertFirstButtonReturn)
            }
            press(120)
            await library.refreshed()
        }
        await rename(to: "Demo: checkout/login")
        XCTAssertEqual(names(), ["Demo: checkout/login"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Take.mp4").path))
        await rename(to: "  ")
        XCTAssertEqual(names(), ["Take"])
    }

    /// Rename and Return without typing isn't naming it: the clean-up would
    /// spare it from then on.
    func testANameThatWasntChangedIsNotGiven() async throws {
        let id = try take("Take", day: 1)
        await library.refreshed()
        controller.view.select([id])
        press(120)
        XCTAssertEqual(alerts.map(\.messageText), [L("Rename Recording")])
        await library.refreshed()
        XCTAssertEqual(library.takes.map(\.isNamed), [false])
    }

    // MARK: Quick Look

    /// It asks the window what to show: the first selected take that has a
    /// video, and nothing any more once it turned to another window.
    func testQuickLookShowsTheSelectedTake() async throws {
        let demo = try take("Demo", day: 1), noVideo = try take("No video", day: 2, files: ["camera.mp4": 5])
        await library.refreshed()
        controller.view.select([noVideo, demo])
        XCTAssertEqual(controller.numberOfPreviewItems(in: nil), 0, "it isn't open")
        controller.window.onPreview(true)
        XCTAssertEqual(controller.numberOfPreviewItems(in: nil), 1)
        XCTAssertEqual(controller.previewPanel(nil, previewItemAt: 0)?.previewItemURL?.pathComponents.suffix(2), [demo, "Demo.mp4"])
        controller.window.onPreview(false)
        XCTAssertEqual(controller.numberOfPreviewItems(in: nil), 0)

        controller.view.select([noVideo])
        let item = NSMenuItem(title: "", action: Selector(("togglePreview:")), keyEquivalent: "")
        XCTAssertFalse(controller.validateMenuItem(item))
        controller.view.select([noVideo, demo])
        XCTAssertTrue(controller.validateMenuItem(item))
    }

    // MARK: Joining

    /// The list may have it before the join says that it is done.
    func testANewTakeIsSelectedWhetherItIsListedYetOrNot() async throws {
        try take("Other", day: 5)
        let listed = try take("Take (joined)", day: 1)
        await library.refreshed()
        controller.view.searchField.stringValue = "other"
        controller.view.onSearch()
        XCTAssertEqual(names(), ["Other"])
        controller.reveal(root.appendingPathComponent(listed))
        XCTAssertEqual(names(), ["Other", "Take (joined)"])
        XCTAssertEqual(controller.view.selectedIDs, [listed])
        XCTAssertEqual(controller.view.searchField.stringValue, "")

        let new = try take("Newer (joined)", day: 6)
        controller.reveal(root.appendingPathComponent(new))
        await library.refreshed()
        XCTAssertEqual(controller.view.selectedIDs, [new])
    }

    func testTakesThatCantBeJoinedAreNamedWithTheReason() async throws {
        let good = try take("Good", day: 1), cutOff = try take("Cut off", day: 2, status: RecordingSessionStore.Status.interrupted)
        await library.refreshed()
        controller.view.select([good])
        XCTAssertFalse(controller.view.joinButton.isEnabled)
        controller.view.select([good, cutOff])
        XCTAssertTrue(controller.view.joinButton.isEnabled)
        controller.view.joinButton.performClick(nil)
        XCTAssertEqual(alerts.map(\.messageText), [L("These recordings can't be joined")])
        XCTAssertTrue(alerts[0].informativeText.hasPrefix("Cut off: "), alerts[0].informativeText)
        XCTAssertFalse(alerts[0].informativeText.contains("Good"))
    }

    // MARK: VoiceOver

    func testCardsAndIconsSayWhatTheyAre() async throws {
        let id = try take("Demo", day: 1, files: ["Demo.mp4": 5, "camera.mp4": 5, "Demo.project.json": 3, "markers.json": 2])
        await library.refreshed()
        controller.view.select([id])
        let item = try XCTUnwrap(controller.view.grid.dataSource?.collectionView(controller.view.grid, itemForRepresentedObjectAt: IndexPath(item: 0, section: 0)) as? RecordingCardItem)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while item.card.accessibilityLabel()?.contains("1920") != true, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let label = try XCTUnwrap(item.card.accessibilityLabel())
        for part in ["Demo", "1920 by 1080 pixels", L("Edited"), L("Has a webcam video"), L("Has marked moments")] { XCTAssertTrue(label.contains(part), label) }
        XCTAssertFalse(label.contains(L("Editable pointer")))
        XCTAssertEqual(controller.view.moreButton.accessibilityLabel(), L("More actions"))
        XCTAssertEqual(controller.view.grid.accessibilityLabel(), L("Recordings"))
    }
}

/// Which takes are asked about before they go to the Trash.
@MainActor
final class TrashQuestionTests: XCTestCase {
    private func take(edited: Bool = false) -> RecordedTake {
        var take = RecordedTake(id: UUID().uuidString, folder: URL(fileURLWithPath: "/nowhere"))
        take.name = "Take"
        take.hasEdits = edited
        return take
    }

    private func question(_ takes: [RecordedTake], copied: Bool = false, always: Bool = false) -> TrashQuestion? {
        TrashQuestion(takes, isOnClipboard: { _ in copied }, alwaysAsks: always)
    }

    func testOnlyWhatCouldBeMissedIsAskedAbout() {
        XCTAssertNil(question([take()]))
        XCTAssertNotNil(question([take()], always: true))
        XCTAssertNotNil(question([take(edited: true)]))
        XCTAssertNotNil(question([take(), take()]))
        XCTAssertTrue(question([take()], copied: true)!.details.contains("can't be pasted"))
        XCTAssertTrue(question([take(), take(edited: true)])!.details.contains("One of them was edited"))
        XCTAssertTrue(question([take(edited: true), take(edited: true)])!.details.contains("2 of them were edited"))
    }
}

/// Asking for the order, and the job itself.
@MainActor
final class JoinTakesTests: XCTestCase {
    private func entry(_ name: String, day: Double?, size: CGSize = CGSize(width: 1920, height: 1080), edited: Bool = false) -> JoinTakesSheet.Entry {
        var take = RecordedTake(id: name, folder: URL(fileURLWithPath: "/nowhere/" + name))
        take.name = name
        take.createdAt = day.map { Date(timeIntervalSince1970: $0 * 86_400) }
        take.hasEdits = edited
        return .init(take: take, facts: TakeFacts(duration: 61, size: size, picture: nil))
    }

    func testTheOrderStartsWithTheOldestAndCanBeChanged() {
        _ = NSApplication.shared
        var answers: [[String]?] = []
        let sheet = JoinTakesSheet([entry("c", day: 3), entry("a", day: 1), entry("b", day: 2)]) { answers.append($0?.map(\.name)) }
        XCTAssertEqual(sheet.entries.map(\.take.name), ["a", "b", "c"])
        sheet.move(0, to: 2)
        XCTAssertEqual(sheet.entries.map(\.take.name), ["b", "c", "a"])
        sheet.move(2, to: 1)
        XCTAssertEqual(sheet.entries.map(\.take.name), ["b", "a", "c"])
        sheet.move(0, to: 3)
        sheet.move(5, to: 0)
        XCTAssertEqual(sheet.entries.map(\.take.name), ["b", "a", "c"], "nowhere to go")
    }

    func testTheNotesSayWhatBecomesOfTheTakes() {
        XCTAssertEqual(JoinTakesSheet.notes(for: [entry("a", day: 1), entry("b", day: 2)]), ["Length: 2:02"])
        let notes = JoinTakesSheet.notes(for: [entry("a", day: 1), entry("b", day: 2, size: CGSize(width: 640, height: 480), edited: true)])
        XCTAssertEqual(notes.count, 3)
        XCTAssertTrue(notes[1].contains("1920 × 1080"), notes[1])
        XCTAssertTrue(notes[2].contains("not carried over"))
    }

    /// A take the user never scrolled to is known only by its folder at first.
    func testTheSheetLearnsWhatWasntKnownYet() {
        _ = NSApplication.shared
        let known = entry("a", day: 1), other = entry("b", day: 2, size: CGSize(width: 640, height: 480))
        let sheet = JoinTakesSheet([known, .init(take: other.take, facts: nil)]) { _ in }
        XCTAssertEqual(JoinTakesSheet.notes(for: sheet.entries), [])
        sheet.move(0, to: 1)
        sheet.learn(nil, about: other.take)
        XCTAssertEqual(JoinTakesSheet.notes(for: sheet.entries), [])
        sheet.learn(other.facts, about: other.take)
        XCTAssertEqual(sheet.entries.map(\.facts?.size.width), [640, 1920])
        XCTAssertEqual(JoinTakesSheet.notes(for: sheet.entries).first, "Length: 2:02")
    }

    func testTheJobMakesATakeNamedAfterTheFirstAndKeepsTheOthersFromTheTrash() async throws {
        let root = try LibraryFixture.root(for: self)
        var folders: [URL] = []
        for name in ["Intro", "Demo"] { folders.append(try await TakeFixture(name: name, frames: 30, size: CGSize(width: 64, height: 64)).write(into: root)) }
        try RecordingSessionStore.setName("My intro", in: folders[0])
        let takes = folders.map { RecordingLibraryScan.take(in: $0) }
        XCTAssertEqual(takes.map(\.state), [.ready, .ready])

        let done = expectation(description: "joined")
        var joined: URL?
        let job = TakeJoinJob.start(takes, root: root) { result in
            joined = try? result.get()
            done.fulfill()
        }
        XCTAssertNotNil(job)
        XCTAssertTrue(MediaExportCoordinator.shared.hasActiveJobs, "Quit waits for it")
        XCTAssertEqual(folders.map { TakeRemoval.use(of: $0) }, [.copying, .copying])
        await fulfillment(of: [done], timeout: 120)
        XCTAssertEqual(folders.map { TakeRemoval.use(of: $0) }, [nil, nil])
        let take = RecordingLibraryScan.take(in: try XCTUnwrap(joined))
        XCTAssertEqual(take.name, "My intro (joined)")
        XCTAssertEqual(take.state, .ready)
        XCTAssertEqual(try RecordingLibraryScan.takes(in: root).count, 3)
    }

    func testAFailureNamesTheTake() {
        let takes = [entry("Good", day: 1), entry("Broken", day: 2)].map(\.take)
        let message = TakeJoinJob.message(for: TakeJoiner.JoinError.unreadable(takes[1].folder), joining: takes)
        XCTAssertTrue(message.contains("\"Broken\""), message)
        XCTAssertTrue(TakeJoinJob.message(for: TakeJoiner.JoinError.noSpace(3_000_000_000), joining: takes).contains("3 GB"))
        for error in [TakeJoiner.JoinError.incomplete, TakeJoiner.JoinError.tooManyTakes, CocoaError(.fileWriteUnknown)] as [Error] {
            XCTAssertTrue(TakeJoinJob.message(for: error, joining: takes).hasSuffix("Nothing was changed."))
        }
    }
}
