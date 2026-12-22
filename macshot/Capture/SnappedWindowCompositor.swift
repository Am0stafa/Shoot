import Cocoa

/// Prepares a snapped window's own capture for the overlay. Pure and free of
/// app state, so it runs off the main actor. Rects are in the overlay's view
/// coordinates (points, bottom-left origin) unless said otherwise.
nonisolated enum SnappedWindowCompositor {

    /// A snapped window as the overlay shows and exports it.
    struct Window {
        let image: CGImage
        let frame: CGRect
        let shadowInsets: WindowShadowInsets
        /// Pixels per point of `image`.
        let scale: CGFloat
        /// The frozen screen with the window's own capture in the selection.
        /// Nil when no overlay shows it.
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

        /// A CG global rect (top-left origin) in the overlay's view.
        func viewRect(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - origin.x, y: primaryHeight - rect.maxY - origin.y,
                   width: rect.width, height: rect.height)
        }
    }

    /// `attached` are the frames of the windows that belong to the captured
    /// one (`attachedWindows`), like its own frame in CG global coordinates.
    static func window(
        from capture: ScreenCaptureManager.WindowCapture, attached: [CGRect], in overlay: Overlay
    ) -> Window {
        let frame = overlay.viewRect(capture.frame)
        let imageRect = capture.shadowInsets.outset(frame)
        var image = capture.image
        var screen: CGImage?
        if let frozen = overlay.frozenScreen {
            image = adding(attached.map(overlay.viewRect), from: frozen, covering: overlay.bounds,
                           to: image, at: imageRect, windowFrame: frame) ?? image
            if !overlay.selection.isEmpty {
                screen = showing(image, at: imageRect, on: frozen, covering: overlay.bounds, within: overlay.selection)
            }
        }
        return Window(image: image, frame: frame, shadowInsets: capture.shadowInsets,
                      scale: capture.scale, screen: screen)
    }

    // MARK: - Attached windows

    static func attachedWindowsOnScreen(to windowID: CGWindowID) -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return attachedWindows(to: windowID, in: windows ?? [])
    }

    /// Frames (CG global) of the windows that belong to a window and lie over
    /// it: its sheets, popovers and menus. ScreenCaptureKit leaves them out of
    /// a single-window capture. They are its app's windows in front of it that
    /// are centered on it (sheets), untitled (alerts, popovers) or above the
    /// normal level (menus). A second document window is none of these and
    /// stays out, like any other app's. So does a window over the whole frame,
    /// an app's clear helper window rather than a sheet. `windows` is the
    /// window list, front to back.
    static func attachedWindows(to windowID: CGWindowID, in windows: [[String: Any]]) -> [CGRect] {
        guard let index = windows.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == Int(windowID) }),
              let frame = frame(of: windows[index]),
              let owner = windows[index][kCGWindowOwnerPID as String] as? Int
        else { return [] }
        return windows[..<index].compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? Int == owner,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let rect = self.frame(of: info), rect.intersects(frame), !rect.contains(frame)
            else { return nil }
            let isCentered = abs(rect.midX - frame.midX) <= 1
            let isUntitled = (info[kCGWindowName as String] as? String ?? "").isEmpty
            let isRaised = (info[kCGWindowLayer as String] as? Int ?? 0) > 0
            return isCentered || isUntitled || isRaised ? rect : nil
        }
    }

    private static func frame(of info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    // MARK: - Pixels

    /// How far around an attached window its shadow darkens the window below.
    private static let attachedShadowReach: CGFloat = 80

    /// The window's capture with its attached windows as the frozen screen
    /// shows them, never past the window's own outline. Nil without any.
    static func adding(
        _ attached: [CGRect], from frozenScreen: CGImage, covering bounds: CGRect,
        to capture: CGImage, at imageRect: CGRect, windowFrame: CGRect
    ) -> CGImage? {
        let areas = attached
            .map {
                $0.insetBy(dx: -attachedShadowReach, dy: -attachedShadowReach)
                    .intersection(windowFrame).intersection(bounds)
            }
            .filter { !$0.isEmpty }
        guard !areas.isEmpty, imageRect.width > 0,
              let mask = WindowShadowGeometry.windowMask(of: capture),
              let context = bitmapContext(holding: capture, covering: imageRect)
        else { return nil }
        context.clip(to: areas)
        context.clip(to: imageRect, mask: mask)
        context.setBlendMode(.sourceAtop)
        context.draw(frozenScreen, in: bounds)
        return context.makeImage()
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
