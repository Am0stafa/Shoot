import Foundation
import XCTest

@MainActor
final class LaunchCleanupPeriodicTests: XCTestCase {

    private struct Counter: LaunchCleaner {
        let name = "Counter"
        let onSweep: @Sendable () -> Void
        func sweep() -> DirectorySweeper.Result {
            onSweep()
            return DirectorySweeper.Result()
        }
    }

    func testConfigureZeroDiskURLCacheDisablesDiskCapacity() {
        let original = URLCache.shared
        defer { URLCache.shared = original }

        LaunchCleanup.configureZeroDiskURLCache(memoryCapacity: 2 * 1024 * 1024)

        XCTAssertEqual(URLCache.shared.diskCapacity, 0)
        XCTAssertEqual(URLCache.shared.memoryCapacity, 2 * 1024 * 1024)
        XCTAssertTrue(URLSession.shared.configuration.urlCache === URLCache.shared, "translations use this session")
    }

    func testPeriodicCleanersCoverTmpAndScratchDirectories() {
        let names = Set(LaunchCleanup.periodic.map(\.name))
        XCTAssertTrue(names.contains("TmpFileCleaner"))
        XCTAssertTrue(names.contains("ScratchDirectoryCleaner"))
        XCTAssertFalse(names.contains("EditorSourceCleaner"), "Active editor sources should only sweep on launch")
    }

    func testThePeriodicSweepRepeatsUntilItIsStopped() async throws {
        let swept = expectation(description: "swept three times")
        swept.expectedFulfillmentCount = 3
        swept.assertForOverFulfill = false
        LaunchCleanup.schedulePeriodicSweep(interval: 0.02, cleaners: [Counter { swept.fulfill() }])
        defer { LaunchCleanup.stopPeriodicSweep() }
        await fulfillment(of: [swept], timeout: 5)

        // The next schedule replaces this one, as stopping it does.
        let late = expectation(description: "swept after it was stopped")
        late.isInverted = true
        LaunchCleanup.schedulePeriodicSweep(interval: 0.1, cleaners: [Counter { late.fulfill() }])
        LaunchCleanup.stopPeriodicSweep()
        await fulfillment(of: [late], timeout: 0.4)
    }

    /// An export writes into the scratch folder, and an upload reads its body
    /// from the temporary folder again for every retry.
    func testASweepWaitsForRunningWork() async {
        let work = MediaExportCoordinator()
        let (finish, finished) = AsyncStream<Void>.makeStream()
        work.start(title: "take.mp4", status: "", operation: { _, _ in for await _ in finish {} }, completion: { _ in })

        let early = expectation(description: "swept during the export")
        early.isInverted = true
        XCTAssertFalse(LaunchCleanup.sweepWhenIdle([Counter { early.fulfill() }], work: work))
        await fulfillment(of: [early], timeout: 0.2)

        finished.finish()
        await work.waitUntilIdle()
        let after = expectation(description: "swept after the export")
        XCTAssertTrue(LaunchCleanup.sweepWhenIdle([Counter { after.fulfill() }], work: work))
        await fulfillment(of: [after], timeout: 5)
    }

    /// The sweep of the temporary folder takes only the names macshot gives its
    /// own scratch files, and never a folder.
    func testTheTemporaryFolderLosesOnlyOldScratchFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-tmp-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID().uuidString
        let scratch = ["macshot_upload_\(id).tmp", "macshot-clipboard-\(id).png", "Recording 1.mp4", "\(id).mp4", "\(id).gif"]
        let kept = ["Demo.macshot", "\(id).png", "\(id).macshot", "session.plist", "cursor.mstl", "index.json",
                    "My Recording.mp4", "macshot-clipboard.png", "macshot-clipboard-recording.mp4"]
        let folders = ["Recording 2026-12-22", "macshot_\(id)", "\(id).mov", "macshot-editor-sources"]
        let old = [FileAttributeKey.modificationDate: Date(timeIntervalSinceNow: -100 * 3600)]
        for name in scratch + kept {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            try FileManager.default.setAttributes(old, ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        for name in folders {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try FileManager.default.setAttributes(old, ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        let running = "macshot_upload_\(UUID().uuidString).tmp"
        try Data("x".utf8).write(to: folder.appendingPathComponent(running))

        XCTAssertEqual(TmpFileCleaner(temporaryFolder: folder).sweep().removed, scratch.count)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       (kept + folders + [running]).sorted())
    }

    func testInfoPlistDisablesAutomaticAndSuddenTermination() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = repoRoot.appendingPathComponent("macshot/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["NSSupportsAutomaticTermination"] as? Bool, false)
        XCTAssertEqual(plist["NSSupportsSuddenTermination"] as? Bool, false)
    }
}
