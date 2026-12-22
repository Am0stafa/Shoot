import Cocoa

/// A window snap is captured on its own: transparent outside the window's
/// rounded corners, with its system shadow when Settings includes it. Every
/// output of the snap is rendered from that capture, not from the frozen screen.
extension OverlayView {

    // MARK: - Geometry

    /// Where `snappedWindowImage` lies in view coordinates.
    var snappedWindowImageRect: NSRect {
        snappedWindowShadowInsets.outset(snappedWindowFrame ?? selectionRect)
    }

    /// Overlay outputs come from the snapped window's own capture.
    var exportsSnappedWindow: Bool {
        !isEditorMode && selectionIsWindowSnap && snappedWindowImage != nil
    }

    /// The overlay region an exported capture covers. Annotations are moved
    /// by its origin into the exported image's coordinates.
    var capturedRegionRect: NSRect {
        exportsSnappedWindow ? snappedWindowImageRect : pixelSnappedSelectionRect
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
        for annotation in annotations where annotation.tool == .pixelate {
            annotation.draw(in: context)
        }
        Annotation.drawHighlightDim(for: annotations, extra: currentAnnotation, in: selectionRect)
        for annotation in annotations where annotation.tool != .pixelate {
            annotation.draw(in: context)
        }
        currentAnnotation?.draw(in: context)
        context.restoreGraphicsState()
    }

    // MARK: - Capture

    /// Takes the snapped window's own capture. `frame` is the window frame in
    /// view coordinates; `scale` is the capture's pixels per point.
    func adoptSnappedWindowCapture(
        _ image: CGImage, frame: NSRect, shadowInsets: WindowShadowInsets, scale: CGFloat
    ) {
        snappedWindowFrame = frame
        snappedWindowShadowInsets = shadowInsets
        snappedWindowImage = NSImage(
            cgImage: image,
            size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        cachedCompositedImage = nil
        needsDisplay = true
    }

    /// Captures a freshly snapped window on its own, so `finish` (toolbars,
    /// pending actions, the editor) runs once that image is in; a failed
    /// capture leaves the screen crop. Element snaps are ordinary screen crops.
    func captureSnappedWindow(then finish: @escaping () -> Void) {
        guard selectionIsWindowSnap, let windowID = snappedWindowID,
              let viewWindow = window, let screen = viewWindow.screen
        else {
            finish()
            return
        }
        isCapturingSnappedWindow = true
        snappedWindowCaptureGeneration += 1
        let generation = snappedWindowCaptureGeneration
        let windowOrigin = viewWindow.frame.origin
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let scale = screen.backingScaleFactor
        let includeShadow = ScreenCaptureManager.windowCaptureIncludesShadow
        Task { [weak self] in
            let capture = await ScreenCaptureManager.captureWindow(
                windowID: windowID, scale: scale, includeShadow: includeShadow)
            guard let self, self.isCapturingSnappedWindow,
                  self.snappedWindowCaptureGeneration == generation
            else { return }
            self.isCapturingSnappedWindow = false
            if let capture {
                // CG global (top-left origin) to this overlay's view coordinates.
                let frame = NSRect(
                    x: capture.frame.minX - windowOrigin.x,
                    y: primaryHeight - capture.frame.maxY - windowOrigin.y,
                    width: capture.frame.width,
                    height: capture.frame.height)
                self.adoptSnappedWindowCapture(
                    capture.image, frame: frame, shadowInsets: capture.shadowInsets, scale: scale)
            }
            finish()
        }
    }

    // MARK: - Export

    /// The window snap's own capture (transparent corners, its shadow) with
    /// the annotations on top, at the capture's resolution.
    func renderSnappedWindow(_ windowImage: NSImage, includeAnnotations: Bool) -> NSImage? {
        guard let windowCG = windowImage.backingCGImage,
              windowImage.size.width > 0, windowImage.size.height > 0
        else { return nil }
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
            cgCtx.scaleBy(x: scale, y: scale)
            cgCtx.translateBy(x: -imageRect.minX, y: -imageRect.minY)
            let nsContext = NSGraphicsContext(cgContext: cgCtx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            // Same order as the live draw: censors, the spotlight dim, shapes.
            for annotation in annotations where annotation.tool == .pixelate {
                annotation.draw(in: nsContext)
            }
            // Source-atop: the dim darkens the window and its shadow, never
            // the transparent pixels outside the rounded corners.
            cgCtx.saveGState()
            cgCtx.setBlendMode(.sourceAtop)
            Annotation.drawHighlightDim(for: annotations, in: highlightDimBounds)
            cgCtx.restoreGState()
            for annotation in annotations where annotation.tool != .pixelate {
                annotation.draw(in: nsContext)
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let cgImage = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: windowImage.size)
    }
}
