import XCTest

final class CaptureTimingTraceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("timing-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func size(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    // MARK: - The hidden setting

    func testTheHiddenSettingDecides() {
        withDefaults([CaptureTimingTrace.enabledKey: true]) { XCTAssertTrue(CaptureTimingTrace.isEnabled()) }
        withDefaults([CaptureTimingTrace.enabledKey: false]) { XCTAssertFalse(CaptureTimingTrace.isEnabled()) }
        XCTAssertFalse(SettingsPortability.isPortable(CaptureTimingTrace.enabledKey), "it must not travel to another Mac")
    }

    // MARK: - The file

    func testReportsAddUpUntilTheFileIsFull() throws {
        let log = TimingLog(folder: folder, limit: 100)
        try log.append(String(repeating: "a", count: 40))
        try log.append(String(repeating: "b", count: 60))
        XCTAssertEqual(try String(contentsOf: log.url), String(repeating: "a", count: 40) + String(repeating: "b", count: 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.oldURL.path))

        try log.append("c")
        XCTAssertEqual(try String(contentsOf: log.url), "c")
        XCTAssertEqual(size(log.oldURL), 100, "the full file is kept once")
    }

    func testManyReportsNeverTakeMoreThanTwoFullFiles() throws {
        let log = TimingLog(folder: folder, limit: 1_000)
        for number in 0..<200 {
            try log.append(String(repeating: "x", count: number * 7))
            XCTAssertLessThanOrEqual(size(log.url), 1_000)
            XCTAssertLessThanOrEqual(size(log.oldURL), 1_000)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["timing.log", "timing.old.log"])
    }

    /// Older versions traced every capture into a file without a limit.
    func testAnOversizedFileIsNotKept() throws {
        let log = TimingLog(folder: folder, limit: 100)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 5_000).write(to: log.url)
        try log.append("new")
        XCTAssertEqual(try String(contentsOf: log.url), "new")
        XCTAssertEqual(size(log.oldURL), 0)
    }

    func testAnUnusedLogGoesAfterAWeekAndNothingElseDoes() throws {
        let log = TimingLog(folder: folder)
        try log.append("trace")
        try Data("old".utf8).write(to: log.oldURL)
        let other = folder.appendingPathComponent("last-run.json")
        try Data("note".utf8).write(to: other)
        for url in [log.url, log.oldURL, other] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -6 * 24 * 60 * 60)], ofItemAtPath: url.path)
        }
        XCTAssertEqual(TimingLogCleaner(log: log).sweep().removed, 0, "used this week")
        for url in [log.url, log.oldURL, other] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 24 * 60 * 60)], ofItemAtPath: url.path)
        }
        XCTAssertEqual(TimingLogCleaner(log: log).sweep().removed, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["last-run.json"])
        XCTAssertTrue(LaunchCleanup.all.contains { $0 is TimingLogCleaner })
    }
}
