import Cocoa

/// The one scroll capture that may run: who shows it, and what becomes of it.
///
/// Done, Escape and the end of the page end it while its overlay is up. A change
/// of Space, a display that is unplugged or another capture take the overlay
/// away under it. However it ends, everything it put on the screen or took from
/// the Mac is gone at once.
final class ScrollCaptureCoordinator {

    struct Result {
        let image: NSImage
        /// ⌘C ended it: the image goes to the clipboard whatever the settings say.
        let copyRequested: Bool
        let ending: ScrollCaptureController.Ending
    }

    /// Called once for every capture that began. The result is nil when it was
    /// called off or has nothing to show, the overlay nil when it is gone already.
    var onEnd: (_ result: Result?, _ overlay: OverlayWindowController?) -> Void = { _, _ in }

    /// Replaced by tests, which have no screen to capture.
    var makeController: (_ rect: NSRect, _ screen: NSScreen, _ anchor: CGWindowID) -> ScrollCaptureController = {
        ScrollCaptureController(captureRect: $0, screen: $1, anchor: $2)
    }

    private final class Session {
        deinit {}  // as in Annotation: goes with the capture

        let controller: ScrollCaptureController
        var overlay: OverlayWindowController?
        var preview: ScrollCapturePreviewPanel?
        var copyRequested = false

        init(controller: ScrollCaptureController, overlay: OverlayWindowController) {
            self.controller = controller
            self.overlay = overlay
        }
    }
    private var session: Session?

    var isRunning: Bool { session != nil }
    /// Whether the captured page is still there to see.
    var pageIsOnScreen: Bool { session?.controller.pageIsOnScreen ?? false }
    /// The overlay over the captured area.
    var overlay: OverlayWindowController? { session?.overlay }

    /// - Returns: false when a capture is running already; nothing changes then.
    func begin(on overlay: OverlayWindowController, rect: NSRect, screen: NSScreen) -> Bool {
        guard session == nil else { return false }
        // Frames show what is behind this overlay, the one over the page. Any
        // other display's would do for that by chance only (#112).
        let controller = makeController(rect, screen, overlay.windowNumber)
        let session = Session(controller: controller, overlay: overlay)
        self.session = session
        overlay.setScrollCaptureState(isActive: true)
        if let preview = ScrollCapturePreviewPanel(captureRect: rect, screen: screen) {
            session.preview = preview
            controller.tallestPreview = preview.tallest
            controller.onPreviewUpdated = { [weak preview] in preview?.updatePreview(image: $0) }
            preview.orderFront(nil)
        }
        controller.hudFrame = { [weak overlay] in overlay?.scrollCaptureHUDFrame }
        controller.onStatus = { [weak overlay] in overlay?.showScrollCapture($0) }
        controller.onSessionDone = { [weak self] image in self?.finish(session, with: image) }
        Task { await controller.startSession() }
        return true
    }

    func stop(copying: Bool = false) {
        guard let session else { return }
        if copying { session.copyRequested = true }
        session.controller.stopSession()
    }

    func toggleAutoScroll() { session?.controller.toggleAutoScroll() }

    func undoLastPart() { session?.controller.undoLastPart() }

    /// Ends the capture and throws away what it has.
    func cancel() {
        guard let session else { return }
        session.controller.cancelSession()
        finish(session, with: nil)
    }

    /// The overlay is going away. A long capture isn't lost for that: what it
    /// has beyond the first frame is still delivered.
    func interrupt() {
        guard let session else { return }
        self.session = nil
        clear(session)
        session.overlay = nil
        session.controller.interruptSession()
    }

    private func finish(_ session: Session, with image: NSImage?) {
        if self.session === session { self.session = nil }
        // It holds the session, and with it itself.
        session.controller.onSessionDone = nil
        clear(session)
        onEnd(image.map { Result(image: $0, copyRequested: session.copyRequested, ending: session.controller.ending) }, session.overlay)
    }

    private func clear(_ session: Session) {
        session.controller.onStatus = nil
        session.controller.onPreviewUpdated = nil
        session.preview?.close()
        session.preview = nil
        session.overlay?.setScrollCaptureState(isActive: false)
    }
}
