import Cocoa

/// The overlay while a scroll capture runs: a frame around the live page that
/// lets clicks and scrolling through. The bar and the keys are in
/// `ScrollCaptureControls`, the capture itself in `ScrollCaptureCoordinator`.
extension OverlayView {

    enum ScrollCaptureKeyAction: Equatable { case cancel, stop, stopAndCopy, toggleAutoScroll, undoLastPart }

    /// What a key does during a scroll capture. Escape cancels, ⌃⌥A turns Auto
    /// Scroll on and off and ⌃⌥Z takes the last part back, whichever app is
    /// active. The rest needs macshot to be active: Return or Enter finishes
    /// like Done, ⌘C finishes and copies the image, Space is ⌃⌥A and Undo ⌃⌥Z.
    static func scrollCaptureKeyAction(for event: NSEvent) -> ScrollCaptureKeyAction? {
        switch event.keyCode {
        case 53: return .cancel
        case 49: return KeyboardShortcutMatcher.modifiers(in: event).isEmpty ? .toggleAutoScroll : nil
        case 36, 76: return KeyboardShortcutMatcher.modifiers(in: event).isEmpty ? .stop : nil
        default: break
        }
        if KeyboardShortcutMatcher.matches(event, character: "c", modifiers: .command) { return .stopAndCopy }
        if KeyboardShortcutMatcher.matches(event, character: "a", modifiers: [.control, .option]) { return .toggleAutoScroll }
        if KeyboardShortcutMatcher.matches(event, character: "z", modifiers: [.control, .option])
            || EditorCommandShortcutManager.action(for: event) == .undo { return .undoLastPart }
        return nil
    }

    func startScrollCaptureMode() {
        // One that still runs would keep its keys and its event tap for good.
        stopScrollCaptureMode()
        cancelRedactions()
        isScrollCapturing = true
        updateResolutionBox()  // hide the box during scroll capture
        window?.ignoresMouseEvents = true
        let area = window.map {
            ScrollCaptureController.fromTopLeft($0.convertToScreen(convert(selectionRect, to: nil)),
                                                screenHeight: NSScreen.screens.first?.frame.height ?? $0.frame.maxY)
        } ?? .zero
        scrollCaptureControls = ScrollCaptureControls(sources: scrollCaptureSources, area: area, isOurs: { [weak self] event in
            event.window == nil || event.window === self?.window || event.window is ScrollCaptureHUDPanel
        }) { [weak self] in self?.perform($0) }
        showScrollCapture(ScrollCaptureStatus())
        needsDisplay = true
    }

    private func perform(_ action: ScrollCaptureKeyAction) {
        switch action {
        case .cancel: overlayDelegate?.overlayViewDidRequestCancelScrollCapture()
        case .stop: overlayDelegate?.overlayViewDidRequestStopScrollCapture()
        case .stopAndCopy: overlayDelegate?.overlayViewDidRequestCopyScrollCapture()
        case .toggleAutoScroll: overlayDelegate?.overlayViewDidRequestToggleAutoScroll()
        case .undoLastPart: overlayDelegate?.overlayViewDidRequestUndoScrollPart()
        }
    }

    func showScrollCapture(_ status: ScrollCaptureStatus) {
        guard let window else { return }
        scrollCaptureControls?.show(status, nextTo: selectionRect, in: window)
    }

    func stopScrollCaptureMode() {
        guard isScrollCapturing else { return }
        isScrollCapturing = false
        scrollCaptureControls?.stop()
        scrollCaptureControls = nil
        window?.ignoresMouseEvents = false
        needsDisplay = true
    }

    /// The session is over for this overlay, and with it a scroll capture that
    /// still runs: its Space is gone, or another capture starts.
    func endScrollCaptureWithTheSession() {
        guard isScrollCapturing else { return }
        stopScrollCaptureMode()
        overlayDelegate?.overlayViewDidInterruptScrollCapture()
    }
}
