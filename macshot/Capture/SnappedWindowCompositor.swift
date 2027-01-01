import Cocoa

/// Makes the picture of a snapped window from its own capture and the frozen
/// screen. Pure and free of app state, so it runs off the main actor. Rects are
/// in the overlay's view coordinates (points, bottom-left origin) unless said
/// otherwise.
nonisolated enum SnappedWindowCompositor {

    /// A snapped window as the overlay shows and exports it.
    struct Window {
        let image: CGImage
        let frame: CGRect
        let shadowInsets: WindowShadowInsets
        /// Pixels per point of `image`.
        let scale: CGFloat
        /// The frozen screen with the window's own capture in the selection.
        /// Nil when no overlay shows it, or the frozen screen shows it already.
        let screen: CGImage?
    }

    /// The overlay a window was snapped in.
    struct Overlay {
        /// Bottom-left corner of the overlay window, in AppKit screen coordinates.
        let origin: CGPoint
        /// Height of the primary screen, which CG's top-left origin hangs from.
        let primaryHeight: CGFloat
        let bounds: CGRect
        /// The selection on the pixel grid: the part of the window on this
        /// display. Empty when the overlay isn't shown (Capture Active Window).
        let selection: CGRect
        let frozenScreen: CGImage?

        /// The display in CG global coordinates (top-left origin).
        var display: CGRect {
            CGRect(x: origin.x, y: primaryHeight - origin.y - bounds.height, width: bounds.width, height: bounds.height)
        }

        /// A CG global rect (top-left origin) in the overlay's view.
        func viewRect(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - origin.x, y: primaryHeight - rect.maxY - origin.y,
                   width: rect.width, height: rect.height)
        }
    }

    /// The picture of a window that was `listed` when the screen was frozen. What
    /// it shows comes from that screen, so it is what the user saw, popovers and
    /// menus included. Its own capture was taken later and only adds the clear
    /// corners and the shadow.
    ///
    /// Its own capture is the whole picture when another window covered it, or
    /// when the two don't fit together, like for a window that hangs off the
    /// display. Its sheets, popovers and menus still come from the frozen screen,
    /// unless it isn't where it was.
    static func window(
        from capture: ScreenCaptureManager.WindowCapture, as listed: FrozenWindow?, in overlay: Overlay
    ) -> Window {
        guard let listed, listed.isStill(at: capture.frame) else {
            return window(from: capture, attached: [], in: overlay)
        }
        let frozen = listed.part(on: overlay.display)
        let filled = withToolbar(capture, among: frozen.attached, showing: frozen.attached, in: overlay)
        let frame = overlay.viewRect(capture.frame), content = FrozenContent(of: filled, frame: frame, in: overlay)
        func showsOnlyTheWindow(_ rect: CGRect, inShadow: Bool) -> Bool {
            content?.showsOnlyTheWindow(in: overlay.viewRect(rect), inShadow: inShadow) ?? false
        }
        let covers = frozen.covers(showsOnlyTheWindow)
        let attached = frozen.attachedAreas(without: covers, showsOnlyTheWindow)
        guard let content, covers.isEmpty, content.isWhole, !content.hasClearParts,
              // A menu that lies on a corner continues in its smooth edge.
              let picture = content.picture(around: image(of: filled, with: attached, in: overlay))
        else {
            let own = withToolbar(capture, among: frozen.attached, showing: attached, in: overlay)
            return window(from: own, attached: attached, in: overlay)
        }
        return Window(image: picture, frame: frame, shadowInsets: capture.shadowInsets,
                      scale: capture.scale, screen: nil)
    }

    /// The window's own capture as its picture. `attached` is where its sheets,
    /// popovers and menus show, in CG global coordinates like its own frame.
    static func window(
        from capture: ScreenCaptureManager.WindowCapture, attached: [CGRect], in overlay: Overlay
    ) -> Window {
        let frame = overlay.viewRect(capture.frame)
        let image = image(of: capture, with: attached, in: overlay)
        let screen = overlay.selection.isEmpty ? nil : overlay.frozenScreen.flatMap {
            showing(image, at: capture.shadowInsets.outset(frame), on: $0, covering: overlay.bounds,
                    within: overlay.selection)
        }
        return Window(image: image, frame: frame, shadowInsets: capture.shadowInsets,
                      scale: capture.scale, screen: screen)
    }

    // MARK: - Pixels

    /// The window's capture with its sheets, popovers and menus as the frozen
    /// screen shows them, never past the window's own outline.
    private static func image(
        of capture: ScreenCaptureManager.WindowCapture, with attached: [CGRect], in overlay: Overlay
    ) -> CGImage {
        let frame = overlay.viewRect(capture.frame)
        let areas = attached
            .map { overlay.viewRect($0).intersection(frame).intersection(overlay.bounds) }
            .filter { !$0.isEmpty }
        let imageRect = capture.shadowInsets.outset(frame)
        guard !areas.isEmpty, imageRect.width > 0, let frozenScreen = overlay.frozenScreen,
              let context = bitmapContext(holding: capture.image, covering: imageRect)
        else { return capture.image }
        // A popover is small, the window needn't be: only the part that changes is masked.
        let changed = areas.reduce(CGRect.null) { $0.union($1) }, scale = CGFloat(capture.image.width) / imageRect.width
        let pixels = CGRect(x: (changed.minX - imageRect.minX) * scale, y: (imageRect.maxY - changed.maxY) * scale,
                            width: changed.width * scale, height: changed.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height))
        guard let mask = capture.image.cropping(to: pixels).flatMap(WindowShadowGeometry.windowMask)
        else { return capture.image }
        context.setShouldAntialias(false)  // half a pixel of another window would show
        context.clip(to: areas)
        context.clip(to: CGRect(x: imageRect.minX + pixels.minX / scale, y: imageRect.maxY - pixels.maxY / scale,
                                width: pixels.width / scale, height: pixels.height / scale), mask: mask)
        context.setBlendMode(.sourceAtop)
        context.draw(frozenScreen, in: overlay.bounds)
        return context.makeImage() ?? capture.image
    }

    /// The toolbar of a full-screen app is a window of its own, and the app's
    /// window can be clear under it: a hole in the capture. `attached` are the
    /// frames of the toolbar and everything else that belongs to the window; the
    /// frozen screen fills the hole, as far as it shows them (`areas`).
    private static func withToolbar(
        _ capture: ScreenCaptureManager.WindowCapture, among attached: [CGRect], showing areas: [CGRect],
        in overlay: Overlay
    ) -> ScreenCaptureManager.WindowCapture {
        let frame = overlay.viewRect(capture.frame), imageRect = capture.shadowInsets.outset(frame), scale = capture.scale
        let holes = attached.map { overlay.viewRect($0).intersection(frame).intersection(overlay.bounds) }.filter { area in
            // A round corner is clear as well, but never this large.
            guard min(area.width, area.height) >= 28,
                  let row = capture.image.cropping(to: CGRect(
                    x: (area.minX - imageRect.minX) * scale, y: (imageRect.maxY - area.midY) * scale,
                    width: area.width * scale, height: 1))
            else { return false }
            return WindowShadowGeometry.alphaBounds(of: row) == nil
        }
        guard !holes.isEmpty, !areas.isEmpty, let frozenScreen = overlay.frozenScreen,
              let context = bitmapContext(holding: capture.image, covering: imageRect)
        else { return capture }
        context.setShouldAntialias(false)  // half a pixel of another window would show
        context.clip(to: holes)
        context.clip(to: areas.map(overlay.viewRect))
        context.setBlendMode(.copy)
        context.draw(frozenScreen, in: overlay.bounds)
        return ScreenCaptureManager.WindowCapture(
            image: context.makeImage() ?? capture.image, frame: capture.frame,
            shadowInsets: capture.shadowInsets, scale: scale)
    }

    /// The frozen screen with the window's own capture over the selection, so
    /// the overlay shows what its outputs hold: a window that was partly
    /// covered is whole here too, and censors, loupes, the color sampler and
    /// text recognition read the pixels that get exported. The screen around
    /// the window's corners stays, and with it the shadow already there.
    static func showing(
        _ capture: CGImage, at imageRect: CGRect,
        on frozenScreen: CGImage, covering bounds: CGRect, within selection: CGRect
    ) -> CGImage? {
        guard bounds.width > 0,
              let mask = WindowShadowGeometry.windowMask(of: capture),
              let context = bitmapContext(holding: frozenScreen, covering: bounds)
        else { return nil }
        context.clip(to: selection)
        context.clip(to: imageRect, mask: mask)
        context.draw(capture, in: imageRect)
        return context.makeImage()
    }

    /// A bitmap with the image's pixels, size and color space, drawn into in
    /// the coordinates of `rect`, which the image covers.
    private static func bitmapContext(holding image: CGImage, covering rect: CGRect) -> CGContext? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: image.rgbaContextColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Pixels map 1:1 onto pixels; nothing may blend its neighbours.
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setBlendMode(.normal)
        context.scaleBy(x: CGFloat(image.width) / rect.width, y: CGFloat(image.height) / rect.height)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        return context
    }
}
