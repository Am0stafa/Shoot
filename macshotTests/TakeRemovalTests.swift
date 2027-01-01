import AppKit
import XCTest

/// Takes leave the library only for the Trash, and only when nothing needs
/// them.
@MainActor
final class TakeRemovalTests: XCTestCase {
    private var root: URL!
    private var trashed: [URL] = []

    override func setUpWithError() throws { root = try LibraryFixture.root(for: self) }

    /// Stands in for the user's Trash.
    private func trash(_ folder: URL) throws -> URL? {
        let place = root.deletingLastPathComponent().appendingPathComponent("Trash-" + folder.lastPathComponent)
        try FileManager.default.moveItem(at: folder, to: place)
        trashed.append(folder)
        return place
    }

    private func use(_ folder: URL) -> TakeUse? {
        do {
            try TakeRemoval.moveToTrash(folder, root: root, trash: trash)
            return nil
        } catch { return (error as? TakeRemoval.InUse)?.use }
    }

    func testATakeGoesToTheTrashAsAWhole() throws {
        let folder = try LibraryFixture.take(in: root, files: ["Take.mp4": 100, "camera.mp4": 10, "Take.project.json": 5])
        XCTAssertNil(use(folder))
        XCTAssertEqual(trashed, [folder])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testARunningTakeStays() throws {
        let store = try RecordingSessionStore(filename: "Take", root: root), folder = store.directoryURL
        try Data("movie".utf8).write(to: store.mediaURL)
        XCTAssertEqual(use(folder), .recording)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        store.close(status: RecordingSessionStore.Status.complete, error: nil)
        XCTAssertNil(use(folder))
    }

    /// Its manifest still says "recording", because its last change came to a
    /// full disk or its macshot is gone. Another copy that runs keeps its take.
    func testATakeThatOnlySeemsToRunGoes() throws {
        let folder = try LibraryFixture.take(in: root, status: RecordingSessionStore.Status.recording, fields: ["process": 4711])
        XCTAssertEqual(TakeRemoval.use(of: folder, copies: RunningCopies { [815, 4711] }), .recording)
        XCTAssertNil(TakeRemoval.use(of: folder, copies: RunningCopies { [815] }))
        XCTAssertNil(use(folder))
        XCTAssertEqual(trashed, [folder])
    }

    /// An export goes on after its editor closed, and reads Studio's copy in
    /// the take's own folder.
    func testATakeAnExportStillReadsStays() throws {
        let folder = try LibraryFixture.take(in: root)
        let cleanup = DispatchQueue(label: "macshot.tests.removal")
        var snapshot: VideoSourceSnapshot? = try VideoSourceSnapshot.prepare(
            url: folder.appendingPathComponent("Take.mp4"), deleteOnClose: false,
            workspaceRoot: folder.appendingPathComponent(VideoSourceSnapshot.takeFolderName), cleanupQueue: cleanup)
        var lease = snapshot?.lease
        snapshot = nil
        cleanup.sync {}
        XCTAssertEqual(use(folder), .exporting)
        XCTAssertNotNil(lease)
        lease = nil
        cleanup.sync {}
        // What a crash leaves behind holds no lock.
        let abandoned = folder.appendingPathComponent(VideoSourceSnapshot.takeFolderName + "/left/.readers")
        try FileManager.default.createDirectory(at: abandoned.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: abandoned)
        XCTAssertNil(use(folder))
    }

    /// The file isn't a video, so no window ever comes up.
    func testATakeStudioIsOpeningStays() async throws {
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        let folder = try LibraryFixture.take(in: root)
        let open = VideoEditorWindowController.openEditorCount
        VideoEditorWindowController.open(url: folder.appendingPathComponent("Take.mp4"), deleteOnClose: false)
        XCTAssertEqual(use(folder), .openInStudio)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while VideoEditorWindowController.openEditorCount > open, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(use(folder))
    }

    /// The clipboard keeps a hold of its own, which is no reason to refuse:
    /// the window asks about it.
    func testATakeBeingCopiedStaysAndOneOnTheClipboardDoesNot() throws {
        let pasteboard = NSPasteboard(name: .init("macshot-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let folder = try LibraryFixture.take(in: root), movie = folder.appendingPathComponent("Take.mp4")
        ClipboardFile.keep(movie, on: pasteboard)
        XCTAssertTrue(ClipboardFile.isIn(folder))
        XCTAssertNil(TakeRemoval.use(of: folder))
        var hold: ScratchHold? = ScratchHold(movie)
        XCTAssertEqual(use(folder), .copying)
        pasteboard.clearContents()
        XCTAssertFalse(ClipboardFile.isIn(folder))
        XCTAssertEqual(use(folder), .copying)
        XCTAssertNotNil(hold)
        hold = nil
        XCTAssertNil(use(folder))
    }

    func testOnlyATakesFolderIsMoved() throws {
        let elsewhere = try LibraryFixture.take(in: root.deletingLastPathComponent().appendingPathComponent("Elsewhere"))
        for folder in [root!, elsewhere, root.appendingPathComponent("My folder")] {
            XCTAssertThrowsError(try TakeRemoval.moveToTrash(folder, root: root, trash: trash)) { XCTAssertFalse($0 is TakeRemoval.InUse) }
        }
        XCTAssertEqual(trashed, [])
    }
}
