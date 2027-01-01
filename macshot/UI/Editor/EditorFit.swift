import Cocoa

/// The one fit of the picture to the editor window: ⌘1, the zoom menu, opening, turning and
/// cropping it, and undoing those.
extension OverlayView {
    /// Zooms so the canvas (the picture, not the margin around it) exactly fills the part of the
    /// window the toolbars leave free, and centers it there. `cap` keeps a picture smaller than
    /// that from being enlarged.
    func fitEditorCanvasToWindow(maxMagnification cap: CGFloat = .infinity) {
        guard isInsideScrollView, let scrollView = enclosingScrollView else { return }
        scrollView.layoutSubtreeIfNeeded()
        let canvas = selectionRect
        guard let fit = Self.magnification(fitting: canvas.size, in: scrollView) else { return }
        let magnification = max(scrollView.minMagnification, min(scrollView.maxMagnification, fit, cap))
        scrollView.magnification = magnification

        // Insets are screen points, the clip view's bounds are in units of the document.
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let free = Self.freeSize(of: scrollView)
        let shown = NSSize(width: free.width / magnification, height: free.height / magnification)
        // Too long even at the smallest zoom (a scroll capture), it starts at its top left.
        let center = clip.convert(NSPoint(x: min(canvas.midX, canvas.minX + shown.width / 2),
                                          y: max(canvas.midY, canvas.maxY - shown.height / 2)), from: self)
        let proposed = NSRect(x: center.x - insets.left / magnification - shown.width / 2,
                              y: center.y - insets.bottom / magnification - shown.height / 2,
                              width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clip)
        findTopBar()?.updateZoom(magnification)
    }

    /// Keep a picture that fits the window fitting once its size changes: turned, its long side
    /// may not fit where its short side did. One that filled the window fills it again, but is
    /// enlarged only if it was before. Zoomed in on a detail, the zoom is the user's.
    func keepImageInView(afterChangeFrom oldSize: NSSize) {
        guard isInsideScrollView, selectionRect.size != oldSize, let scrollView = enclosingScrollView,
              let fit = Self.magnification(fitting: oldSize, in: scrollView) else { return }
        let magnification = scrollView.magnification
        guard magnification <= fit * 1.001 else { return }
        let filledWindow = magnification >= fit * 0.999
        fitEditorCanvasToWindow(maxMagnification: !filledWindow ? magnification : magnification > 1 ? .infinity : 1)
    }

    private static func magnification(fitting size: NSSize, in scrollView: NSScrollView) -> CGFloat? {
        let free = freeSize(of: scrollView)
        guard free.width > 0, free.height > 0, size.width > 0, size.height > 0 else { return nil }
        return min(free.width / size.width, free.height / size.height)
    }

    /// What the toolbars leave of the window, in screen points.
    private static func freeSize(of scrollView: NSScrollView) -> NSSize {
        let window = scrollView.contentView.frame.size
        let toolbars = scrollView.contentInsets
        return NSSize(width: window.width - toolbars.left - toolbars.right,
                      height: window.height - toolbars.top - toolbars.bottom)
    }
}
