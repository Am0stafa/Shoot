import AppKit

/// What finishes in the background, such as captions or an import, shows in the
/// panel at once, but not under a text that is being typed: without its field the
/// next letters would be shortcuts, and C would cut the video.
extension VideoInspectorView {

    /// Something is being typed in this window, or chosen in a popover.
    var isInUse: Bool {
        (window?.firstResponder as? NSTextView)?.isEditable == true || PopoverHelper.isVisible
    }

    /// Rebuilds the panel for something nobody clicked, once it isn't in use.
    func rebuildWhenFree() {
        let center = NotificationCenter.default
        for name in [NSText.didEndEditingNotification, NSPopover.didCloseNotification] {
            center.removeObserver(self, name: name, object: nil)
            if isInUse { center.addObserver(self, selector: #selector(useEnded), name: name, object: nil) }
        }
        if !isInUse { rebuildInPlace() }
    }

    /// Asks again a moment later: Tab goes from one field to the next.
    @objc private func useEnded() {
        DispatchQueue.main.async { [weak self] in self?.rebuildWhenFree() }
    }
}
