import Cocoa
import XCTest

/// The mark macOS puts on its own screenshots goes on the images the user saves
/// and nowhere else, and it says nothing about the capture.
@MainActor
final class ScreenCaptureMetadataTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-mark-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func attributes(of url: URL) throws -> [String: Data] {
        let size = listxattr(url.path, nil, 0, 0)
        guard size > 0 else { return [:] }
        var names = [CChar](repeating: 0, count: size)
        XCTAssertEqual(listxattr(url.path, &names, size, 0), size)
        var found: [String: Data] = [:]
        for name in names.split(separator: 0).map({ String(cString: Array($0) + [0]) }) {
            var value = [UInt8](repeating: 0, count: max(0, getxattr(url.path, name, nil, 0, 0, 0)))
            XCTAssertEqual(getxattr(url.path, name, &value, value.count, 0, 0), value.count)
            found[name] = Data(value)
        }
        return found
    }

    private func save(as name: String, marking: Bool) async -> URL {
        let saved = expectation(description: name)
        withDefaults(["imageFormat": "png", ScreenCaptureMetadata.userDefaultsKey: marking]) {
            ImageSaveService.writeImageForTesting(ImageProbe.quadrantImage(width: 40, height: 30),
                                                  toDirectory: directory, filename: name) { success in
                XCTAssertTrue(success)
                saved.fulfill()
            }
        }
        await fulfillment(of: [saved], timeout: 5)
        return directory.appendingPathComponent(name)
    }

    /// macOS also writes where on the screen its screenshots were taken. That,
    /// the window, the app and the time are nobody else's business.
    func testTheMarkHoldsASingleTrueAndNothingElseIsWritten() async throws {
        let marked = try attributes(of: await save(as: "marked.png", marking: true))
        let plain = try attributes(of: await save(as: "plain.png", marking: false))

        XCTAssertEqual(Set(marked.keys).subtracting(plain.keys), [ScreenCaptureMetadata.attributeName])
        let mark = try XCTUnwrap(marked[ScreenCaptureMetadata.attributeName])
        let value = try PropertyListSerialization.propertyList(from: mark, options: [], format: nil)
        XCTAssertEqual(CFGetTypeID(value as CFTypeRef), CFBooleanGetTypeID())
        XCTAssertEqual(value as? Bool, true)
    }

    func testHistoryAndRecordingsAreNotMarked() async throws {
        let folder = directory.appendingPathComponent("history")
        let image = ImageProbe.quadrantImage(width: 120, height: 90)
        let history = ScreenshotHistory(directory: folder)
        withDefaults(["historySize": 10, "historyUnlimited": false, ScreenCaptureMetadata.userDefaultsKey: true]) {
            _ = history.add(image: image, rawImage: image,
                            annotations: [Annotation(tool: .line, startPoint: .zero, endPoint: NSPoint(x: 20, y: 20),
                                                     color: .red, strokeWidth: 2)])
        }
        await history.waitUntilIdle()
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
        XCTAssertTrue(files.contains { $0.pathExtension == "png" }, "the capture is in history")
        XCTAssertEqual(files.filter(ScreenCaptureMetadata.isMarked).map(\.lastPathComponent), [])

        // A recording is saved through the same atomic save as an image.
        let take = directory.appendingPathComponent("take.mp4"), copy = directory.appendingPathComponent("copy.mp4")
        try Data("movie".utf8).write(to: take)
        let transaction = try AtomicMediaSave(destinationURL: copy)
        try transaction.copySource(take)
        try transaction.commit()
        XCTAssertFalse(ScreenCaptureMetadata.isMarked(copy))
    }

    /// Dropping the image on a folder saves it there: Finder copies the file
    /// with its attributes.
    func testAFileDraggedOutOfTheEditorIsMarkedWhenTheSettingIsOn() throws {
        for (stored, expected) in [(nil, true), (true, true), (false, false)] as [(Bool?, Bool)] {
            try withDefaults(["imageFormat": "png", ScreenCaptureMetadata.userDefaultsKey: stored]) {
                let url = try XCTUnwrap(EditorDragHandleView.writeDragFile(for: ImageProbe.solidImage(width: 8, height: 8)))
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                XCTAssertEqual(ScreenCaptureMetadata.isMarked(url), expected, "setting \(String(describing: stored))")
            }
        }
    }
}
