import Cocoa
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

/// Asking for something that is already open, through the editors' own `open`.
@MainActor
final class OneEditorPerFileTests: XCTestCase {

    /// A preview whose Edit is clicked while the entry is open elsewhere gets
    /// that editor: it still hears about saves, and comes back when the
    /// editor closes.
    func testAHistoryEntryThatIsOpenGetsNoSecondEditor() throws {
        _ = NSApplication.shared
        let editor = EditorView(frame: NSRect(x: 0, y: 0, width: 80, height: 60))
        editor.screenshotImage = ImageProbe.solidImage(width: 80, height: 60)
        editor.applySelection(editor.bounds)
        let id = UUID().uuidString
        let open = DetachedEditorWindowController.openEditorCount
        let controller = DetachedEditorWindowController(windowlessFor: editor, historyEntryID: id)
        XCTAssertEqual(DetachedEditorWindowController.openEditorCount, open + 1)

        var closed: [String] = []
        for asker in ["first preview", "second preview"] {
            DetachedEditorWindowController.open(image: ImageProbe.solidImage(width: 80, height: 60), historyEntryID: id,
                                                hooks: .init(onClose: { closed.append(asker) }))
        }
        XCTAssertEqual(DetachedEditorWindowController.openEditorCount, open + 1)
        XCTAssertTrue(DetachedEditorWindowController.focusEditor(forHistoryEntryID: id))
        XCTAssertFalse(DetachedEditorWindowController.focusEditor(forHistoryEntryID: UUID().uuidString))
        XCTAssertEqual(closed, [])

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertEqual(closed, ["first preview", "second preview"])
        XCTAssertFalse(DetachedEditorWindowController.focusEditor(forHistoryEntryID: id), "a closed editor is not reused")
    }

    /// A take can open by itself when it stops while its Edit is clicked. The
    /// file isn't a video, so no window ever comes up.
    func testAVideoThatIsStillOpeningGetsNoSecondEditor() async throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-one-editor-\(UUID().uuidString)")
        let takes = folder.appendingPathComponent("takes")
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: takes)
        try Data("not a video".utf8).write(to: takes.appendingPathComponent("take.mp4"))

        let open = VideoEditorWindowController.openEditorCount
        VideoEditorWindowController.open(url: takes.appendingPathComponent("take.mp4"), deleteOnClose: false)
        VideoEditorWindowController.open(url: link.appendingPathComponent("take.mp4"), deleteOnClose: false)
        XCTAssertEqual(VideoEditorWindowController.openEditorCount, open + 1, "the same file through a symbolic link")

        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while VideoEditorWindowController.openEditorCount > open, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(VideoEditorWindowController.openEditorCount, open, "it can be opened again after it failed")
    }
}
