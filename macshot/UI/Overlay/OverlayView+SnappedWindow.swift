import Cocoa

/// A window snap has a picture of its own: what the frozen screen showed of the
/// window, transparent outside its rounded corners, with its system shadow when
/// Settings includes it (`SnappedWindowCompositor`). Every output of the snap is
/// rendered from that picture, not from the frozen screen.
extension OverlayView {

    // MARK: - Geometry

    /// Where `snappedWindowImage` lies in view coordinates.
    var snappedWindowImageRect: NSRect {
        snappedWindowShadowInsets.outset(snappedWindowFrame ?? selectionRect)
    }

    /// Overlay outputs come from the snapped window's own picture.
    var exportsSnappedWindow: Bool {
        !isEditorMode && selectionIsWindowSnap && snappedWindowImage != nil
    }

    /// The overlay region an exported capture covers. Annotations are moved
    /// by its origin into the exported image's coordinates.
    var capturedRegionRect: NSRect {
        exportsSnappedWindow ? snappedWindowImageRect : pixelSnappedSelectionRect
    }

    /// What automatic redaction searches (`area`) and makes its censors from:
    /// everything the outputs hold. A window that hangs off this display, or
    /// lies on two, is exported whole, so a secret in the part the overlay
    /// can't show has to be found as well.
    var redactionSource: (image: NSImage, imageBounds: NSRect, area: NSRect)? {
        guard exportsSnappedWindow, let window = snappedWindowImage, let frame = snappedWindowFrame,
              !selectionRect.insetBy(dx: -1, dy: -1).contains(frame), let pixels = window.backingCGImage
        else {
            // Outputs are cut on the pixel grid, up to half a pixel outside the drag.
            return screenshotImage.map { ($0, captureDrawRect, selectionRect.union(pixelSnappedSelectionRect)) }
        }
        // A censor made from see-through pixels would let the window through.
        let opaque = NSImage(cgImage: ImageEncoder.compositeOverWhite(pixels), size: window.size)
        return (opaque, snappedWindowImageRect, frame)
    }

    // MARK: - Beautify

    /// Editor: the document is already shaped like a window. Read back from
    /// the image, so a window capture reopened without its edit state (the
    /// window-snap flag isn't saved then) still counts, and crop, flip and
    /// undo can't leave the answer stale.
    private var editorImageShape: WindowShadowGeometry.Shape? {
        guard isEditorMode, let image = screenshotImage else { return nil }
        if let measured = measuredEditorShape, measured.image === image { return measured.shape }
        let shape = WindowShadowGeometry.shape(of: image)
        measuredEditorShape = (image, shape)
        return shape
    }

    /// Beautify treats the image as a whole window: it adds a background,
    /// never a synthetic title bar or rounding around the real ones.
    var beautifyTreatsSelectionAsWindow: Bool {
        selectionIsWindowSnap || editorImageShape != nil
    }

    /// The window's system shadow, in points, when the image carries one. The
    /// overlay knows it from the capture; the editor reads it from the image.
    var snappedWindowSystemShadow: WindowShadowInsets? {
        if isEditorMode { return editorImageShape?.shadowInsets }
        guard selectionIsWindowSnap, snappedWindowImage != nil,
              !snappedWindowShadowInsets.isZero
        else { return nil }
        return snappedWindowShadowInsets
    }

    /// Where the window snap's shadowed image lies in view coordinates: the
    /// overlay draws its own capture over the window, the editor's document is
    /// that capture.
    private var shadowedWindowImageRect: NSRect {
        isEditorMode ? selectionRect : snappedWindowImageRect
    }

    /// The beautify canvas, in view coordinates, around a window snap that
    /// carries its system shadow. Nil for every other selection.
    var beautifyShadowedWindowCanvas: NSRect? {
        let config = beautifyConfig
        guard config.isWindowSnap, let insets = config.systemShadowInsets else { return nil }
        return BeautifyRenderer.shadowedWindowCanvas(
            imageRect: shadowedWindowImageRect, insets: insets, padding: config.padding)
    }

    /// Live preview of `BeautifyRenderer.renderShadowedWindow`: background
    /// behind the window and its real shadow, nothing drawn on top of them.
    func drawShadowedWindowBeautifyPreview(
        context: NSGraphicsContext, config: BeautifyConfig, canvas: NSRect, currentAnnotation: Annotation?
    ) {
        let imageRect = shadowedWindowImageRect
        let windowImage: NSImage?
        if isEditorMode {
            windowImage = screenshotImage.map { effectsActive ? effectsProcessedScreenshot($0) : $0 }
        } else {
            windowImage = snappedWindowImage.map {
                effectsActive ? ImageEffects.apply(to: $0, config: effectsConfig) : $0
            }
        }

        context.saveGraphicsState()
        if config.backgroundEnabled {
            BeautifyRenderer.drawGradientBackground(in: canvas, config: config, context: context.cgContext)
        } else if !isEditorMode, let image = screenshotImage {
            // A clear canvas: show the undimmed screen through it, like the
            // other beautify previews.
            context.cgContext.saveGState()
            NSBezierPath(rect: canvas).addClip()
            image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)
            context.cgContext.restoreGState()
        }
        NSBezierPath(rect: canvas).addClip()
        windowImage?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)

        // The window doesn't move, so annotations draw where they are.
        for annotation in annotations.underDim {
            annotation.draw(in: context)
        }
        Annotation.drawHighlightDim(for: annotations, extra: currentAnnotation, in: selectionRect)
        for annotation in annotations.overDim {
            annotation.draw(in: context)
        }
        currentAnnotation?.draw(in: context)
        context.restoreGraphicsState()
    }

    // MARK: - Capture

    /// Captures a freshly snapped window on its own, so `finish` (toolbars,
    /// pending actions, the editor) runs once that image is in. Element snaps
    /// are ordinary screen crops, and recording and scroll capture work on the
    /// live screen: neither waits.
    func captureSnappedWindow(then finish: @escaping () -> Void) {
        guard selectionIsWindowSnap, !autoEnterRecordingMode, !autoScrollCaptureMode,
              let windowID = snappedWindowID, let overlayWindow = window, let screen = overlayWindow.screen
        else {
            finish()
            return
        }
        let scale = screen.backingScaleFactor
        let includeShadow = ScreenCaptureManager.windowCaptureIncludesShadow
        let frozen = FrozenWindow(windowID, in: frozenWindows)
        let overlay = SnappedWindowCompositor.Overlay(
            origin: overlayWindow.frame.origin,
            primaryHeight: NSScreen.screens.first?.frame.height ?? screen.frame.height,
            bounds: bounds, selection: pixelSnappedSelectionRect,
            frozenScreen: screenshotImage?.backingCGImage)
        waitForSnappedWindow(atMost: ScreenCaptureManager.windowCaptureDeadline, from: {
            guard case .captured(let capture) = await ScreenCaptureManager.captureWindow(
                windowID: windowID, scale: scale, includeShadow: includeShadow)
            else { return nil }
            return await Task.detached(priority: .userInitiated) {
                SnappedWindowCompositor.window(from: capture, as: frozen, in: overlay)
            }.value
        }, then: finish)
    }

    /// Runs `finish` once `capture` has the window, or with the frozen screen's
    /// crop when it fails or takes longer than `seconds`. Nothing runs after
    /// Escape or a new selection.
    func waitForSnappedWindow(
        atMost seconds: TimeInterval,
        from capture: @escaping @MainActor () async -> SnappedWindowCompositor.Window?,
        then finish: @escaping () -> Void
    ) {
        isCapturingSnappedWindow = true
        snappedWindowCaptureGeneration += 1
        let generation = snappedWindowCaptureGeneration
        Task { [weak self] in
            var captured: SnappedWindowCompositor.Window?
            let inTime = await RecordingEngine.waitAtMost(seconds) { captured = await capture() }
            guard let self, self.isCapturingSnappedWindow,
                  self.snappedWindowCaptureGeneration == generation
            else { return }
            self.isCapturingSnappedWindow = false
            if inTime, let captured { self.adoptSnappedWindow(captured) }
            finish()
            self.replayHeldInput()
        }
    }

    /// Takes the snapped window's own picture for every output, and shows it in the
    /// selection.
    func adoptSnappedWindow(_ captured: SnappedWindowCompositor.Window) {
        snappedWindowFrame = captured.frame
        snappedWindowShadowInsets = captured.shadowInsets
        snappedWindowImage = NSImage(
            cgImage: captured.image,
            size: NSSize(width: CGFloat(captured.image.width) / captured.scale,
                         height: CGFloat(captured.image.height) / captured.scale))
        if let screen = captured.screen, let frozen = screenshotImage {
            exchangeScreenshot(for: NSImage(cgImage: screen, size: frozen.size))
            frozenScreenUnderSnappedWindow = frozen
        }
        cachedCompositedImage = nil
        needsDisplay = true
    }

    /// The selection isn't the snapped window any more (moved, resized,
    /// cleared, or another one is starting): its capture must not end up in
    /// any output, and the frozen screen comes back as it was.
    func forgetSnappedWindow() {
        isCapturingSnappedWindow = false
        heldInput.removeAll()
        snappedWindowID = nil
        snappedWindowImage = nil
        snappedWindowFrame = nil
        snappedWindowShadowInsets = .zero
        guard let frozen = frozenScreenUnderSnappedWindow else { return }
        frozenScreenUnderSnappedWindow = nil
        exchangeScreenshot(for: frozen)
    }

    /// Swaps the frozen screen with or without the window's own capture in it.
    /// No edge a selection can snap to moves, so the boundary index stays.
    private func exchangeScreenshot(for image: NSImage) {
        isExchangingSnappedWindow = true
        screenshotImage = image
        isExchangingSnappedWindow = false
        rebindEffectSourcesToCanvas()
        remakeCovers()  // the other picture can show what another window hides here
    }

    // MARK: - Input during the capture

    /// Whether `event` came while a snapped window is being captured. A second
    /// click (a double-click copies) and keys then wait for the capture, in
    /// order; anything else is dropped: the selection is final but its
    /// toolbars aren't up yet.
    func waitsForSnappedWindow(_ event: NSEvent, replay: @escaping (OverlayView) -> Void) -> Bool {
        guard isCapturingSnappedWindow else { return false }
        let holds: Bool
        switch event.type {
        case .keyDown: holds = !event.isARepeat
        case .keyUp: holds = true
        case .leftMouseDown: holds = event.clickCount >= 2
        case .leftMouseDragged, .leftMouseUp:
            // The rest of a click that is waiting, not of one that was dropped.
            let lastMouse = heldInput.last { $0.event.type != .keyDown && $0.event.type != .keyUp }
            holds = lastMouse.map { $0.event.type != .leftMouseUp } ?? false
        default: holds = false
        }
        if holds { heldInput.append((event, replay)) }
        return true
    }

    /// Handles what came in during the capture. A replayed event may end the
    /// capture session, which empties the queue.
    private func replayHeldInput() {
        while !heldInput.isEmpty { heldInput.removeFirst().replay(self) }
    }

    // MARK: - Export

    /// The window snap's own capture (transparent corners, its shadow) with
    /// the annotations on top, at the capture's resolution.
    func renderSnappedWindow(_ windowImage: NSImage, includeAnnotations: Bool) -> NSImage? {
        guard let windowCG = windowImage.backingCGImage,
              windowImage.size.width > 0, windowImage.size.height > 0
        else { return nil }
        if !includeAnnotations || annotations.isEmpty, windowCG.bitsPerComponent == 8 {
            return NSImage(cgImage: windowCG, size: windowImage.size)
        }
        let imageRect = snappedWindowImageRect
        let scale = CGFloat(windowCG.width) / windowImage.size.width
        guard let cgCtx = CGContext(
            data: nil,
            width: windowCG.width, height: windowCG.height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: windowCG.rgbaContextColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        cgCtx.interpolationQuality = .none
        cgCtx.draw(windowCG, in: CGRect(x: 0, y: 0, width: windowCG.width, height: windowCG.height))

        if includeAnnotations {
            sealCensors()
            let toView = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -imageRect.minX, y: -imageRect.minY)
            let nsContext = NSGraphicsContext(cgContext: cgCtx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            // Same order as the live draw: censors, the spotlight dim, shapes.
            if !annotations.underDim.isEmpty {
                // Letters are opaque even where the page behind them isn't, so
                // a censor replaces the alpha of what it covers as well: kept,
                // it would show the text again on any other background.
                let insets = snappedWindowShadowInsets.scaled(by: scale)
                let outline = WindowOutline(of: windowCG, shadowInsets: insets)
                    ?? WindowOutline(frameOf: windowCG, shadowInsets: insets)
                cgCtx.saveGState()
                cgCtx.clip(to: outline.inside)
                cgCtx.concatenate(toView)
                for annotation in annotations.underDim {
                    annotation.draw(in: nsContext)
                }
                cgCtx.restoreGState()
                // Around the window it goes on source-atop: it changes the
                // corners' edge and the shadow, never the clear pixels past them.
                cgCtx.saveGState()
                cgCtx.clip(to: outline.outside)
                cgCtx.concatenate(toView)
                cgCtx.setBlendMode(.sourceAtop)
                cgCtx.beginTransparencyLayer(auxiliaryInfo: nil)
                for annotation in annotations.underDim {
                    annotation.draw(in: nsContext)
                }
                cgCtx.endTransparencyLayer()
                cgCtx.restoreGState()
            }
            cgCtx.concatenate(toView)
            // The whole image, not `highlightDimBounds`: a window that hangs
            // off the screen is dimmed there too.
            cgCtx.saveGState()
            cgCtx.setBlendMode(.sourceAtop)
            Annotation.drawHighlightDim(for: annotations, in: imageRect)
            cgCtx.restoreGState()
            for annotation in annotations.overDim {
                annotation.draw(in: nsContext)
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let cgImage = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: windowImage.size)
    }
}
