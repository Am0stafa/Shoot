import AppKit

/// What an open image editor shows. Asking for something that is already open
/// brings that window forward instead of opening another one: two editors on
/// one capture overwrite each other's saves.
struct OpenEditorIdentity {
    /// The history entry the editor saves to, once it has one.
    var historyEntryID: String?
    /// When the editor was opened straight from a capture, else nil.
    var capturedAt: Date?

    static func index(forHistoryEntryID id: String, in editors: [OpenEditorIdentity]) -> Int? {
        editors.firstIndex { $0.historyEntryID == id }
    }

    /// The editor holding the last capture. `newest` is the history's newest
    /// entry, but a capture opened in an editor reaches the history only when
    /// it is first copied or saved: one opened after `newest` was taken is the
    /// last capture.
    static func index(forLastCapture newest: HistoryEntry?, in editors: [OpenEditorIdentity]) -> Int? {
        let since = newest?.timestamp ?? .distantPast
        let captured = editors.enumerated().compactMap { index, editor in editor.capturedAt.map { (index, $0) } }
        if let latest = captured.max(by: { $0.1 < $1.1 }), latest.1 > since { return latest.0 }
        return newest.flatMap { index(forHistoryEntryID: $0.id, in: editors) }
    }
}

extension URL {
    /// One spelling per file, to recognize a file that is already open when
    /// it is opened again through a symbolic link or another path.
    var openFileIdentity: URL { standardizedFileURL.resolvingSymlinksInPath() }
}

extension NSWindow {
    /// Shows an editor window, new or already open: in front, out of the Dock
    /// if it was minimized, and with the keyboard. macshot is activated first.
    /// AppKit makes a window key reliably only in an active app, and trackpad
    /// pinches reach only the key window: the first editor after launch
    /// ignored them until it was clicked.
    func bringEditorForward() {
        NSApp.activate(ignoringOtherApps: true)
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
    }
}
