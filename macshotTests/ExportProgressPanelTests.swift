import Cocoa
import XCTest

/// Esc no longer cancels an export, so the progress panel's Cancel has to stay
/// within reach: above its editor, also after a capture hid and brought back
/// macshot's windows, and on its own once the editor is closed. These tests
/// drive the real panel over a window that is on screen but fully transparent.
@MainActor
final class ExportProgressPanelTests: XCTestCase {
    private var job: MediaExportCoordinator.Job?
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        job?.cancel()
        job = nil
        windows.forEach { $0.close() }
        windows = []
    }

    private func editorWindow() throws -> NSWindow {
        _ = NSApplication.shared
        guard let screen = NSScreen.preferred else { throw XCTSkip("no screen in this environment") }
        let window = NSWindow(contentRect: NSRect(origin: screen.visibleFrame.origin, size: NSSize(width: 480, height: 300)),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderFront(nil)
        windows.append(window)
        try XCTSkipUnless(window.isVisible, "windows can't be shown in this environment")
        return window
    }

    /// An export that runs until it is cancelled, with its panel above `editor`.
    private func panelOfARunningExport(above editor: NSWindow) async throws -> NSWindow {
        let job = MediaExportCoordinator().start(title: "take.mp4", status: "Exporting", operation: { _, _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }, completion: { _ in })
        self.job = job
        MediaExportProgressController.show(for: job, above: editor)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while editor.childWindows?.isEmpty != false, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let panel = try XCTUnwrap(editor.childWindows?.first, "the panel belongs to its editor")
        panel.alphaValue = 0
        windows.append(panel)
        XCTAssertTrue(panel.isVisible)
        return panel
    }

    /// macshot's windows, front to back.
    private func isAbove(_ front: NSWindow, _ back: NSWindow) throws -> Bool {
        let order = (NSWindow.windowNumbers(options: []) ?? []).map(\.intValue)
        guard let a = order.firstIndex(of: front.windowNumber), let b = order.firstIndex(of: back.windowNumber) else {
            throw XCTSkip("the window order can't be read in this environment")
        }
        return a < b
    }

    func testThePanelIsAboveItsEditorAgainAfterACapture() async throws {
        let editor = try editorWindow()
        let panel = try await panelOfARunningExport(above: editor)

        let stashed = AppDelegate.windowsToStash(from: [editor, panel])
        for window in stashed { window.orderOut(nil) }
        XCTAssertFalse(editor.isVisible)
        XCTAssertFalse(panel.isVisible, "it would be in the screenshot")

        for window in stashed { window.orderBack(nil) }
        XCTAssertTrue(editor.isVisible)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.parent === editor, "clicking the editor would cover its only Cancel")
        XCTAssertTrue(try isAbove(panel, editor))
    }

    func testThePanelStaysOnScreenWhenItsEditorCloses() async throws {
        let editor = try editorWindow()
        let panel = try await panelOfARunningExport(above: editor)
        editor.close()
        XCTAssertTrue(panel.isVisible, "the export goes on, and so must its Cancel")
        XCTAssertNil(panel.parent)
        // Now it is a window of its own, which a capture puts away itself.
        XCTAssertEqual(AppDelegate.windowsToStash(from: [editor, panel]), [panel])
    }

    func testACaptureLeavesAloneWhatIsHiddenOrNotAWindowOfItsOwn() throws {
        let editor = try editorWindow()
        let hidden = try editorWindow()
        hidden.orderOut(nil)
        let toast = NSPanel(contentRect: editor.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        toast.isReleasedWhenClosed = false
        toast.alphaValue = 0
        toast.orderFront(nil)
        windows.append(toast)
        XCTAssertEqual(AppDelegate.windowsToStash(from: [editor, hidden, toast]), [editor])
    }
}
