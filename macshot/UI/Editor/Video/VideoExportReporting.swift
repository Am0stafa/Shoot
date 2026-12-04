import AppKit
import UniformTypeIdentifiers

/// The editor an export started from, while it exists.
@MainActor
protocol VideoExportOwner: AnyObject {
    /// Whether a status message would be seen (the window is on screen).
    var showsExportStatus: Bool { get }
    /// `persist` keeps a progress message until the next message replaces it.
    func showExportStatus(_ message: String, isError: Bool, persist: Bool)
    /// A save of the project as it was at `revision` was published at `url`.
    func exportDidSave(to url: URL, revision: UInt64)
}

/// App-level reporting for results whose editor is gone or hidden.
@MainActor
protocol VideoExportNotifying {
    func exportFailed(_ message: String)
    func exportSucceeded(_ message: String, revealing url: URL?)
    #if !OFFLINE
    func uploadSucceeded(link: String)
    #endif
}

/// Reports an export's result whether or not its editor is still open. It
/// holds captured values and a weak editor, so a job never keeps a closed
/// editor alive, and a closed editor never swallows a result: the status line
/// while the window is on screen, a toast otherwise.
@MainActor
struct VideoExportReporter {
    weak var owner: VideoExportOwner?
    let notifier: any VideoExportNotifying

    init(owner: VideoExportOwner?, notifier: any VideoExportNotifying = VideoExportToasts()) {
        self.owner = owner
        self.notifier = notifier
    }

    func succeeded(_ message: String, revealing url: URL? = nil) {
        report(message, isError: false) { notifier.exportSucceeded(message, revealing: url) }
    }

    func failed(_ message: String) {
        report(message, isError: true) { notifier.exportFailed(message) }
    }

    /// The result replaces the editor's progress line even while the window
    /// is minimized or hidden, so it never comes back still reading
    /// "Exporting... 100%". `toast` runs when the window isn't on screen.
    func report(_ message: String, isError: Bool, toast: () -> Void) {
        let seen = owner?.showsExportStatus == true
        owner?.showExportStatus(message, isError: isError, persist: false)
        if !seen { toast() }
    }

    /// A save's result. The source always learns of a published file, so a
    /// closed editor's cleanup can't delete it; cancellation is not reported.
    func finishSave(_ result: Result<Void, Error>, destination: URL, revision: UInt64, snapshot: VideoSourceSnapshot) {
        switch result {
        case .success:
            snapshot.didSave(at: destination)
            owner?.exportDidSave(to: destination, revision: revision)
            succeeded(String(format: L("Saved to %@"), destination.lastPathComponent), revealing: destination)
        case .failure(let error):
            guard !(error is CancellationError) else { return }
            failed(L("Save failed") + ": " + error.localizedDescription)
        }
    }

    /// A render to a private temporary `folder`: `then` runs on success; a
    /// failure removes the folder and is reported.
    func finishTemporary(_ result: Result<Void, Error>, folder: URL, then: () -> Void) {
        switch result {
        case .success:
            then()
        case .failure(let error):
            try? FileManager.default.removeItem(at: folder)
            guard !(error is CancellationError) else { return }
            failed(L("Export failed") + ": " + error.localizedDescription)
        }
    }

    #if !OFFLINE
    /// An upload's result: the link goes on the clipboard either way.
    func finishUpload(_ result: Result<String, Error>, pasteboard: NSPasteboard = .general) {
        switch result {
        case .success(let link):
            pasteboard.clearContents()
            pasteboard.setString(link, forType: .string)
            report(L("Uploaded! Link copied."), isError: false) { notifier.uploadSucceeded(link: link) }
        case .failure(let error):
            failed(String(format: L("Upload failed: %@"), error.localizedDescription))
        }
    }
    #endif
}

/// Toasts for export results nobody would otherwise see.
@MainActor
struct VideoExportToasts: VideoExportNotifying {
    /// Shown toasts stay alive until they dismiss themselves.
    private static var visible: [UploadToastController] = []

    /// Usable as a default argument, which is evaluated off the main actor.
    nonisolated init() {}

    func exportFailed(_ message: String) {
        (NSApp.delegate as? AppDelegate)?.showFailureToast(message)
    }

    func exportSucceeded(_ message: String, revealing url: URL?) {
        Self.present { toast in
            guard let url else { toast.showMessage(message); return }
            toast.showMessage(message, actionTitle: L("Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    #if !OFFLINE
    func uploadSucceeded(link: String) {
        Self.present { $0.showSuccess(link: link, deleteURL: "") }
    }
    #endif

    private static func present(_ configure: (UploadToastController) -> Void) {
        // Without a display the toast could never show or dismiss itself.
        guard NSScreen.preferred != nil else { return }
        // One result at a time, like the app's failure toast.
        for shown in Self.visible { shown.dismiss() }
        let toast = UploadToastController()
        Self.visible.append(toast)
        toast.onDismiss = { [weak toast] in Self.visible.removeAll { $0 === toast } }
        toast.show(status: "")
        configure(toast)
    }
}

/// Puts an exported video on the clipboard: its bytes for apps that paste
/// media data (up to 150 MB) plus the file. The file is a published copy
/// that outlives the editor.
enum VideoExportClipboard {
    static let inlineByteLimit: UInt64 = 150_000_000

    static func copy(_ url: URL, isGIF: Bool, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let type = isGIF ? NSPasteboard.PasteboardType("com.compuserve.gif")
                         : NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? UInt64.max
        if bytes <= inlineByteLimit, let data = try? Data(contentsOf: url) {
            let item = NSPasteboardItem()
            item.setData(data, forType: type)
            item.setString(url.absoluteString, forType: .fileURL)
            pasteboard.writeObjects([item])
        } else {
            pasteboard.writeObjects([url as NSURL])
        }
    }
}
