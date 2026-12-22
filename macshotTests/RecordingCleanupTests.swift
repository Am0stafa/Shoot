import AppKit
import XCTest

/// Which takes the optional clean-up moves.
final class RecordingCleanupRuleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let settings = RecordingCleanup.Settings(isOn: true, days: 30, includesEdited: false)

    private func take(daysOld: Double, _ change: (inout RecordedTake) -> Void = { _ in }) -> RecordedTake {
        var take = RecordedTake(id: UUID().uuidString, folder: URL(fileURLWithPath: "/nowhere"))
        take.state = .ready
        take.status = RecordingSessionStore.Status.complete
        take.createdAt = now.addingTimeInterval(-daysOld * 86_400)
        change(&take)
        return take
    }

    private func moves(_ take: RecordedTake, _ settings: RecordingCleanup.Settings? = nil, inUse: Bool = false) -> Bool {
        !RecordingCleanup.due([take], now: now, settings: settings ?? self.settings, isInUse: { _ in inUse }).isEmpty
    }

    func testOnlyOldTakesAndOnlyWhenItIsOn() {
        XCTAssertTrue(moves(take(daysOld: 30.01)))
        XCTAssertFalse(moves(take(daysOld: 29.99)))
        XCTAssertFalse(moves(take(daysOld: -5)), "the clock was set back")
        XCTAssertFalse(moves(take(daysOld: 400), .init()), "off is the default")
        XCTAssertFalse(moves(take(daysOld: 400), .init(isOn: false, days: 7, includesEdited: true)))
        XCTAssertFalse(moves(take(daysOld: 400), .init(isOn: true, days: 0)))
        XCTAssertFalse(moves(take(daysOld: 400) { $0.createdAt = nil }), "nobody knows how old it is")
    }

    func testWhatAlwaysStays() {
        XCTAssertFalse(moves(take(daysOld: 400) { $0.isNamed = true }))
        XCTAssertFalse(moves(take(daysOld: 400), inUse: true))
        for status in [RecordingSessionStore.Status.undelivered, RecordingSessionStore.Status.interrupted, RecordingSessionStore.Status.recording, nil] {
            XCTAssertFalse(moves(take(daysOld: 400) { $0.status = status }), status ?? "no manifest")
        }
        for state in [RecordedTake.State.recording, .doubtful, .withoutMovie, .unreadable] {
            XCTAssertFalse(moves(take(daysOld: 400) { $0.state = state }))
        }
    }

    func testEditedTakesStayUnlessTheUserIncludesThemAndTheirDaysCountFromTheLastEdit() {
        var including = settings
        including.includesEdited = true
        let edited = take(daysOld: 400) { $0.hasEdits = true; $0.editedAt = $0.createdAt }
        XCTAssertFalse(moves(edited))
        XCTAssertTrue(moves(edited, including))
        XCTAssertFalse(moves(take(daysOld: 400) { [now] in $0.hasEdits = true; $0.editedAt = now.addingTimeInterval(-10 * 86_400) }, including))
    }

    func testStoredSettingsAreReadLeniently() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "cleanup")
        defer { ScratchDefaults.discard(name) }
        typealias Settings = RecordingCleanup.Settings
        XCTAssertEqual(Settings.stored(in: defaults), .init(isOn: false, days: 30, includesEdited: false))
        let chosen = Settings(isOn: true, days: 90, includesEdited: true)
        chosen.store(in: defaults)
        XCTAssertEqual(Settings.stored(in: defaults), chosen)
        for (stored, days) in [(7, 7), (3, 30), (0, 30), (-4, 30), (45, 45), (99_999, 3650)] as [(Any, Int)] + [("soon", 30)] {
            defaults.set(stored, forKey: Settings.daysKey)
            XCTAssertEqual(Settings.stored(in: defaults).days, days, "\(stored)")
        }
    }

    /// A settings file from another Mac must not start moving recordings.
    func testTheCleanupIsNeverTurnedOnByAnImportedFile() {
        for key in RecordingCleanup.Settings.keys { XCTAssertFalse(SettingsPortability.isPortable(key), key) }
    }
}

/// Runs of the clean-up, and its rows in Settings.
@MainActor
final class RecordingCleanupRunTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var trashed: [String] = []
    private var outcomes: [RecordingCleanup.Outcome] = []
    private var beforeTrash: (URL) throws -> Void = { _ in }

    override func setUpWithError() throws {
        root = try LibraryFixture.root(for: self)
        let scratch = try ScratchDefaults.make(prefix: "cleanup")
        defaults = scratch.defaults
        addTeardownBlock { ScratchDefaults.discard(scratch.name) }
    }

    private func runner() -> RecordingCleanupRunner {
        let runner = RecordingCleanupRunner(root: root, defaults: defaults) { [unowned self] folder in
            try self.beforeTrash(folder)
            self.trashed.append(folder.lastPathComponent)
            try FileManager.default.removeItem(at: folder)
            return nil
        }
        runner.report = { [unowned self] in self.outcomes.append($0) }
        return runner
    }

    @discardableResult
    private func take(daysOld: Double, _ fields: [String: Any] = [:], files: [String: Int]? = nil) throws -> String {
        try LibraryFixture.take(in: root, createdAt: Date(timeIntervalSinceNow: -daysOld * 86_400), fields: fields, files: files).lastPathComponent
    }

    func testARunMovesTheOldOnesAndSaysSo() async throws {
        let old = try [take(daysOld: 40), take(daysOld: 90)]
        try take(daysOld: 90, ["name": "Keep"])
        try take(daysOld: 5)
        let runner = runner()
        await runner.run()
        XCTAssertEqual(trashed, [], "it is off")
        let settings = RecordingCleanup.Settings(isOn: true, days: 30)
        let due = await runner.preview(settings)
        XCTAssertEqual(Set(due.map(\.id)), Set(old))
        XCTAssertEqual(trashed, [], "a preview moves nothing")
        settings.store(in: defaults)
        await runner.run()
        XCTAssertEqual(Set(trashed), Set(old))
        XCTAssertEqual(outcomes.map(\.moved), [2])
        XCTAssertEqual(outcomes[0].byteCount, due.reduce(0) { $0 + $1.byteCount })
        await runner.run()
        XCTAssertEqual(outcomes.count, 1, "nothing to say when nothing was moved")
    }

    /// Things change while it runs: the user turns it off, names a take or
    /// starts copying it.
    func testEveryTakeIsLookedAtAgainRightBeforeItIsMoved() async throws {
        try (0..<3).forEach { _ in try take(daysOld: 40) }
        RecordingCleanup.Settings(isOn: true).store(in: defaults)
        beforeTrash = { [unowned self] moved in
            for name in try FileManager.default.contentsOfDirectory(atPath: self.root.path) where name != moved.lastPathComponent {
                try RecordingSessionStore.setName("Keep", in: self.root.appendingPathComponent(name))
            }
        }
        await runner().run()
        XCTAssertEqual(trashed.count, 1)

        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
            try RecordingSessionStore.setName(nil, in: root.appendingPathComponent(name))
        }
        beforeTrash = { [unowned self] _ in RecordingCleanup.Settings(isOn: false).store(in: self.defaults) }
        await runner().run()
        XCTAssertEqual(trashed.count, 2, "turned off after the first one")
    }

    func testATakeThatCantBeMovedIsReported() async throws {
        try take(daysOld: 40)
        RecordingCleanup.Settings(isOn: true).store(in: defaults)
        beforeTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        await runner().run()
        XCTAssertEqual(outcomes.map(\.failed), [1])
        XCTAssertEqual(outcomes.map(\.moved), [0])
        XCTAssertNotNil(outcomes[0].problem)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }

    // MARK: Settings

    private var questions: [String] = []

    private func rows(_ runner: RecordingCleanupRunner, answer: Bool) -> RecordingLibrarySettings {
        RecordingLibrarySettings(runner: runner, defaults: defaults) { [unowned self] title, details, reply in
            self.questions.append(title + " " + details)
            reply(answer)
        }
    }

    func testTurningItOnAsksWhenRecordingsWouldGoAtOnce() async throws {
        try take(daysOld: 40)
        let refused = rows(runner(), answer: false)
        XCTAssertEqual(refused.cleanupCheckbox.state, .off)
        refused.cleanupCheckbox.state = .on
        await refused.apply()
        XCTAssertEqual(questions.count, 1)
        XCTAssertTrue(questions[0].contains("1 recording"), questions[0])
        XCTAssertEqual(refused.cleanupCheckbox.state, .off, "Cancel leaves it off")
        XCTAssertFalse(RecordingCleanup.Settings.stored(in: defaults).isOn)
        XCTAssertEqual(trashed, [])
        XCTAssertTrue(refused.statusLabel.stringValue.contains("1 recording"), refused.statusLabel.stringValue)

        let accepted = rows(runner(), answer: true)
        accepted.cleanupCheckbox.state = .on
        await accepted.apply()
        XCTAssertTrue(RecordingCleanup.Settings.stored(in: defaults).isOn)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(outcomes.map(\.moved), [1])
        XCTAssertEqual(accepted.statusLabel.stringValue, L("No recording is old enough to be moved now."))
    }

    /// Fewer days while it is on moves more recordings, so it asks as well.
    func testAChangeThatMovesMoreAsksToo() async throws {
        try take(daysOld: 10)
        let rows = rows(runner(), answer: false)
        rows.cleanupCheckbox.state = .on
        await rows.apply()
        XCTAssertEqual(questions, [], "nothing is 30 days old")
        XCTAssertTrue(RecordingCleanup.Settings.stored(in: defaults).isOn)
        rows.daysPopup.selectItem(withTag: 7)
        await rows.apply()
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(rows.daysPopup.selectedTag(), 30)
        XCTAssertEqual(RecordingCleanup.Settings.stored(in: defaults).days, 30)
        rows.cleanupCheckbox.state = .off
        await rows.apply()
        XCTAssertEqual(questions.count, 1, "turning it off never asks")
        XCTAssertFalse(RecordingCleanup.Settings.stored(in: defaults).isOn)
        XCTAssertEqual(trashed, [])
    }
}
