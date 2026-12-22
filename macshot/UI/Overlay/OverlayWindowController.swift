import Cocoa
import CoreImage
import UniformTypeIdentifiers
import Vision

/// Editable annotation data bundled with a confirmed capture.
struct CaptureAnnotationData {
    let rawImage: NSImage       // screenshot without annotations
    let annotations: [Annotation]
    let editState: CaptureEditState?

    init(rawImage: NSImage, annotations: [Annotation], editState: CaptureEditState? = nil) {
        self.rawImage = rawImage
        self.annotations = annotations
        self.editState = editState
    }
}

private final class ScreenshotOverlayRootView: NSView {
    private let previewLayer = CALayer()
    let overlayView: OverlayView

    init(frame: NSRect, overlayView: OverlayView) {
        self.overlayView = overlayView
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        previewLayer.contentsGravity = .resize
        previewLayer.masksToBounds = true
        layer?.addSublayer(previewLayer)
        overlayView.frame = bounds
        overlayView.autoresizingMask = [.width, .height]
        addSubview(overlayView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }

    func setScreenshotPreviewImage(_ cgImage: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        previewLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        previewLayer.contents = cgImage
        CATransaction.commit()
        overlayView.usesExternalScreenshotPreview = true
    }

    func clearScreenshotPreview() {
        // Instantly, like it was set: a fading frozen frame over the live
        // screen would show both at once.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.contents = nil
        CATransaction.commit()
        overlayView.usesExternalScreenshotPreview = false
    }

    var hasScreenshotPreview: Bool { previewLayer.contents != nil }
}

@MainActor
protocol OverlayWindowControllerDelegate: AnyObject {
    func overlayDidCancel(_ controller: OverlayWindowController)
    func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?, annotationData: CaptureAnnotationData?)
    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?, source: PinSource?)
    func overlayDidRequestOCR(_ controller: OverlayWindowController, result: OCRScanResult, image: NSImage?)
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage, annotationData: CaptureAnnotationData?)
    func overlayDidRequestStartRecording(
        _ controller: OverlayWindowController, rect: NSRect, screen: NSScreen)
    func overlayDidRequestStopRecording(_ controller: OverlayWindowController)
    func overlayDidRequestScrollCapture(
        _ controller: OverlayWindowController, rect: NSRect, screen: NSScreen)
    func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController)
    func overlayDidRequestCancelScrollCapture(_ controller: OverlayWindowController)
    func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController)
    func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController)
    func overlayDidRequestInputMonitoringPermission(_ controller: OverlayWindowController)
    func overlayDidBeginSelection(_ controller: OverlayWindowController)
    func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect)
    func overlayCrossScreenImage(_ controller: OverlayWindowController) -> NSImage?
    func overlayDidChangeSnapMode(_ controller: OverlayWindowController)
    func overlayDidRequestRestoreLastSelection(_ controller: OverlayWindowController)
}

extension OverlayWindowControllerDelegate {
    func overlayDidRequestRestoreLastSelection(_ controller: OverlayWindowController) {}
    func overlayDidRequestCopyScrollCapture(_ controller: OverlayWindowController) {
        overlayDidRequestStopScrollCapture(controller)
    }
}

/// Manages one fullscreen overlay per screen.
/// Does NOT subclass NSWindowController to avoid AppKit retain-cycle issues.
@MainActor
class OverlayWindowController {

    weak var overlayDelegate: OverlayWindowControllerDelegate?
    var capturedWindowTitle: String?
    /// Frontmost app when the capture started (for the `{app}` filename token).
    var capturedAppName: String?

    /// App a capture belongs to: the owner of a snapped window, nil for a
    /// whole-display selection, otherwise the app that was frontmost when the
    /// capture started. Call before `dismiss()`, which resets the selection.
    func resolvedAppName() -> String? {
        guard let view = overlayView else { return capturedAppName }
        if view.selectionIsWindowSnap, let windowID = view.snappedWindowID ?? view.hoveredSnapWindowID,
           let owner = Self.ownerName(ofWindow: windowID) {
            return FilenameFormatter.appNameForTemplate(owner)
        }
        let selection = view.selectionRect
        if selection.width >= view.bounds.width - 1, selection.height >= view.bounds.height - 1 {
            return nil
        }
        return capturedAppName
    }

    private static func ownerName(ofWindow windowID: CGWindowID) -> String? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] else {
            return nil
        }
        return info.first?[kCGWindowOwnerName as String] as? String
    }
    var timingMark: ((String) -> Void)? {
        didSet {
            overlayView?.timingMark = timingMark
        }
    }

    private var overlayView: OverlayView?
    private var rootView: ScreenshotOverlayRootView?
    private var overlayWindow: OverlayWindow?
    private var shareDelegate: SharePickerDelegate?
    private var shareDismissTime: Date = .distantPast
    /// Bumped by dismiss() and tearDown(). A pooled controller serves many
    /// capture sessions, so async work (OCR) only acts if the session that
    /// started it is still live.
    private var sessionGeneration = 0
    /// Text + QR recognition for the OCR action. Calls back on any queue.
    var recognizeTextAndQRCodes: (CGImage, @escaping (OCRScanResult) -> Void) -> Void = { cgImage, completion in
        DispatchQueue.global(qos: .userInitiated).async {
            VisionOCR.performTextAndQRCodeRecognition(cgImage: cgImage, completionHandler: completion)
        }
    }
    var windowNumber: CGWindowID {
        overlayWindow.map { CGWindowID($0.windowNumber) } ?? CGWindowID.max
    }
    private(set) var screen: NSScreen = NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    var screenshotImage: NSImage? { overlayView?.screenshotImage }
    var selectionRect: NSRect { overlayView?.selectionRect ?? .zero }
    /// The selection on this display's pixel grid: the region outputs render.
    var pixelSnappedSelectionRect: NSRect { overlayView?.pixelSnappedSelectionRect ?? .zero }
    var remoteSelectionRect: NSRect { overlayView?.remoteSelectionRect ?? .zero }

    // Session recording overrides (from toolbar popover, nil = use UserDefaults default)
    var sessionRecordingFPS: Int? { overlayView?.sessionRecordingFPS }
    var sessionRecordingOnStop: String? { overlayView?.sessionRecordingOnStop }
    var sessionRecordingDelay: Int? { overlayView?.sessionRecordingDelay }
    var sessionHideRecordingHUD: Bool? { overlayView?.sessionHideRecordingHUD }
    /// Create an overlay pre-populated with a screenshot. Visible immediately on showOverlay().
    init(capture: ScreenCapture) {
        let screen = capture.screen
        self.screen = screen
        setupWindow(screen: screen)
        installScreenshot(capture.image)
    }

    /// Create an empty overlay. Stays transparent (showing the live desktop) until
    /// setScreenshot() is called with the captured image.
    init(screen: NSScreen) {
        self.screen = screen
        setupWindow(screen: screen)
    }

    private func setupWindow(screen: NSScreen) {
        // .nonactivatingPanel lets the overlay become key without activating the
        // macshot app — no NSApp.activate, no focus dance with the previous app.
        let window = OverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(257)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Idle/warmed panels are click-through by invariant. Mouse events are
        // enabled only when a real capture is presented (showOverlay/makeKey).
        // This guarantees that a stranded warm panel — e.g. if warmPanel()'s
        // deferred orderOut is delayed across a sleep/wake or display
        // reconfigure — can never swallow clicks (see issue #231).
        window.ignoresMouseEvents = true
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        // No automatic appearance animation when the overlay is ordered front.
        // With the default behavior, AppKit auto-animates window appearance —
        // and under the system "Reduce Motion" setting that becomes a brief
        // scale/zoom-in, visible at the screenshot edges (issue #205). The
        // overlay must appear instantly so its screenshot lines up 1:1 with
        // the real screen.
        window.animationBehavior = .none

        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.autoresizingMask = [.width, .height]
        view.overlayDelegate = self
        view.timingMark = timingMark

        let rootView = ScreenshotOverlayRootView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            overlayView: view)
        view.externalScreenshotPreviewUpdater = { [weak rootView] cgImage in
            if let cgImage {
                rootView?.setScreenshotPreviewImage(cgImage)
            } else {
                rootView?.clearScreenshotPreview()
            }
        }

        window.contentView = rootView
        self.overlayWindow = window
        self.rootView = rootView
        self.overlayView = view
    }

    /// Install the screenshot into the overlay's backing layer. Once set, the
    /// window becomes opaque (dark dim) and the overlay can render annotations.
    private func installScreenshot(_ image: CGImage) {
        let nsImage = NSImage(cgImage: image, size: screen.frame.size)
        overlayView?.captureSourceImage = nsImage
        overlayView?.screenshotImage = nsImage
        rootView?.setScreenshotPreviewImage(image)
        overlayWindow?.isOpaque = true
        overlayWindow?.backgroundColor = .black
    }

    /// Show the overlay. Becomes key + first responder immediately. If a
    /// screenshot was pre-installed, it's visible on the first frame; otherwise
    /// the overlay is transparent (live desktop visible through it) and waits
    /// for setScreenshot() to install one.
    func showOverlay() {
        guard let window = overlayWindow else { return }
        timingMark?("showOverlay begin appActive=\(NSApp.isActive)")
        // A real capture is being presented — enable mouse interaction.
        // (Idle/warmed panels are click-through; see setupWindow.)
        window.ignoresMouseEvents = false
        rootView?.layoutSubtreeIfNeeded()
        timingMark?("after layoutSubtreeIfNeeded")
        overlayView?.displayIfNeeded()
        timingMark?("after displayIfNeeded")
        window.makeKeyAndOrderFront(nil)
        timingMark?("after makeKeyAndOrderFront isVisible=\(window.isVisible) isKey=\(window.isKeyWindow)")
        if let view = overlayView {
            window.makeFirstResponder(view)
        }
        timingMark?("after makeFirstResponder")
        // Window is now key — resetCursorRects (called by AppKit on key change)
        // installs the crosshair rect. No need to NSCursor.set() imperatively.
    }

    /// Install the captured screenshot after showOverlay() has already made the
    /// window key. The overlay was previously transparent; this is the moment
    /// it becomes screenshot-backed with the dim mask.
    func setScreenshot(_ image: CGImage) {
        installScreenshot(image)
        if let view = overlayView {
            overlayWindow?.invalidateCursorRects(for: view)
        }
    }

    func usePresetSession(_ session: OverlayView.PresetSession) {
        overlayView?.presetSession = session
    }

    /// Whether the user has started or finished a selection on this display.
    var hasSelection: Bool {
        guard let state = overlayView?.state else { return false }
        return state != .idle
    }

    /// Whether this display's overlay is on screen, i.e. its capture landed.
    var isPresented: Bool { overlayWindow?.isVisible ?? false }

    func makeKey() {
        overlayWindow?.ignoresMouseEvents = false
        overlayWindow?.makeKeyAndOrderFront(nil)
        if let view = overlayView {
            overlayWindow?.makeFirstResponder(view)
        }
    }

    /// Takes the keyboard back after another app was activated under the
    /// overlay. Unlike `makeKey()`, keeps whatever inside the overlay had the
    /// keys, such as a text annotation being typed.
    func reclaimKeyboard() {
        guard let window = overlayWindow else { return }
        window.ignoresMouseEvents = false
        window.makeKeyAndOrderFront(nil)
        if let view = overlayView {
            OverlayKeyboardFocus.restoreFirstResponder(in: window, overlayView: view)
        }
    }

    /// One-shot warmup: briefly order the (currently empty) panel front so
    /// WindowServer allocates its surface and composes one frame. We
    /// immediately order it out — but the CGSWindow stays alive and so does
    /// WindowServer's per-window composition cache. Next real `showOverlay()`
    /// hits the warm path. Pair with the overlay controller pool that keeps
    /// the panel alive across capture sessions.
    func warmPanel() {
        guard let panel = overlayWindow else { return }
        // Use a barely-visible alpha so WindowServer doesn't optimize the
        // window away as a transparent no-op. Restore after we order out.
        let savedAlpha = panel.alphaValue
        // Keep the warm panel click-through. Even if the deferred orderOut
        // below is stranded (e.g. across a sleep/wake or display reconfigure),
        // an invisible click-through window can't lock out input (issue #231).
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.001
        panel.orderFrontRegardless()
        rootView?.layoutSubtreeIfNeeded()
        overlayView?.displayIfNeeded()
        CATransaction.flush()
        DispatchQueue.main.async { [weak panel] in
            guard let panel else { return }
            panel.orderOut(nil)
            panel.alphaValue = savedAlpha
            panel.ignoresMouseEvents = true
        }
    }

    func applySelection(_ rect: NSRect) {
        overlayView?.applySelection(rect)
    }

    func clearSelection() {
        overlayView?.clearSelection()
    }

    func refreshSnapMode() {
        overlayView?.hoveredSnapRect = nil
        overlayView?.hoveredSnapWindowID = nil
        overlayView?.needsDisplay = true
    }

    func setRemoteSelection(_ rect: NSRect, fullRect: NSRect = .zero) {
        overlayView?.remoteSelectionRect = rect
        overlayView?.remoteSelectionFullRect = fullRect.width >= 1 ? fullRect : rect
        if rect.width >= 1 && rect.height >= 1 {
            overlayView?.hoveredSnapRect = nil
        }
        overlayView?.needsDisplay = true
    }

    /// Auto-select the full screen (as if user clicked without dragging).
    func applyFullScreenSelection() {
        overlayView?.applyFullScreenSelection()
    }

    /// Set flag so overlay enters recording mode after user makes a selection.
    func setAutoRecordMode() {
        overlayView?.autoEnterRecordingMode = true
    }

    /// Set flag so overlay triggers OCR immediately after user makes a selection.
    func setAutoOCRMode() {
        overlayView?.autoOCRMode = true
    }

    /// Set flag so overlay runs OCR + translate + in-place overlay immediately
    /// after the user makes a selection (macshot://ocr-translate). `targetLang`
    /// nil uses the saved default language.
    func setAutoTranslateOverlayMode(targetLang: String?) {
        overlayView?.autoTranslateOverlayMode = true
        overlayView?.autoTranslateOverlayLang = targetLang
    }

    /// Clear the auto-translate flag (e.g. once the user starts a selection on
    /// another screen, so this overlay won't auto-translate later).
    func clearAutoTranslateOverlayMode() {
        overlayView?.autoTranslateOverlayMode = false
        overlayView?.autoTranslateOverlayLang = nil
    }

    /// Set flag so overlay quick-saves immediately after user makes a selection.
    func setAutoQuickSaveMode() {
        overlayView?.autoQuickSaveMode = true
    }

    /// Set flag so overlay triggers scroll capture immediately after user makes a selection.
    func setAutoScrollCaptureMode() {
        overlayView?.autoScrollCaptureMode = true
    }

    /// Set flag so overlay auto-confirms immediately after selection (no toolbars, no save).
    func setAutoConfirmMode() {
        overlayView?.autoConfirmMode = true
    }

    /// Enter recording mode — shows recording toolbar buttons in the normal toolbar.
    /// The frozen screenshot goes away, as in scroll capture: the take is set
    /// up on the live screen (a playing video keeps playing, #206), dimmed
    /// outside the selection. Recording mode only ends with the session
    /// (cancel, or the take starting), and `dismiss()` restores the window.
    func enterRecordingMode() {
        rootView?.clearScreenshotPreview()
        overlayWindow?.isOpaque = false
        overlayWindow?.backgroundColor = .clear
        overlayView?.isRecording = true
        // Entering checks microphone and camera access, and "Open Settings"
        // in its alert ends the session there and then.
        guard isInRecordingSetup else { return }
        overlayView?.rebuildToolbarLayout()
        overlayView?.needsDisplay = true
    }

    /// Recording setup is on screen: the take hasn't started and the session
    /// hasn't ended.
    var isInRecordingSetup: Bool { overlayView?.isRecording == true }

    /// True while the live screen shows through: no frozen screenshot behind
    /// the overlay and a transparent window (recording setup, scroll capture).
    var showsLiveScreen: Bool {
        guard let window = overlayWindow, let rootView else { return false }
        return !window.isOpaque && !rootView.hasScreenshotPreview
            && overlayView?.usesExternalScreenshotPreview == false
    }

    /// Auto-start recording immediately (used when timer + fullscreen record).
    /// Only from recording setup: if entering it ended the session (the
    /// user chose "Open Settings" in a permission alert), no take starts.
    /// Returns whether the take was requested.
    @discardableResult
    func autoStartRecording() -> Bool {
        guard isInRecordingSetup, let view = overlayView else { return false }
        view.overlayDelegate?.overlayViewDidRequestStartRecording(rect: view.selectionRect)
        return true
    }

    func setScrollCaptureState(isActive: Bool, stripCount: Int = 0, pixelSize: CGSize = .zero,
                               maxHeight: Int = 0) {
        overlayView?.scrollCaptureMaxHeight = maxHeight
        if isActive {
            // Make the overlay window fully transparent + pass-through so the
            // user sees AND interacts with the live app underneath. We must:
            //   1) Clear the rootView's previewLayer (which holds the frozen
            //      screenshot independent of OverlayView's drawing).
            //   2) Mark the window non-opaque + clear background so AppKit
            //      doesn't paint a solid backing behind the layer.
            //   3) ignoresMouseEvents = true so scroll/click events fall
            //      through to the app beneath (the HUD has its own panel).
            rootView?.clearScreenshotPreview()
            overlayWindow?.isOpaque = false
            overlayWindow?.backgroundColor = .clear
            overlayView?.startScrollCaptureMode()
        } else {
            overlayView?.stopScrollCaptureMode()
            // Restore the screenshot-backed opaque overlay so the next
            // action (selection adjustment, confirm, etc.) sees the screenshot.
            if let img = overlayView?.captureSourceImage,
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                rootView?.setScreenshotPreviewImage(cg)
                overlayWindow?.isOpaque = true
                overlayWindow?.backgroundColor = .black
            }
        }
        overlayView?.scrollCaptureStripCount = stripCount
        overlayView?.scrollCapturePixelSize = pixelSize
        overlayView?.needsDisplay = true
    }

    func updateScrollCaptureProgress(stripCount: Int, pixelSize: CGSize,
                                     autoScrolling: Bool = false) {
        overlayView?.scrollCaptureStripCount = stripCount
        overlayView?.scrollCapturePixelSize = pixelSize
        overlayView?.scrollCaptureAutoScrolling = autoScrolling
        overlayView?.updateScrollCaptureHUD()
        overlayView?.needsDisplay = true
    }

    /// End the current capture session. The window/view/panel are KEPT ALIVE
    /// and returned to a clean idle state, so the next session can reuse this
    /// same controller (and crucially, the same NSPanel CGSWindow — which is
    /// what makes the next capture instant, since WindowServer's per-window
    /// composition cache survives `orderOut`).
    func dismiss() {
        sessionGeneration &+= 1
        overlayView?.reset()
        overlayView?.screenshotImage = nil
        overlayView?.captureSourceImage = nil
        rootView?.clearScreenshotPreview()
        // Restore the window's transparent state so the next session starts
        // with the same defaults as a fresh install.
        overlayWindow?.isOpaque = false
        overlayWindow?.backgroundColor = .clear
        // Return to the idle click-through invariant before ordering out.
        overlayWindow?.ignoresMouseEvents = true
        overlayWindow?.orderOut(nil)
        NSCursor.arrow.set()
        // Note: overlayDelegate is intentionally NOT cleared here; the
        // controller-pool owner re-assigns it before each session.
        // overlayWindow/rootView/overlayView remain alive for the next session.
    }

    /// Fully tear down the controller. Used when the screen config changes
    /// (display added/removed), or app shutdown. After this the controller is
    /// dead and a new one must be constructed.
    func tearDown() {
        sessionGeneration &+= 1
        overlayView?.reset()
        overlayView?.overlayDelegate = nil
        overlayWindow?.contentView = nil
        rootView = nil
        overlayView = nil
        overlayWindow?.ignoresMouseEvents = true
        overlayWindow?.orderOut(nil)
        overlayWindow?.close()
        overlayWindow = nil
    }

    private func dismissConfirmedSelection() {
        rememberSelection()
        dismiss()
    }

    // A pooled overlay also gets dismissed on Escape, Space changes and
    // sibling confirmations. Only the controller accepting the action owns Last Area.
    func rememberSelection() {
        guard let view = overlayView, view.state == .selected,
            view.selectionRect.width > 1, view.selectionRect.height > 1
        else { return }
        UserDefaults.standard.set(NSStringFromRect(view.selectionRect), forKey: "lastSelectionRect")
        UserDefaults.standard.set(
            NSStringFromRect(screen.frame), forKey: "lastSelectionScreenFrame")
    }

    private func playCopySound() {
        let soundEnabled = UserDefaults.standard.object(forKey: "playCopySound") as? Bool ?? true
        guard soundEnabled else { return }
        CaptureSound.shared.play()
    }

    private func captureRegion() -> NSImage? {
        // Every output path renders through here; typing still in the text
        // box belongs in the result.
        overlayView?.commitTextFieldIfNeeded()
        guard let view = overlayView else { return nil }
        // Finished here too: the snapped window's own image is composited from
        // these annotations after the overlay is gone.
        view.sealCensors()
        guard let stitched = overlayDelegate?.overlayCrossScreenImage(self) else {
            return view.captureSelectedRegion()
        }
        return Self.annotated(stitched, from: view)
    }

    /// A selection stitched from several displays, with the annotations the
    /// displays' screenshots don't have: without them the output would show
    /// what a censor hides.
    static func annotated(_ stitched: NSImage, from view: OverlayView) -> NSImage? {
        guard let handoff = editorHandoff(from: view, crossScreenImage: stitched) else { return nil }
        let annotations = AnnotationCompositor.remade(handoff.annotations, from: stitched)
        return AnnotationCompositor.render(annotations, over: stitched)
    }

    /// The same region without annotations: what editable history keeps.
    private func rawRegion() -> NSImage? {
        overlayDelegate?.overlayCrossScreenImage(self) ?? overlayView?.captureSelectedRegionRaw()
    }

    /// Snapshot editable history data, using a pre-captured raw image.
    /// Returns nil if there are no movable annotations or post-processing edits.
    private func snapshotAnnotationData(rawImage: NSImage) -> CaptureAnnotationData? {
        guard let view = overlayView else { return nil }
        let annotations = view.annotations.filter { $0.isMovable }
        let editState = view.captureEditState()
        guard !annotations.isEmpty || editState.hasEditableState else { return nil }

        // The raw image is the snapped selection, so annotations are placed
        // relative to its origin, not the drag's sub-pixel one.
        let origin = view.pixelSnappedSelectionRect.origin
        let shifted = annotations.map { ann -> Annotation in
            let c = ann.clone()
            c.moveWithImage(dx: -origin.x, dy: -origin.y)
            return c
        }
        return CaptureAnnotationData(
            rawImage: rawImage,
            annotations: shifted,
            editState: editState.hasEditableState ? editState : nil
        )
    }

    private func currentAnnotationDataForHistory() -> CaptureAnnotationData? {
        guard let view = overlayView else { return nil }
        let editState = view.captureEditState()
        let snapWindowImg = view.snappedWindowImage
        let hasAnnotations = view.annotations.contains(where: { $0.isMovable })
        guard hasAnnotations || editState.hasEditableState else { return nil }
        let rawImage: NSImage? = (editState.beautifyIsWindowSnap && snapWindowImg != nil)
            ? snapWindowImg : rawRegion()
        guard let rawImage else { return nil }
        return snapshotAnnotationData(rawImage: rawImage)
    }

    /// Composite annotations onto the snapped window image (preserving transparency).
    private func compositeAnnotationsOnSnappedWindow(_ windowImage: NSImage, annotations: [Annotation], selectionRect: NSRect) -> NSImage {
        guard !annotations.isEmpty else { return windowImage }
        let sel = selectionRect
        let size = windowImage.size
        let result = NSImage(size: size, flipped: false) { _ in
            windowImage.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
            guard let ctx = NSGraphicsContext.current else { return true }
            // Translate so annotation coords (relative to selectionRect) map to image coords
            ctx.cgContext.translateBy(x: -sel.origin.x, y: -sel.origin.y)
            // Match the live order: censor, then the spotlight dim (union of
            // highlight rects, clipped to the selection), then shapes on top.
            for annotation in annotations where annotation.tool == .pixelate {
                annotation.draw(in: ctx)
            }
            Annotation.drawHighlightDim(for: annotations, in: sel)
            for annotation in annotations where annotation.tool != .pixelate {
                annotation.draw(in: ctx)
            }
            return true
        }
        return result
    }

    /// Where a pin of the current selection came from. Read before dismiss()
    /// resets the selection. A cross-screen capture is stitched from this
    /// same snapped rect.
    private func pinSource(capturedSize: NSSize) -> PinSource? {
        guard let view = overlayView else { return nil }
        let rect = view.pixelSnappedSelectionRect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let contentOrigin = view.beautifyEnabled
            ? BeautifyRenderer.contentRect(forImageSize: capturedSize, config: view.beautifyConfig).origin
            : nil
        return PinSource(rect: rect, contentOrigin: contentOrigin)
    }

    private func applyBeautifyIfNeeded(_ image: NSImage?) -> NSImage? {
        guard let image = image, let view = overlayView else { return image }
        var result = image
        // Apply image effects first (non-destructive CIFilter adjustments)
        if view.effectsActive {
            result = ImageEffects.apply(to: result, config: view.effectsConfig)
        }
        // Apply beautify second (gradient background wrapping)
        if view.beautifyEnabled {
            result = BeautifyRenderer.render(image: result, config: view.beautifyConfig)
        }
        return result
    }

    /// First line of every output: true when a redaction is still searching. The
    /// output then runs once everything it found is covered.
    private func waitsForRedactions(_ output: @escaping (OverlayWindowController) -> Void) -> Bool {
        overlayView?.holdForRedactions { [weak self] in
            if let self { output(self) }
        } ?? false
    }

    private func copyImageToClipboard(_ image: NSImage) {
        ImageEncoder.copyToClipboard(image)
    }

}

// MARK: - OverlayViewDelegate

extension OverlayWindowController: OverlayViewDelegate {
    func overlayViewDidRequestRestoreLastSelection() {
        overlayDelegate?.overlayDidRequestRestoreLastSelection(self)
    }

    func overlayViewDidFinishSelection(_ rect: NSRect) {
        // No-op: window is already key (.nonactivatingPanel + makeKeyAndOrderFront).
    }

    func overlayViewSelectionDidChange(_ rect: NSRect) {
        let screenOrigin = screen.frame.origin
        let globalRect = NSRect(
            x: rect.origin.x + screenOrigin.x,
            y: rect.origin.y + screenOrigin.y,
            width: rect.width, height: rect.height)
        overlayDelegate?.overlayDidChangeSelection(self, globalRect: globalRect)
    }

    func overlayViewDidCancel() {
        dismiss()
        overlayDelegate?.overlayDidCancel(self)
    }

    func overlayViewDidConfirm() {
        if waitsForRedactions({ $0.overlayViewDidConfirm() }) { return }
        // Snapshot post-processing config before dismissing (view will be torn down)
        let hasEffects = overlayView?.effectsActive ?? false
        let effectsCfg = overlayView?.effectsConfig ?? ImageEffectsConfig()
        let hasBeautify = overlayView?.beautifyEnabled ?? false
        let beautifyCfg = overlayView?.beautifyConfig ?? BeautifyConfig()
        let snapWindowImg = overlayView?.snappedWindowImage

        // Capture the composited image (screenshot + annotations baked in).
        // This is a single render — no double capture.
        guard let compositedImage = captureRegion() else {
            dismiss()
            overlayDelegate?.overlayDidCancel(self)
            return
        }

        // Snapshot annotations + selection rect before dismiss (view will be torn down)
        let snapshotAnnotations = overlayView?.annotations ?? []
        let snapshotSelRect = overlayView?.selectionRect ?? .zero

        // Snapshot annotation data using the raw screenshot (without annotations).
        // For window snaps, use the independently captured window image (transparent corners)
        // so the editor shows clean corners when re-editing.
        let hasAnnotations = overlayView?.annotations.contains(where: { $0.isMovable }) ?? false
        let annotationData: CaptureAnnotationData?
        if hasAnnotations || hasEffects || hasBeautify {
            let rawImage: NSImage? = (beautifyCfg.isWindowSnap && snapWindowImg != nil)
                ? snapWindowImg : rawRegion()
            if let raw = rawImage {
                annotationData = snapshotAnnotationData(rawImage: raw)
            } else {
                annotationData = nil
            }
        } else {
            annotationData = nil
        }

        // Dismiss immediately — user is free to continue working
        playCopySound()
        dismissConfirmedSelection()

        // Apply post-processing if needed
        var finalImage = compositedImage
        if hasEffects {
            finalImage = ImageEffects.apply(to: finalImage, config: effectsCfg)
        }
        if hasBeautify {
            // For snapped windows, use the independently captured window image (transparent corners)
            // with annotations composited on top (using pre-dismiss snapshot)
            var beautifyInput = finalImage
            if beautifyCfg.isWindowSnap, let snapWindowImg {
                // The snapped window is its own capture, so the effects applied
                // to `finalImage` above have to be applied to it as well —
                // otherwise turning on beautify silently discarded them.
                let snapped = compositeAnnotationsOnSnappedWindow(
                    snapWindowImg, annotations: snapshotAnnotations, selectionRect: snapshotSelRect)
                beautifyInput = hasEffects ? ImageEffects.apply(to: snapped, config: effectsCfg) : snapped
            }
            finalImage = BeautifyRenderer.render(image: beautifyInput, config: beautifyCfg)
        }

        // Copy button / Cmd+C always copies to clipboard
        ImageEncoder.copyToClipboard(finalImage)

        overlayDelegate?.overlayDidConfirm(self, capturedImage: finalImage, annotationData: annotationData)
    }

    func overlayViewDidRequestPin() {
        if waitsForRedactions({ $0.overlayViewDidRequestPin() }) { return }
        guard var image = captureRegion() else { return }
        let annotationData = currentAnnotationDataForHistory()
        let source = pinSource(capturedSize: image.size)
        image = applyBeautifyIfNeeded(image) ?? image
        playCopySound()
        dismissConfirmedSelection()
        overlayDelegate?.overlayDidRequestPin(self, image: image, annotationData: annotationData, source: source)
    }

    func overlayViewDidRequestOCR() {
        if waitsForRedactions({ $0.overlayViewDidRequestOCR() }) { return }
        guard let image = captureRegion() else { return }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        overlayView?.isRecognizingText = true
        let generation = sessionGeneration

        recognizeTextAndQRCodes(cgImage) { [weak self] result in
            DispatchQueue.main.async {
                // Cancelled with Escape, or this pooled overlay already serves a
                // newer capture: the result must not dismiss it or open a window.
                guard let self = self, self.sessionGeneration == generation else { return }
                self.playCopySound()
                self.dismissConfirmedSelection()
                self.overlayDelegate?.overlayDidRequestOCR(self, result: result, image: image)
            }
        }
    }

    func overlayViewDidRequestUpload() {
        #if !OFFLINE
        if waitsForRedactions({ $0.overlayViewDidRequestUpload() }) { return }
        guard var image = captureRegion() else { return }
        let annotationData = currentAnnotationDataForHistory()
        image = applyBeautifyIfNeeded(image) ?? image
        playCopySound()
        dismissConfirmedSelection()
        overlayDelegate?.overlayDidRequestUpload(self, image: image, annotationData: annotationData)
        #endif
    }

    func overlayViewDidRequestShare(anchorView: NSView?) {
        // The toolbar, and with it the button, can be another one by then.
        if waitsForRedactions({ $0.overlayView?.handleToolbarAction(.share) }) { return }
        // Prevent re-entry: if a share session is active or was just dismissed, ignore
        if shareDelegate != nil { return }
        if Date().timeIntervalSince(shareDismissTime) < 0.5 {
            return
        }

        guard var image = captureRegion() else { return }
        image = applyBeautifyIfNeeded(image) ?? image
        let annotationData = currentAnnotationDataForHistory()
        guard let imageData = ImageEncoder.encode(image) else { return }
        let tempURL = TmpScratchDirectory.makeURL(
            filename: FilenameFormatter.defaultImageFilename(windowTitle: capturedWindowTitle))
        try? imageData.write(to: tempURL)

        // Get the screen position of the share button
        let screenRect: NSRect
        if let anchor = anchorView, let win = anchor.window {
            let viewRect = anchor.convert(anchor.bounds, to: nil)
            screenRect = win.convertToScreen(viewRect)
        } else {
            let mid = NSScreen.main?.frame ?? NSRect(x: 400, y: 400, width: 100, height: 100)
            screenRect = NSRect(x: mid.midX - 20, y: mid.midY - 20, width: 40, height: 40)
        }

        // Temporarily lower the overlay so the system share picker popover appears on top.
        // NSSharingServicePicker creates its own window at a standard level that we can't control.
        let savedLevel = overlayWindow?.level ?? NSWindow.Level(257)
        overlayWindow?.level = .floating

        let picker = NSSharingServicePicker(items: [tempURL])
        let delegate = SharePickerDelegate(
            onPick: { [weak self] in
                guard let self = self else { return }
                self.overlayWindow?.level = savedLevel
                self.shareDelegate = nil
                self.playCopySound()
                let img = image
                self.dismissConfirmedSelection()
                self.overlayDelegate?.overlayDidConfirm(self, capturedImage: img, annotationData: annotationData)
            },
            onDismiss: { [weak self] in
                self?.overlayWindow?.level = savedLevel
                self?.shareDelegate = nil
                self?.shareDismissTime = Date()
            }
        )
        shareDelegate = delegate
        picker.delegate = delegate

        // Show anchored to the button in the overlay view
        if let anchor = anchorView {
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let view = overlayView {
            let center = NSRect(x: view.bounds.midX - 1, y: view.bounds.midY - 1, width: 2, height: 2)
            picker.show(relativeTo: center, of: view, preferredEdge: .minY)
        }
    }

    func overlayViewDidRequestEnterRecordingMode() {
        enterRecordingMode()
    }

    func overlayViewDidRequestStartRecording(rect: NSRect) {
        // Convert overlay-local rect to screen coordinates
        let screenRect = NSRect(
            x: screen.frame.minX + rect.minX,
            y: screen.frame.minY + rect.minY,
            width: rect.width,
            height: rect.height
        )
        overlayDelegate?.overlayDidRequestStartRecording(self, rect: screenRect, screen: screen)
    }

    /// Detach the webcam setup preview so it can be reused during recording.
    func detachWebcamPreview() -> WebcamOverlay? {
        overlayView?.detachWebcamSetupPreview()
    }

    func overlayViewDidRequestStopRecording() {
        overlayDelegate?.overlayDidRequestStopRecording(self)
    }

    func overlayViewDidRequestScrollCapture(rect: NSRect) {
        let screenRect = NSRect(
            x: screen.frame.minX + rect.minX,
            y: screen.frame.minY + rect.minY,
            width: rect.width,
            height: rect.height
        )
        overlayDelegate?.overlayDidRequestScrollCapture(self, rect: screenRect, screen: screen)
    }

    func overlayViewDidRequestStopScrollCapture() {
        overlayDelegate?.overlayDidRequestStopScrollCapture(self)
    }

    func overlayViewDidRequestCopyScrollCapture() {
        overlayDelegate?.overlayDidRequestCopyScrollCapture(self)
    }

    func overlayViewDidRequestCancelScrollCapture() {
        overlayDelegate?.overlayDidRequestCancelScrollCapture(self)
    }

    func overlayViewDidRequestToggleAutoScroll() {
        overlayDelegate?.overlayDidRequestToggleAutoScroll(self)
    }

    func overlayViewDidRequestAccessibilityPermission() {
        overlayDelegate?.overlayDidRequestAccessibilityPermission(self)
    }

    func overlayViewDidRequestInputMonitoringPermission() {
        overlayDelegate?.overlayDidRequestInputMonitoringPermission(self)
    }

    func overlayViewDidBeginSelection() {
        overlayDelegate?.overlayDidBeginSelection(self)
    }

    func overlayViewDidChangeSnapMode() {
        overlayDelegate?.overlayDidChangeSnapMode(self)
    }

    func overlayViewDidRequestAddCapture() {}  // editor-only

    func overlayViewStitchedSelection() -> NSImage? { overlayDelegate?.overlayCrossScreenImage(self) }

    func overlayViewRemoteSelectionDidChange(_ rect: NSRect) {
        // Convert local rect to global screen coords and forward to delegate
        let screenOrigin = screen.frame.origin
        let globalRect = NSRect(
            x: rect.origin.x + screenOrigin.x,
            y: rect.origin.y + screenOrigin.y,
            width: rect.width, height: rect.height)
        overlayDelegate?.overlayDidRemoteResizeSelection(self, globalRect: globalRect)
    }

    func overlayViewRemoteSelectionDidFinish(_ rect: NSRect) {
        let screenOrigin = screen.frame.origin
        let globalRect = NSRect(
            x: rect.origin.x + screenOrigin.x,
            y: rect.origin.y + screenOrigin.y,
            width: rect.width, height: rect.height)
        overlayDelegate?.overlayDidFinishRemoteResize(self, globalRect: globalRect)
    }

    /// What Open in Editor hands over: the stitched cross-display image, or
    /// exactly the pixels Copy renders without annotations (the snapped
    /// selection, 8-bit, never resampled: #525), plus the annotations moved
    /// into that image's coordinates. Both images start at the snapped origin.
    static func editorHandoff(from view: OverlayView, crossScreenImage: NSImage?)
        -> (image: NSImage, annotations: [Annotation])? {
        guard let image = crossScreenImage ?? view.captureSelectedRegionRaw() else { return nil }
        let origin = view.pixelSnappedSelectionRect.origin
        let annotations = view.annotations.map { annotation -> Annotation in
            let copy = annotation.clone()
            copy.moveWithImage(dx: -origin.x, dy: -origin.y)
            return copy
        }
        return (image, annotations)
    }

    func overlayViewDidRequestDetach() {
        if waitsForRedactions({ $0.overlayViewDidRequestDetach() }) { return }
        guard let view = overlayView else { return }
        // The editor gets the annotations as they are now, typing included.
        view.commitTextFieldIfNeeded()
        guard let handoff = Self.editorHandoff(
            from: view, crossScreenImage: overlayDelegate?.overlayCrossScreenImage(self)) else { return }
        let image = handoff.image
        let shiftedAnnotations = handoff.annotations

        let tool = view.currentTool
        let color = view.currentColor
        let stroke = view.currentStrokeWidth
        let editState = view.captureEditState()

        dismissConfirmedSelection()
        overlayDelegate?.overlayDidCancel(self)
        DetachedEditorWindowController.open(
            image: image, tool: tool, color: color, strokeWidth: stroke,
            annotations: shiftedAnnotations, fromCapture: true,
            editState: editState.hasEditableState ? editState : nil)
    }

    @available(macOS 14.0, *)
    func overlayViewDidRequestRemoveBackground() {
        if waitsForRedactions({ $0.overlayViewDidRequestRemoveBackground() }) { return }
        let appName = resolvedAppName()
        guard var image = captureRegion() else { return }
        image = applyBeautifyIfNeeded(image) ?? image

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }

        let generation = sessionGeneration
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
                guard let result = request.results?.first else {
                    throw NSError(domain: "Macshot", code: 1)
                }

                let maskPixelBuffer = try result.generateScaledMaskForImage(
                    forInstances: result.allInstances, from: handler)

                let originalCIImage = CIImage(cgImage: cgImage)
                let maskCIImage = CIImage(cvPixelBuffer: maskPixelBuffer)

                // Blend original with mask
                guard let filter = CIFilter(name: "CIBlendWithMask") else {
                    throw NSError(domain: "Macshot", code: 2)
                }
                filter.setValue(originalCIImage, forKey: kCIInputImageKey)
                filter.setValue(maskCIImage, forKey: kCIInputMaskImageKey)
                filter.setValue(
                    CIImage(color: .clear).cropped(to: originalCIImage.extent),
                    forKey: kCIInputBackgroundImageKey)

                guard let outputCIImage = filter.outputImage else {
                    throw NSError(domain: "Macshot", code: 3)
                }

                let context = CIContext()
                guard
                    let finalCGImage = context.createCGImage(
                        outputCIImage, from: outputCIImage.extent)
                else { throw NSError(domain: "Macshot", code: 4) }

                let finalNSImage = NSImage(cgImage: finalCGImage, size: image.size)

                DispatchQueue.main.async {
                    // As for OCR: the capture may be over, and this overlay in use for
                    // the next one.
                    guard self.sessionGeneration == generation else { return }
                    let mode = QuickCaptureMode.current
                    if mode.shouldCopyImage {
                        self.copyImageToClipboard(finalNSImage)
                    }
                    if mode.shouldSave {
                        ImageSaveService.saveToConfiguredFolder(
                            finalNSImage,
                            windowTitle: self.capturedWindowTitle,
                            appName: appName,
                            copyPathToClipboard: mode.copyPathOverride)
                    }
                    self.playCopySound()
                    self.dismissConfirmedSelection()
                    self.overlayDelegate?.overlayDidConfirm(self, capturedImage: finalNSImage, annotationData: nil)
                }
            } catch {
                #if DEBUG
                    print("Vision background removal error: \(error.localizedDescription)")
                #endif
                DispatchQueue.main.async {
                    // As for OCR: the capture may be over, and this overlay in use for
                    // the next one.
                    guard self.sessionGeneration == generation else { return }
                    self.overlayView?.showOverlayError(
                        "Background removal failed. No clear subject was found.")
                }
            }
        }
    }

    func overlayViewDidRequestQuickSave() {
        if waitsForRedactions({ $0.overlayViewDidRequestQuickSave() }) { return }
        let appName = resolvedAppName()
        // Snapshot post-processing config before dismissing
        let hasEffects = overlayView?.effectsActive ?? false
        let effectsCfg = overlayView?.effectsConfig ?? ImageEffectsConfig()
        let hasBeautify = overlayView?.beautifyEnabled ?? false
        let beautifyCfg = overlayView?.beautifyConfig ?? BeautifyConfig()
        let snapWindowImg = overlayView?.snappedWindowImage

        guard let compositedImage = captureRegion() else {
            dismiss()
            overlayDelegate?.overlayDidCancel(self)
            return
        }

        // Snapshot annotations + selection rect before dismiss
        let snapshotAnns = overlayView?.annotations ?? []
        let snapshotSel = overlayView?.selectionRect ?? .zero

        // Snapshot annotation data — use snapped window image for clean corners
        let hasAnnotations = overlayView?.annotations.contains(where: { $0.isMovable }) ?? false
        let annotationData: CaptureAnnotationData?
        if hasAnnotations || hasEffects || hasBeautify {
            let rawImage: NSImage? = (beautifyCfg.isWindowSnap && snapWindowImg != nil)
                ? snapWindowImg : rawRegion()
            if let raw = rawImage {
                annotationData = snapshotAnnotationData(rawImage: raw)
            } else {
                annotationData = nil
            }
        } else {
            annotationData = nil
        }

        dismissConfirmedSelection()

        // Apply post-processing
        var image = compositedImage
        if hasEffects { image = ImageEffects.apply(to: image, config: effectsCfg) }
        if hasBeautify {
            var beautifyInput = image
            if beautifyCfg.isWindowSnap, let snapWindowImg {
                let snapped = compositeAnnotationsOnSnappedWindow(
                    snapWindowImg, annotations: snapshotAnns, selectionRect: snapshotSel)
                beautifyInput = hasEffects ? ImageEffects.apply(to: snapped, config: effectsCfg) : snapped
            }
            image = BeautifyRenderer.render(image: beautifyInput, config: beautifyCfg)
        }

        let mode = QuickCaptureMode.current

        if mode.shouldCopyImage {
            ImageEncoder.copyToClipboard(image)
        }
        playCopySound()

        overlayDelegate?.overlayDidConfirm(self, capturedImage: image, annotationData: annotationData)

        if mode.shouldSave {
            ImageSaveService.saveToConfiguredFolder(
                image,
                windowTitle: capturedWindowTitle,
                appName: appName,
                copyPathToClipboard: mode.copyPathOverride)
        }
        // In do-nothing mode, the image is still passed to the delegate for the thumbnail.
    }

    func overlayViewDidRequestFileSave() {
        if waitsForRedactions({ $0.overlayViewDidRequestFileSave() }) { return }
        let appName = resolvedAppName()
        guard let image = captureImageForSave() else {
            dismiss()
            overlayDelegate?.overlayDidCancel(self)
            return
        }
        let annotationData = currentAnnotationDataForHistory()

        dismissConfirmedSelection()
        overlayDelegate?.overlayDidConfirm(self, capturedImage: image, annotationData: annotationData)
        ImageSaveService.saveToConfiguredFolder(
            image,
            windowTitle: capturedWindowTitle,
            appName: appName,
            panelLevel: NSWindow.Level(258)
        ) { [weak self] success in
            if success {
                self?.playCopySound()
            }
        }
    }

    func overlayViewDidRequestSave() {
        switch SaveActionPreference.current {
        case .saveToFolder:
            overlayViewDidRequestFileSave()
        case .askWhereToSave:
            overlayViewDidRequestSaveAs()
        }
    }

    func overlayViewDidRequestSaveAs() {
        if waitsForRedactions({ $0.overlayViewDidRequestSaveAs() }) { return }
        guard let image = captureImageForSave() else { return }

        ImageSaveService.showSavePanel(
            for: image,
            windowTitle: capturedWindowTitle,
            appName: resolvedAppName(),
            panelLevel: NSWindow.Level(258)
        ) { [weak self] success in
            guard let self = self else { return }
            if success {
                self.playCopySound()
                self.dismissConfirmedSelection()
                self.overlayDelegate?.overlayDidConfirm(self, capturedImage: nil, annotationData: nil)
            } else {
                // Save cancelled — return to the active capture, mouse-interactive.
                self.overlayWindow?.ignoresMouseEvents = false
                self.overlayWindow?.makeKeyAndOrderFront(nil)
                if let view = self.overlayView {
                    self.overlayWindow?.makeFirstResponder(view)
                }
            }
        }
    }

    private func captureImageForSave() -> NSImage? {
        // Before the annotation snapshot below, not only in captureRegion():
        // the window-snap Beautify composite draws from that snapshot.
        overlayView?.commitTextFieldIfNeeded()
        let hasEffects = overlayView?.effectsActive ?? false
        let effectsCfg = overlayView?.effectsConfig ?? ImageEffectsConfig()
        let hasBeautify = overlayView?.beautifyEnabled ?? false
        let beautifyCfg = overlayView?.beautifyConfig ?? BeautifyConfig()
        let snapWindowImg = overlayView?.snappedWindowImage
        let snapshotAnns = overlayView?.annotations ?? []
        let snapshotSel = overlayView?.selectionRect ?? .zero

        guard var image = captureRegion() else { return nil }
        if hasEffects {
            image = ImageEffects.apply(to: image, config: effectsCfg)
        }
        if hasBeautify {
            var beautifyInput = image
            if beautifyCfg.isWindowSnap, let snapWindowImg {
                let snapped = compositeAnnotationsOnSnappedWindow(
                    snapWindowImg, annotations: snapshotAnns, selectionRect: snapshotSel)
                beautifyInput = hasEffects ? ImageEffects.apply(to: snapped, config: effectsCfg) : snapped
            }
            image = BeautifyRenderer.render(image: beautifyInput, config: beautifyCfg)
        }
        return image
    }
}

// MARK: - Custom Window subclass

class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Retained delegate for NSSharingServicePicker — dismisses overlay only when user picks a service.
private class SharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    let onPick: () -> Void
    let onDismiss: () -> Void
    init(onPick: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onPick = onPick
        self.onDismiss = onDismiss
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?
    ) {
        if service != nil {
            onPick()
        } else {
            onDismiss()
        }
    }
}
