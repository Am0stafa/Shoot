import XCTest

/// A take ends while there is still room to finish it.
final class RecordingDiskGuardTests: XCTestCase {
    /// A disk with a little less space at every look.
    private final class Disk: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [Int64?]
        private var count = 0
        init(_ left: [Int64?]) { self.left = left }
        var looks: Int { lock.withLock { count } }
        func look() -> Int64? {
            lock.withLock {
                count += 1
                return left.count > 1 ? left.removeFirst() : left[0]
            }
        }
    }

    private let folder = FileManager.default.temporaryDirectory

    func testATakeEndsWhenTheSpaceRunsOutWhileItIsRecorded() {
        let enough = RecordingDiskGuard.minimum
        let disk = Disk([4 * enough, 2 * enough, nil, enough, enough - 1])
        let ended = expectation(description: "the take ended")
        ended.assertForOverFulfill = false
        let watching = RecordingDiskGuard(folder: folder, interval: 0.01, freeBytes: { _ in disk.look() }) {
            XCTAssertGreaterThanOrEqual(disk.looks, 5, "there was enough until then")
            ended.fulfill()
        }
        wait(for: [ended], timeout: 20)
        withExtendedLifetime(watching) {}
    }

    func testNothingEndsWithEnoughSpaceNorOnceTheTakeIsOver() {
        let disk = Disk([RecordingDiskGuard.minimum])
        var watching: RecordingDiskGuard? = RecordingDiskGuard(folder: folder, interval: 0.01, freeBytes: { _ in disk.look() }) { XCTFail("ended") }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while disk.looks < 5, ProcessInfo.processInfo.systemUptime < deadline { usleep(5000) }
        XCTAssertGreaterThanOrEqual(disk.looks, 5)
        XCTAssertNotNil(watching)
        watching = nil
        usleep(100_000)
        let looks = disk.looks
        usleep(200_000)
        XCTAssertEqual(disk.looks, looks)
    }

    /// The guard asks about the same folder for as long as the take runs, away
    /// from the main thread, where a URL keeps the first answer it got.
    func testFreeSpaceIsLookedUpAnewEveryTime() throws {
        let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let changed = expectation(description: "the free space changed")
        DispatchQueue.global().async {
            let before = FreeDiskSpace.now(at: place)
            XCTAssertGreaterThan(before ?? 0, 0)
            let deadline = ProcessInfo.processInfo.systemUptime + 60
            for index in 0... {
                let file = place.appendingPathComponent("\(index)")
                FileManager.default.createFile(atPath: file.path, contents: Data(repeating: UInt8(index % 250 + 1), count: 16 << 20))
                if let handle = try? FileHandle(forUpdating: file) { try? handle.synchronize(); try? handle.close() }
                if FreeDiskSpace.now(at: place) != before { return changed.fulfill() }
                guard index < 8, ProcessInfo.processInfo.systemUptime < deadline else { return }
            }
        }
        wait(for: [changed], timeout: 90)
    }
}
