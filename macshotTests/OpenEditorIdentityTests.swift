import XCTest

/// Finding the editor that already holds a capture. A second editor on the same
/// one would overwrite the first one's edits when it saves.
final class OpenEditorIdentityTests: XCTestCase {

    private func entry(_ id: String, taken: TimeInterval) -> HistoryEntry {
        HistoryEntry(id: id, fileExtension: "png", timestamp: Date(timeIntervalSince1970: taken),
                     pixelWidth: 1, pixelHeight: 1, thumbnail: nil)
    }

    private func editor(_ id: String? = nil, captured: TimeInterval) -> OpenEditorIdentity {
        OpenEditorIdentity(historyEntryID: id, capturedAt: Date(timeIntervalSince1970: captured))
    }

    func testTheLastCaptureIsFoundByItsHistoryEntry() {
        let editors = [OpenEditorIdentity(historyEntryID: "old"), OpenEditorIdentity(),
                       OpenEditorIdentity(historyEntryID: "new")]
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: entry("new", taken: 50), in: editors), 2)
        XCTAssertNil(OpenEditorIdentity.index(forLastCapture: entry("other", taken: 50), in: editors),
                     "a capture that isn't open has to be opened, not swapped for another one")
        XCTAssertNil(OpenEditorIdentity.index(forLastCapture: nil, in: editors))
    }

    /// Open in Editor hands the capture over before it is in the history.
    func testACaptureStillOnlyInItsEditorIsTheLastOne() {
        let editors = [OpenEditorIdentity(historyEntryID: "saved"), editor(captured: 60), editor(captured: 70)]
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: entry("saved", taken: 50), in: editors), 2)
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: nil, in: editors), 2, "history is off or empty")
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: entry("saved", taken: 80), in: editors), 0,
                       "a capture taken since wins over one left open earlier")
    }

    /// Its entry is written when it is saved, so it is newer than the editor.
    func testACaptureSavedFromItsEditorIsStillTheLastOne() {
        let editors = [editor("saved", captured: 60)]
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: entry("saved", taken: 65), in: editors), 0)
        XCTAssertNil(OpenEditorIdentity.index(forLastCapture: entry("newer", taken: 65), in: editors))
        XCTAssertEqual(OpenEditorIdentity.index(forLastCapture: entry("older", taken: 40), in: editors), 0,
                       "its entry was deleted, but its editor is open")
    }
}
