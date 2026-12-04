import Cocoa
import XCTest

/// Pin and Upload on a preview card keep what they act on in history. A card
/// from a confirmed capture already has its entry, so they must not add the
/// shot a second time. Each test gets its own history directory.
@MainActor
final class PreviewHistoryEntryTests: XCTestCase {

    private var directory: URL!
    private let image = ImageProbe.solidImage(width: 12, height: 8)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-preview-history-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func withHistory(size: Int, _ body: (ScreenshotHistory) -> Void) {
        withDefaults(["historySize": size, "historyUnlimited": nil]) {
            body(ScreenshotHistory(directory: directory))
        }
    }

    /// Writes finish on a background queue and publish on the main thread.
    private func waitForWrites(_ history: ScreenshotHistory, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(30)
        while history.hasPendingWrites && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(history.hasPendingWrites, "history writes never finished", file: file, line: line)
    }

    func testPinAndUploadOnACardWithItsEntryAddNothing() {
        withHistory(size: 10) { history in
            guard let captured = history.add(image: image) else { return XCTFail("history did not take the capture") }
            let afterPin = history.previewEntryID(existing: captured, image: image, annotationData: nil)
            let afterUpload = history.previewEntryID(existing: afterPin, image: image, annotationData: nil)
            XCTAssertEqual(afterPin, captured)
            XCTAssertEqual(afterUpload, captured)
            waitForWrites(history)
            XCTAssertEqual(history.entries.map(\.id), [captured], "Recent Captures must list the shot once")
        }
    }

    func testACardWithoutAnEntryGetsOneAndKeepsIt() {
        withHistory(size: 10) { history in
            let first = history.previewEntryID(existing: nil, image: image, annotationData: nil)
            XCTAssertNotNil(first, "history is on, so Pin keeps the image")
            let second = history.previewEntryID(existing: first, image: image, annotationData: nil)
            XCTAssertEqual(second, first, "the card carries that entry from now on")
            waitForWrites(history)
            XCTAssertEqual(history.entries.count, 1)
        }
    }

    func testACardWhoseEntryWasDeletedGetsANewOne() {
        withHistory(size: 10) { history in
            guard let captured = history.add(image: image) else { return XCTFail("history did not take the capture") }
            waitForWrites(history)
            history.removeEntry(id: captured)
            guard let replacement = history.previewEntryID(existing: captured, image: image, annotationData: nil) else {
                return XCTFail("the card lost its entry, so Pin must keep the image under a new one")
            }
            XCTAssertNotEqual(replacement, captured)
            waitForWrites(history)
            XCTAssertEqual(history.entries.map(\.id), [replacement])
        }
    }

    func testWithHistoryOffNothingIsWritten() {
        withHistory(size: 0) { history in
            XCTAssertNil(history.previewEntryID(existing: nil, image: image, annotationData: nil))
            XCTAssertFalse(history.hasPendingWrites)
            XCTAssertTrue(history.entries.isEmpty)
        }
    }
}
