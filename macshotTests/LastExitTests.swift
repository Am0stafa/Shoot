import XCTest

/// Every way a run can end, and what the next one makes of it.
@MainActor
final class LastExitTests: XCTestCase {
    private var folder: URL!
    private let booted = Date(timeIntervalSince1970: 1_000)
    private let launched = Date(timeIntervalSince1970: 2_000)
    private lazy var note = RunNote(launched: launched, version: "5.2.0 (51)")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("last-exit-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - The rule

    private func exit(_ notes: [pid_t: RunNote], running: [pid_t] = [], stopped: TimeInterval? = nil,
                      booted: TimeInterval = 1_000) -> LastExit {
        LastExit(notes: notes, running: running, stopped: stopped.map { Date(timeIntervalSince1970: $0) },
                 booted: Date(timeIntervalSince1970: booted))
    }

    func testARunThatQuitLeavesNothing() {
        XCTAssertEqual(exit([:]), .nothingUnusual)
        XCTAssertEqual(exit([:], stopped: 2_500, booted: 3_000), .nothingUnusual)
    }

    func testANoteOfARunThatIsGoneTellsWhy() {
        XCTAssertEqual(exit([7: note]), .unexpected(note, .crashed))
        XCTAssertEqual(exit([7: note], stopped: 2_500), .unexpected(note, .stopped))
        XCTAssertEqual(exit([7: note], booted: 3_000), .unexpected(note, .macRestarted))
        XCTAssertEqual(exit([7: note], stopped: 2_500, booted: 3_000), .unexpected(note, .stopped),
                       "told to stop while the Mac shut down")
        XCTAssertEqual(exit([7: note], stopped: 1_500), .unexpected(note, .crashed), "an earlier run was told to stop")
    }

    func testTheInstanceARestartReplacesIsNotACrash() {
        XCTAssertEqual(exit([7: note], running: [7]), .nothingUnusual)
        let crashed = RunNote(launched: Date(timeIntervalSince1970: 1_500), version: "5.1.0 (50)")
        XCTAssertEqual(exit([7: note, 6: crashed], running: [7]), .unexpected(crashed, .crashed))
    }

    func testTheLatestOfSeveralIsTold() {
        let earlier = RunNote(launched: Date(timeIntervalSince1970: 1_500), version: "5.1.0 (50)")
        XCTAssertEqual(exit([6: earlier, 7: note]), .unexpected(note, .crashed))
    }

    func testANoteThatSaysNothingStillCounts() {
        let empty = RunNote(launched: nil, version: nil)
        XCTAssertEqual(exit([7: empty], stopped: 2_500, booted: 3_000), .unexpected(empty, .crashed))
    }

    // MARK: - The file

    private func record(_ pid: pid_t, bundleID: String = "com.example.app") -> RunRecord {
        RunRecord(folder: folder, bundleID: bundleID, pid: pid)
    }

    private func begin(_ record: RunRecord, otherPIDs: [pid_t] = [], launched: Date? = nil) {
        record.begin(otherPIDs: otherPIDs, launched: launched ?? self.launched, version: "5.2.0 (51)", stopped: nil, booted: booted)
    }

    private var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testAQuitLeavesNothingBehind() {
        let first = record(1)
        begin(first)
        XCTAssertEqual(files, ["running-com.example.app-1.json"])
        first.end()
        XCTAssertEqual(files, [])

        let second = record(2)
        begin(second)
        XCTAssertEqual(second.lastExit, .nothingUnusual)
    }

    func testACrashIsToldOnce() {
        begin(record(1))
        let second = record(2)
        begin(second)
        XCTAssertEqual(second.lastExit, .unexpected(note, .crashed))
        XCTAssertEqual(files, ["running-com.example.app-2.json"], "what was told is gone")
        second.end()

        let third = record(3)
        begin(third)
        XCTAssertEqual(third.lastExit, .nothingUnusual)
    }

    /// A crash loop can get the same process number twice, after a restart.
    func testTheSameProcessNumberIsAnotherRun() {
        begin(record(1))
        let again = record(1)
        begin(again)
        XCTAssertEqual(again.lastExit, .unexpected(note, .crashed))
        XCTAssertEqual(files.count, 1)
    }

    /// The replacement starts while the instance it replaces still finishes
    /// its work, and both end in whichever order.
    func testRestartMacshotIsNotACrash() {
        let outgoing = record(1)
        begin(outgoing)
        let replacement = record(2)
        begin(replacement, otherPIDs: [1])
        XCTAssertEqual(replacement.lastExit, .nothingUnusual)
        outgoing.end()
        XCTAssertEqual(files, ["running-com.example.app-2.json"], "the outgoing one removes its own only")

        let next = record(3)
        begin(next)
        XCTAssertEqual(next.lastExit, .unexpected(note, .crashed), "the replacement crashed")
    }

    /// It quits before it writes anything, and `applicationWillTerminate`
    /// runs in it all the same.
    func testASecondCopyThatQuitsAtOnceTouchesNothing() {
        begin(record(1))
        record(2).end()
        XCTAssertEqual(files, ["running-com.example.app-1.json"])
    }

    func testAnotherBuildsCrashIsNotThisOnes() {
        begin(record(1, bundleID: "com.example.app-offline"))
        begin(record(2, bundleID: "com.example.app.probe"))
        let mine = record(3)
        begin(mine)
        XCTAssertEqual(mine.lastExit, .nothingUnusual)
        XCTAssertEqual(files.count, 3, "the others keep theirs")
    }

    func testAFileThatCannotBeReadStillSaysTheRunNeverQuit() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0, 1, 2]).write(to: folder.appendingPathComponent("running-com.example.app-1.json"))
        let next = record(2)
        begin(next)
        XCTAssertEqual(next.lastExit, .unexpected(RunNote(launched: nil, version: nil), .crashed))
    }

    func testANoteFromAnotherVersionIsRead() throws {
        let data = Data(#"{"version": 3, "launched": 2000, "reason": "new"}"#.utf8)
        let note = try JSONDecoder().decode(RunNote.self, from: data)
        XCTAssertNil(note.version)
        XCTAssertNotNil(note.launched)
    }

    // MARK: - What the system knows

    func testAnEmptyTerminationLogSaysNothing() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("termination.log")
        XCTAssertNil(RunRecord.lastTimeToldToStop(log: log))
        try Data().write(to: log)
        XCTAssertNil(RunRecord.lastTimeToldToStop(log: log), "every launch creates it")
        try Data("SIGTERM\n".utf8).write(to: log)
        try FileManager.default.setAttributes([.modificationDate: launched], ofItemAtPath: log.path)
        XCTAssertEqual(RunRecord.lastTimeToldToStop(log: log), launched)
    }

    func testTheMacStartedBeforeThisTest() {
        let first = RunRecord.bootDate()
        XCTAssertLessThan(first, Date())
        XCTAssertEqual(first.timeIntervalSince1970, RunRecord.bootDate().timeIntervalSince1970, accuracy: 1)
        XCTAssertGreaterThan(Date().timeIntervalSince(first), ProcessInfo.processInfo.systemUptime - 5)
    }
}
