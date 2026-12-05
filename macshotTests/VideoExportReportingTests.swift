import AppKit
import UniformTypeIdentifiers
import XCTest

/// Exports outlive their editor, and so must their results: a save, copy or
/// upload that finishes after the window closed is still reported, and a
/// published file is still handed to the user.
@MainActor
final class VideoExportReportingTests: XCTestCase {
    private final class Editor: VideoExportOwner {
        var onScreen = true
        var statuses: [(message: String, isError: Bool, persist: Bool)] = []
        var saves: [(url: URL, revision: UInt64)] = []
        var showsExportStatus: Bool { onScreen }
        func showExportStatus(_ message: String, isError: Bool, persist: Bool) {
            statuses.append((message, isError, persist))
        }
        func exportDidSave(to url: URL, revision: UInt64) { saves.append((url, revision)) }
    }

    private final class Toasts: VideoExportNotifying {
        var failures: [String] = []
        var successes: [(message: String, revealing: URL?)] = []
        var links: [String] = []
        func exportFailed(_ message: String) { failures.append(message) }
        func exportSucceeded(_ message: String, revealing url: URL?) { successes.append((message, url)) }
        #if !OFFLINE
        var progressToasts: [ProgressToast] = []
        func uploadSucceeded(link: String) { links.append(link) }
        func uploadProgressToast() -> (any VideoUploadToast)? {
            let toast = ProgressToast()
            progressToasts.append(toast)
            return toast
        }
        #endif
    }

    #if !OFFLINE
    private final class ProgressToast: VideoUploadToast {
        var isShowing = true
        var progress: [Double] = []
        var link: String?
        var closed = false
        func showProgress(_ fraction: Double) { progress.append(fraction) }
        func showLink(_ link: String) { self.link = link }
        func close() { closed = true; isShowing = false }
    }
    #endif

    private final class Gate {
        private var open = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func release() { open = true; waiter?.resume(); waiter = nil }
    }

    private var directory: URL!
    private let cleanup = DispatchQueue(label: "macshot.tests.export-reporting")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        cleanup.sync {}
        try FileManager.default.removeItem(at: directory)
    }

    func testASaveThatFailsAfterTheEditorClosesIsStillReported() async throws {
        let coordinator = MediaExportCoordinator()
        let toasts = Toasts(), gate = Gate()
        var editor: Editor? = Editor()
        weak var closed: Editor?
        closed = editor
        let source = directory.appendingPathComponent("take.mp4")
        try Data("take".utf8).write(to: source)
        let snapshot = try VideoSourceSnapshot.prepare(url: source, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: cleanup)
        let reporter = VideoExportReporter(owner: editor, notifier: toasts)
        let destination = directory.appendingPathComponent("Export.mp4")
        coordinator.start(title: "save", status: "test", operation: { _, _ in
            await gate.wait()
            throw CocoaError(.fileWriteOutOfSpace)
        }, completion: { result in
            reporter.finishSave(result, destination: destination, revision: 1, snapshot: snapshot)
        })
        editor = nil
        XCTAssertNil(closed, "a running export must not keep its editor alive")
        gate.release()
        await coordinator.waitUntilIdle()
        XCTAssertEqual(toasts.failures.count, 1)
        XCTAssertTrue(toasts.failures.first?.contains(CocoaError(.fileWriteOutOfSpace).localizedDescription) == true,
                      "\(toasts.failures)")
        XCTAssertTrue(toasts.successes.isEmpty)
    }

    func testASaveThatSucceedsAfterTheEditorClosesKeepsItsFileAndSaysWhere() async throws {
        final class Holder { var snapshot: VideoSourceSnapshot? }
        let coordinator = MediaExportCoordinator()
        let toasts = Toasts(), gate = Gate(), holder = Holder()
        var editor: Editor? = Editor()
        // A disposable source (deleteOnClose) saved back over itself: unless
        // the snapshot hears of the save, releasing it deletes the new file.
        let source = directory.appendingPathComponent("disposable.mp4")
        try Data("old take".utf8).write(to: source)
        holder.snapshot = try VideoSourceSnapshot.prepare(url: source, deleteOnClose: true,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: cleanup)
        let reporter = VideoExportReporter(owner: editor, notifier: toasts)
        coordinator.start(title: "save", status: "test", operation: { cancellation, _ in
            await gate.wait()
            let save = try AtomicMediaSave(destinationURL: source)
            try Data("published".utf8).write(to: save.stagingURL)
            try save.commit(beforePublish: { try cancellation.beginPublication() })
        }, completion: { result in
            reporter.finishSave(result, destination: source, revision: 7, snapshot: holder.snapshot!)
            holder.snapshot = nil   // The last reference: its lease cleans up now.
        })
        editor = nil
        gate.release()
        await coordinator.waitUntilIdle()
        XCTAssertNil(holder.snapshot)
        cleanup.sync {}
        XCTAssertEqual(try Data(contentsOf: source), Data("published".utf8), "the saved file was deleted on close")
        XCTAssertEqual(toasts.successes.count, 1)
        XCTAssertEqual(toasts.successes.first?.revealing, source)
        XCTAssertTrue(toasts.successes.first?.message.contains("disposable.mp4") == true)
        XCTAssertTrue(toasts.failures.isEmpty)
    }

    func testAnOpenEditorShowsResultsInItsStatusLineAndAHiddenOneGetsAToast() throws {
        let toasts = Toasts(), editor = Editor()
        let source = directory.appendingPathComponent("take.mp4")
        try Data("take".utf8).write(to: source)
        let snapshot = try VideoSourceSnapshot.prepare(url: source, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), cleanupQueue: cleanup)
        let reporter = VideoExportReporter(owner: editor, notifier: toasts)
        let destination = directory.appendingPathComponent("Export.mp4")
        reporter.finishSave(.success(()), destination: destination, revision: 3, snapshot: snapshot)
        XCTAssertEqual(editor.saves.map(\.url), [destination])
        XCTAssertEqual(editor.saves.map(\.revision), [3])
        XCTAssertEqual(editor.statuses.map(\.isError), [false])
        XCTAssertEqual(editor.statuses.map(\.persist), [false], "a result replaces the progress line and fades")
        XCTAssertTrue(toasts.successes.isEmpty && toasts.failures.isEmpty)
        // Cancelling is the user's own doing: nothing to report.
        reporter.finishSave(.failure(CancellationError()), destination: destination, revision: 3, snapshot: snapshot)
        XCTAssertEqual(editor.statuses.count, 1)
        // Minimized or hidden: the status line would go unseen, so a toast
        // reports it too.
        editor.onScreen = false
        reporter.finishSave(.failure(CocoaError(.fileWriteNoPermission)), destination: destination, revision: 3,
                            snapshot: snapshot)
        XCTAssertEqual(toasts.failures.count, 1)
        XCTAssertTrue(toasts.successes.isEmpty)
    }

    /// A minimized editor must not come back still reading "Exporting...
    /// 100%": the result replaces its progress line as well as showing a
    /// toast, for successes and failures alike.
    func testAHiddenEditorsProgressLineEndsWithTheResult() throws {
        let toasts = Toasts(), editor = Editor()
        editor.onScreen = false
        let reporter = VideoExportReporter(owner: editor, notifier: toasts)
        let saved = directory.appendingPathComponent("Saved.mp4")
        editor.showExportStatus("Exporting... 100%", isError: false, persist: true)
        reporter.succeeded("Saved to Saved.mp4", revealing: saved)
        XCTAssertEqual(editor.statuses.last?.message, "Saved to Saved.mp4")
        XCTAssertEqual(editor.statuses.last?.isError, false)
        XCTAssertEqual(editor.statuses.last?.persist, false)
        XCTAssertEqual(toasts.successes.map(\.message), ["Saved to Saved.mp4"])
        XCTAssertEqual(toasts.successes.first?.revealing, saved)

        editor.showExportStatus("Exporting... 40%", isError: false, persist: true)
        reporter.failed("Export failed: disk full")
        XCTAssertEqual(editor.statuses.last?.message, "Export failed: disk full")
        XCTAssertEqual(editor.statuses.last?.isError, true)
        XCTAssertEqual(editor.statuses.last?.persist, false)
        XCTAssertEqual(toasts.failures, ["Export failed: disk full"])
    }

    func testATemporaryRenderReportsFailuresAndRemovesItsFolder() throws {
        let toasts = Toasts()
        let reporter = VideoExportReporter(owner: nil, notifier: toasts)
        for error: Error in [CocoaError(.fileWriteOutOfSpace), CancellationError()] {
            let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("partial".utf8).write(to: folder.appendingPathComponent("render.mp4"))
            var ran = false
            reporter.finishTemporary(.failure(error), folder: folder) { ran = true }
            XCTAssertFalse(ran)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        }
        XCTAssertEqual(toasts.failures.count, 1, "a cancelled render is not an error")
        var ran = false
        reporter.finishTemporary(.success(()), folder: directory) { ran = true }
        XCTAssertTrue(ran, "a finished render is used (copied or uploaded) even with the editor gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    }

    private func scratchPasteboard() -> NSPasteboard {
        let name = NSPasteboard.Name("macshot.tests.\(UUID().uuidString)")
        addTeardownBlock { NSPasteboard(name: name).releaseGlobally() }
        return NSPasteboard(name: name)
    }

    /// A copy that renders for minutes, maybe after its editor closed, never
    /// replaces what the user copied meanwhile.
    func testACopyThatFinishesAfterTheClipboardChangedWritesNothing() throws {
        let file = directory.appendingPathComponent("take.mp4")
        try Data("movie".utf8).write(to: file)
        let pasteboard = scratchPasteboard()
        let requested = pasteboard.changeCount
        pasteboard.clearContents()
        pasteboard.setString("copied meanwhile", forType: .string)
        XCTAssertFalse(VideoExportClipboard.copy(file, isGIF: false, to: pasteboard, ifUnchangedSince: requested))
        XCTAssertEqual(pasteboard.string(forType: .string), "copied meanwhile")

        let unchanged = pasteboard.changeCount
        XCTAssertTrue(VideoExportClipboard.copy(file, isGIF: false, to: pasteboard, ifUnchangedSince: unchanged))
        XCTAssertEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier)),
                       Data("movie".utf8))
    }

    #if !OFFLINE
    private func uploading(_ fraction: Double, to destination: String) -> String {
        String(format: L("Uploading to %@... %d%%"), destination, Int(fraction * 100))
    }

    func testAnUploadThatFinishesAfterTheEditorClosesStillDeliversItsLink() throws {
        let toasts = Toasts()
        var editor: Editor? = Editor()
        let reporter = VideoExportReporter(owner: editor, notifier: toasts)
        editor = nil
        let pasteboard = scratchPasteboard()
        VideoUploadReporter(reporter: reporter, destination: "Drive")
            .finish(.success("https://example.com/video.mp4"), pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/video.mp4")
        XCTAssertEqual(toasts.links, ["https://example.com/video.mp4"])
        VideoUploadReporter(reporter: reporter, destination: "Drive")
            .finish(.failure(URLError(.notConnectedToInternet)), pasteboard: pasteboard)
        XCTAssertEqual(toasts.failures.count, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/video.mp4")
    }

    /// Closing the editor mid-upload used to leave nothing on screen until the
    /// final toast, so the same upload could be started again. Progress now
    /// moves to a toast, which then shows the link.
    func testAnUploadShowsItsProgressInAToastOnceTheEditorIsGone() throws {
        let toasts = Toasts()
        var editor: Editor? = Editor()
        let upload = VideoUploadReporter(reporter: VideoExportReporter(owner: editor, notifier: toasts),
                                         destination: "Drive")
        upload.progress(0.1)
        XCTAssertEqual(editor?.statuses.last?.message, uploading(0.1, to: "Drive"))
        XCTAssertEqual(editor?.statuses.last?.persist, true)
        XCTAssertTrue(toasts.progressToasts.isEmpty, "the status line shows it while the editor is on screen")

        editor = nil
        upload.progress(0.5)
        upload.progress(0.75)
        XCTAssertEqual(toasts.progressToasts.count, 1, "one toast follows the upload")
        let toast = try XCTUnwrap(toasts.progressToasts.first)
        XCTAssertEqual(toast.progress, [0.5, 0.75])

        let pasteboard = scratchPasteboard()
        upload.finish(.success("https://example.com/take.mp4"), pasteboard: pasteboard)
        XCTAssertEqual(toast.link, "https://example.com/take.mp4", "the progress toast becomes the link toast")
        XCTAssertTrue(toasts.links.isEmpty, "no second toast for the same result")
        XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/take.mp4")
    }

    func testAMinimizedEditorsUploadEndsInItsStatusLine() throws {
        let toasts = Toasts(), editor = Editor()
        let upload = VideoUploadReporter(reporter: VideoExportReporter(owner: editor, notifier: toasts),
                                         destination: "S3")
        editor.onScreen = false
        upload.progress(0.3)
        let toast = try XCTUnwrap(toasts.progressToasts.first)
        XCTAssertEqual(toast.progress, [0.3])
        // The hidden status line keeps counting, for when the window returns.
        XCTAssertEqual(editor.statuses.last?.message, uploading(0.3, to: "S3"))

        editor.onScreen = true
        upload.progress(0.9)
        XCTAssertEqual(editor.statuses.last?.message, uploading(0.9, to: "S3"))
        XCTAssertEqual(toast.progress, [0.3, 0.9], "a shown toast keeps following the upload")
        XCTAssertEqual(toasts.progressToasts.count, 1)
        upload.finish(.failure(URLError(.timedOut)), pasteboard: scratchPasteboard())
        XCTAssertTrue(toast.closed, "a toast left showing progress doesn't keep reading 90%")
        XCTAssertEqual(editor.statuses.last?.isError, true)
        XCTAssertEqual(editor.statuses.last?.persist, false, "the line no longer reads 90%")
        XCTAssertTrue(toasts.failures.isEmpty, "the editor on screen shows the error")
    }

    /// An upload's error used to stay in its progress toast, which the next
    /// export's result toast replaced before anyone read it. It goes to the
    /// failure toast, which nothing but another failure replaces.
    func testAnUploadFailureGoesToTheFailureToastNotItsProgressToast() throws {
        let toasts = Toasts()
        let upload = VideoUploadReporter(reporter: VideoExportReporter(owner: nil, notifier: toasts),
                                         destination: "Drive")
        upload.progress(0.4)
        let toast = try XCTUnwrap(toasts.progressToasts.first)
        upload.finish(.failure(URLError(.networkConnectionLost)), pasteboard: scratchPasteboard())
        XCTAssertTrue(toast.closed)
        XCTAssertEqual(toasts.failures,
                       [String(format: L("Upload failed: %@"), URLError(.networkConnectionLost).localizedDescription)])
    }

    func testAProgressToastClickedAwayStaysAwayButTheResultIsStillShown() throws {
        let toasts = Toasts()
        let upload = VideoUploadReporter(reporter: VideoExportReporter(owner: nil, notifier: toasts),
                                         destination: "Drive")
        upload.progress(0.2)
        let toast = try XCTUnwrap(toasts.progressToasts.first)
        toast.isShowing = false
        upload.progress(0.4)
        upload.progress(0.6)
        XCTAssertEqual(toasts.progressToasts.count, 1, "a closed progress toast doesn't come back")
        XCTAssertEqual(toast.progress, [0.2])
        upload.finish(.success("https://example.com/late.mp4"), pasteboard: scratchPasteboard())
        XCTAssertNil(toast.link)
        XCTAssertEqual(toasts.links, ["https://example.com/late.mp4"], "the result gets a toast of its own")
    }

    func testAnUploadSeenInTheEditorNeedsNoToast() throws {
        let toasts = Toasts(), editor = Editor()
        let upload = VideoUploadReporter(reporter: VideoExportReporter(owner: editor, notifier: toasts),
                                         destination: "Drive")
        upload.progress(.nan)
        upload.progress(1.4)
        XCTAssertEqual(editor.statuses.map(\.message), [uploading(0, to: "Drive"), uploading(1, to: "Drive")])
        upload.finish(.success("https://example.com/seen.mp4"), pasteboard: scratchPasteboard())
        XCTAssertEqual(editor.statuses.last?.message, L("Uploaded! Link copied."))
        XCTAssertEqual(editor.statuses.last?.persist, false)
        XCTAssertTrue(toasts.progressToasts.isEmpty && toasts.links.isEmpty && toasts.failures.isEmpty)
    }
    #endif
}
