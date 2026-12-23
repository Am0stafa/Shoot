import Cocoa

/// The window that puts several captures into one picture and opens it in the editor.
@MainActor
final class CombineWindowController: NSObject, NSWindowDelegate {

    private static var open: [CombineWindowController] = []

    /// `picture` is what an open editor would copy, and comes first.
    static func show(_ entries: [HistoryEntry], after picture: CombinableCapture? = nil) {
        let captures = captures(entries, after: picture, in: .shared)
        guard !captures.isEmpty else { return NSSound.beep() }
        let controller = CombineWindowController(captures)
        open.append(controller)
        // Every time, not only for the first window (DockPresence).
        NSApp.setActivationPolicy(.regular)
        controller.window.center()
        controller.window.bringEditorForward()
    }

    /// The finished pictures, with everything on them that was drawn and covered.
    static func captures(_ entries: [HistoryEntry], after picture: CombinableCapture? = nil, in history: ScreenshotHistory) -> [CombinableCapture] {
        (picture.map { [$0] } ?? []) + entries.compactMap { entry in
            var capture = CombinableCapture(file: history.fileURL(for: entry))
            capture?.isFaintlyCovered = history.isFaintlyCovered(id: entry.id)
            return capture
        }
    }

    private let window: NSWindow
    private let view: CombineView

    private init(_ captures: [CombinableCapture]) {
        view = CombineView(captures)
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: true)
        super.init()
        window.title = L("Combine Captures")
        window.contentView = view
        window.contentMinSize = NSSize(width: max(560, view.fittingSize.width), height: 420)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.delegate = self
        view.onCancel = { [weak self] in self?.window.close() }
        view.onFinish = { [weak self] picture in
            // Nothing was saved yet: closing the editor asks, as for any new capture. The editor
            // comes first, so that macshot isn't without a window in between.
            DetachedEditorWindowController.open(image: picture, fromCapture: true, disableBeautify: true,
                                                isFaintlyCovered: captures.contains { $0.isFaintlyCovered })
            self?.window.close()
        }
        view.onFailure = { [weak self] in
            guard let window = self?.window else { return }
            let alert = NSAlert()
            alert.messageText = L("The captures couldn't be combined.")
            alert.informativeText = L("One of them may be damaged, or there isn't enough memory for all of them.")
            alert.beginSheetModal(for: window)
        }
    }

    func windowWillClose(_ notification: Notification) {
        view.stop()
        Self.open.removeAll { $0 === self }
        (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
    }
}
