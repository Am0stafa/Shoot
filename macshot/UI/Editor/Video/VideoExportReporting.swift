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
    /// A toast that follows one upload from its progress to its result; nil
    /// when none can be shown.
    func uploadProgressToast() -> (any VideoUploadToast)?
    #endif
}

#if !OFFLINE
/// A toast following one upload: its progress, then its link. An error goes
/// to the app's failure toast instead (see `VideoUploadReporter.finish`).
@MainActor
protocol VideoUploadToast: AnyObject {
    /// False once it is gone: clicked away, or replaced by a newer toast.
    var isShowing: Bool { get }
    func showProgress(_ fraction: Double)
    func showLink(_ link: String)
    /// Takes the toast away.
    func close()
}
#endif

/// Reports an export's result whether or not its editor is still open. It
/// holds captured values and a weak editor, so a job never keeps a closed
/// editor alive, and a closed editor never swallows a result: the editor's
/// status line while it exists, plus a toast when its window isn't on screen.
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
}

#if !OFFLINE
/// One upload's progress and result. Progress goes to the editor's status
/// line, and to a toast whenever the editor is closed or off screen; that
/// toast then shows the link, so a long upload never runs without anything
/// on screen. An error closes it and goes where every failure goes.
@MainActor
final class VideoUploadReporter {
    private let reporter: VideoExportReporter
    private let destination: String
    private var toast: (any VideoUploadToast)?
    /// A progress toast that was clicked away or replaced doesn't come back
    /// for this upload. Its result still gets a toast of its own.
    private var toastWasClosed = false

    /// - Parameter destination: Where the upload goes ("Drive", "S3").
    init(reporter: VideoExportReporter, destination: String) {
        self.reporter = reporter
        self.destination = destination
    }

    func progress(_ fraction: Double) {
        let fraction = fraction.isFinite ? max(0, min(1, fraction)) : 0
        let message = String(format: L("Uploading to %@... %d%%"), destination, Int(fraction * 100))
        reporter.owner?.showExportStatus(message, isError: false, persist: true)
        // A toast appears while the editor is away and, once shown, follows
        // the upload to its result even if the editor comes back.
        if toast == nil, !toastWasClosed, reporter.owner?.showsExportStatus != true {
            toast = reporter.notifier.uploadProgressToast()
        }
        guard let toast else { return }
        guard toast.isShowing else {
            self.toast = nil
            toastWasClosed = true
            return
        }
        toast.showProgress(fraction)
    }

    /// The link goes on the clipboard either way. The result replaces the
    /// progress wherever it was shown. An error is never left in the progress
    /// toast, which the next export's toast replaces: the toast closes, and
    /// the error goes to the status line, and to the failure toast when the
    /// editor isn't on screen.
    func finish(_ result: Result<String, Error>, pasteboard: NSPasteboard = .general) {
        let progressToast = toast.flatMap { $0.isShowing ? $0 : nil }
        toast = nil
        switch result {
        case .success(let link):
            pasteboard.clearContents()
            pasteboard.setString(link, forType: .string)
            reporter.report(L("Uploaded! Link copied."), isError: false) {
                if progressToast == nil { reporter.notifier.uploadSucceeded(link: link) }
            }
            progressToast?.showLink(link)
        case .failure(let error):
            progressToast?.close()
            reporter.failed(String(format: L("Upload failed: %@"), error.localizedDescription))
        }
    }
}
#endif

/// Toasts for export results nobody would otherwise see.
@MainActor
struct VideoExportToasts: VideoExportNotifying {
    /// Shown toasts stay alive until they dismiss themselves.
    private static var visible: [UploadToastController] = []
    /// Whether the toasts are off screen for now (see `setHidden`).
    private(set) static var isHidden = false
    /// Called whenever a toast comes or goes, so the app can keep the
    /// recovered-recordings notice from covering it (`ToastVisibility`).
    static var visibilityDidChange: (() -> Void)?

    /// Whether a toast is up, on screen or hidden for now.
    static var isShowing: Bool { !visible.isEmpty }

    /// Takes the toasts off screen while macshot captures the screen or the
    /// failure toast is up, and brings them back (`ToastVisibility`). A toast
    /// that comes meanwhile starts off screen.
    static func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        for toast in visible { toast.setTemporarilyHidden(hidden) }
    }

    /// Usable as a default argument, which is evaluated off the main actor.
    nonisolated init() {}

    func exportFailed(_ message: String) {
        (NSApp.delegate as? AppDelegate)?.showFailureToast(message)
    }

    /// A result with one thing left to do, which the toast's button does.
    static func offer(_ message: String, actionTitle: String, action: @escaping () -> Void) {
        present { $0.showMessage(message, actionTitle: actionTitle, action: action) }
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

    func uploadProgressToast() -> (any VideoUploadToast)? {
        Self.present(status: String(format: L("Uploading... %d%%"), 0)).map(UploadProgressToast.init)
    }
    #endif

    /// One toast at a time, like the app's failure toast; nil without a
    /// display, where a toast could never show or dismiss itself.
    @discardableResult
    private static func present(status: String = "",
                                _ configure: (UploadToastController) -> Void = { _ in }) -> UploadToastController? {
        guard NSScreen.preferred != nil else { return nil }
        // Replaced, not gone: the app hears once, below, that a toast is up.
        let replaced = Self.visible
        Self.visible.removeAll()
        for shown in replaced {
            shown.onDismiss = nil
            shown.dismiss()
        }
        let toast = UploadToastController()
        Self.visible.append(toast)
        toast.onDismiss = { [weak toast] in
            Self.visible.removeAll { $0 === toast }
            Self.visibilityDidChange?()
        }
        toast.setTemporarilyHidden(isHidden)
        toast.show(status: status)
        configure(toast)
        Self.visibilityDidChange?()
        return toast
    }
}

#if !OFFLINE
/// An upload's progress toast. The toast list owns the toast, so once it is
/// dismissed this reads as gone.
@MainActor
private final class UploadProgressToast: VideoUploadToast {
    private weak var toast: UploadToastController?
    init(_ toast: UploadToastController) { self.toast = toast }
    var isShowing: Bool { toast != nil }
    func showProgress(_ fraction: Double) { toast?.updateProgress(fraction) }
    func showLink(_ link: String) { toast?.showSuccess(link: link, deleteURL: "") }
    func close() { toast?.dismiss() }
}
#endif

/// Puts an exported video on the clipboard: its bytes for apps that paste
/// media data (up to 150 MB) plus the file. The file is a published copy
/// that outlives the editor.
enum VideoExportClipboard {
    static let inlineByteLimit: UInt64 = 150_000_000

    /// Returns false, writing nothing, when something was copied since
    /// `moment` (when this copy was asked for): a copy
    /// that finishes minutes later never replaces what was copied meanwhile.
    @discardableResult
    static func copy(_ url: URL, type contentType: UTType = .mpeg4Movie, to pasteboard: NSPasteboard = .general,
                     ifUnchangedSince moment: ClipboardMoment? = nil) -> Bool {
        if let moment, !moment.isCurrent { return false }
        pasteboard.clearContents()
        let type = NSPasteboard.PasteboardType(contentType.identifier)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? UInt64.max
        if bytes <= inlineByteLimit, let data = try? Data(contentsOf: url) {
            let item = NSPasteboardItem()
            item.setData(data, forType: type)
            item.setString(url.absoluteString, forType: .fileURL)
            pasteboard.writeObjects([item])
        } else {
            pasteboard.writeObjects([url as NSURL])
        }
        ClipboardFile.keep(url, on: pasteboard)
        return true
    }
}
