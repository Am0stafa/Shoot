import Cocoa
import XCTest

/// History sits on disk for weeks, in backups too. What a redaction covers must
/// not be there, unless the user asked history to keep such captures editable.
@MainActor
final class RedactedCaptureHistoryTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-redacted-history-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let start = NSPoint(x: 10, y: 10), end = NSPoint(x: 50, y: 40)

    private func annotation(_ tool: AnnotationTool, fill: RectFillStyle = .stroke,
                            color: NSColor = .black) -> Annotation {
        let annotation = Annotation(tool: tool, startPoint: start, endPoint: end, color: color, strokeWidth: 2)
        annotation.rectFillStyle = fill
        return annotation
    }

    /// The files that would bring back what a redaction covers, wherever they
    /// are: a revision has a folder of its own (raw.png), older entries don't
    /// (<id>_raw.png).
    private func editableFiles() -> [String] {
        let found = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        return (found?.allObjects as? [URL] ?? []).map(\.lastPathComponent)
            .filter { $0.hasSuffix("raw.png") || $0.hasSuffix("annotations.json") }.sorted()
    }

    private func save(_ annotations: [Annotation], keepingEditable: Bool?) async throws -> HistoryEntry {
        let history = ScreenshotHistory(directory: directory)
        let image = ImageProbe.quadrantImage(width: 120, height: 90)
        withDefaults(["historySize": 10, "historyUnlimited": false,
                      RedactedCapturePolicy.keepsEditableKey: keepingEditable]) {
            _ = history.add(image: image, rawImage: image, annotations: annotations)
        }
        await history.waitUntilIdle()
        return try XCTUnwrap(ScreenshotHistory(directory: directory).entries.first)
    }

    func testWhatHidesIsARedaction() {
        XCTAssertTrue(annotation(.pixelate).isRedaction)
        XCTAssertTrue(annotation(.blur).isRedaction)
        XCTAssertTrue(annotation(.filledRectangle).isRedaction)
        XCTAssertTrue(annotation(.rectangle, fill: .fill).isRedaction, "the toolbar's way to draw a black box")
        XCTAssertTrue(annotation(.ellipse, fill: .fill).isRedaction)

        XCTAssertFalse(annotation(.rectangle).isRedaction)
        XCTAssertFalse(annotation(.rectangle, fill: .strokeAndFill).isRedaction, "its fill is see-through")
        XCTAssertFalse(annotation(.rectangle, fill: .fill, color: .black.withAlphaComponent(0.3)).isRedaction)
        XCTAssertFalse(annotation(.arrow).isRedaction)
        XCTAssertFalse(annotation(.highlight).isRedaction)
    }

    func testNoFileKeepsWhatARedactionCovers() async throws {
        for redaction in [annotation(.pixelate), annotation(.blur), annotation(.rectangle, fill: .fill)] {
            let entry = try await save([annotation(.arrow), redaction], keepingEditable: nil)
            XCTAssertFalse(entry.hasAnnotations)
            XCTAssertEqual(editableFiles(), [])
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    func testTheSettingKeepsRedactedCapturesEditable() async throws {
        let entry = try await save([annotation(.pixelate)], keepingEditable: true)
        XCTAssertTrue(entry.hasAnnotations)
        let capture = try XCTUnwrap(ScreenshotHistory(directory: directory).loadEditableCapture(for: entry))
        XCTAssertEqual(capture.annotations.map(\.tool), [.pixelate])
    }

    func testCapturesWithoutARedactionStayEditable() async throws {
        let entry = try await save([annotation(.arrow)], keepingEditable: nil)
        XCTAssertTrue(entry.hasAnnotations)
        XCTAssertEqual(editableFiles(), ["annotations.json", "raw.png"])
    }

    /// The first save of a capture keeps its original for editing. Covering
    /// something later must not leave that original behind.
    func testCoveringSomethingLaterRemovesTheOriginalKeptBefore() async throws {
        let history = ScreenshotHistory(directory: directory)
        let image = ImageProbe.quadrantImage(width: 120, height: 90)
        let settings: [String: Any?] = ["historySize": 10, "historyUnlimited": false,
                                        RedactedCapturePolicy.keepsEditableKey: nil]
        var added: String?
        withDefaults(settings) {
            added = history.add(image: image, rawImage: image, annotations: [annotation(.arrow)])
        }
        let id = try XCTUnwrap(added)
        await history.waitUntilIdle()
        XCTAssertEqual(editableFiles(), ["annotations.json", "raw.png"])

        withDefaults(settings) {
            history.updateEntry(id: id, compositedImage: image, rawImage: image,
                                annotations: [annotation(.arrow), annotation(.pixelate)])
        }
        await history.waitUntilIdle()
        XCTAssertEqual(editableFiles(), [])
        XCTAssertEqual(history.entries.map(\.id), [id], "it is still the same capture")
    }
}
