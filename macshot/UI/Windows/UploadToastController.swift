import Cocoa
import os

class UploadToastController {

    private var window: NSPanel?
    private var statusLabel: NSTextField?
    private var linkLabel: NSTextField?
    private var openButton: NSButton?
    private var iconView: NSImageView?
    private var spinner: NSProgressIndicator?
    private var dismissTask: DispatchWorkItem?
    /// The auto-dismiss delay last scheduled, restarted when a temporarily
    /// hidden toast returns.
    private var autoDismissSeconds: Double?
    private var currentLink: String?
    private var noticeActions: [NoticeAction] = []
    /// A notice's response to a click outside its buttons, which dismisses it.
    private var noticeClickAway: (() -> Void)?
    private(set) var isTemporarilyHidden = false
    /// Whether the toast slides away when it is dismissed (see `show`).
    private var animatesOut = true
    var onDismiss: (() -> Void)?

    /// The toast's panel while it exists.
    var panel: NSPanel? { window }

    /// A button of a notice (`showNotice`). Clicking it closes the notice.
    struct NoticeAction {
        let title: String
        let handler: () -> Void
    }

    private let toastWidth: CGFloat = 380
    private let cornerRadius: CGFloat = 14

    /// False when `show(status:)` found no screen to show it on.
    var isOnScreen: Bool { window != nil }

    func show(status: String) {
        show(status: status, asNotice: false)
    }

    /// Every toast leaves the screen whenever macshot captures it
    /// (`setTemporarilyHidden`), so none is `.stationary`: macOS keeps an
    /// ordered-out stationary window on the screen. A toast hidden before it
    /// is shown starts off screen. A notice also goes in place and leaves at
    /// once, without the slide: window animations stall while the display
    /// sleeps, never finishing (see `animateOut` for the toasts that slide).
    private func show(status: String, asNotice: Bool) {
        guard let screen = NSScreen.preferred else { return }
        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let toastHeight: CGFloat = 56
        let topPadding: CGFloat = 12

        // Top-center, just below the menu bar
        let x = screenFrame.midX - toastWidth / 2
        let startY = visibleFrame.maxY + 10
        let finalY = visibleFrame.maxY - toastHeight - topPadding
        let slidesIn = !asNotice && !isTemporarilyHidden

        let panel = NSPanel(
            contentRect: NSRect(x: x, y: slidesIn ? startY : finalY, width: toastWidth, height: toastHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces]

        let contentView = ToastBackgroundView(frame: NSRect(origin: .zero, size: NSSize(width: toastWidth, height: toastHeight)))
        contentView.cornerRadius = cornerRadius
        contentView.onClicked = { [weak self] in self?.backgroundClicked() }
        panel.contentView = contentView

        // App icon
        let icon = NSImageView(frame: NSRect(x: 14, y: (toastHeight - 28) / 2, width: 28, height: 28))
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(icon)
        self.iconView = icon

        // Spinner (overlays the icon area during upload)
        let spinnerView = NSProgressIndicator(frame: NSRect(x: 14, y: (toastHeight - 20) / 2, width: 20, height: 20))
        spinnerView.style = .spinning
        spinnerView.controlSize = .small
        spinnerView.startAnimation(nil)
        contentView.addSubview(spinnerView)
        self.spinner = spinnerView
        icon.isHidden = true

        // Status label
        let label = NSTextField(labelWithString: status)
        label.frame = NSRect(x: 50, y: (toastHeight - 18) / 2, width: toastWidth - 66, height: 18)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        contentView.addSubview(label)
        self.statusLabel = label

        self.window = panel
        animatesOut = !asNotice
        guard !isTemporarilyHidden else { return }
        panel.orderFrontRegardless()
        guard slidesIn else { return }

        // Animate in from top
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(
                NSRect(x: x, y: finalY, width: toastWidth, height: toastHeight),
                display: true
            )
        }
    }

    func updateProgress(_ fraction: Double) {
        statusLabel?.stringValue = String(format: L("Uploading... %d%%"), Int(fraction * 100))
    }

    func showSuccess(link: String, deleteURL: String) {
        guard let window = window, let contentView = window.contentView else { return }
        self.currentLink = link

        // Remove spinner, show icon
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        iconView?.isHidden = false

        // Remove old status label
        statusLabel?.removeFromSuperview()
        statusLabel = nil

        // Compute height based on link text length
        let linkFont = NSFont.systemFont(ofSize: 11)
        let maxLinkW = toastWidth - 140
        let linkTextSize = (link as NSString).boundingRect(
            with: NSSize(width: maxLinkW, height: 200),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: linkFont]
        ).size
        let linkH = max(16, ceil(linkTextSize.height))
        let toastHeight = max(64, linkH + 42)

        // Resize and reposition (stay top-center)
        guard let screen = NSScreen.preferred else { return }
        let visibleFrame = screen.visibleFrame
        let topPadding: CGFloat = 12
        let x = screen.frame.midX - toastWidth / 2
        let y = visibleFrame.maxY - toastHeight - topPadding

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            window.animator().setFrame(NSRect(x: x, y: y, width: toastWidth, height: toastHeight), display: true)
        }
        contentView.frame = NSRect(origin: .zero, size: NSSize(width: toastWidth, height: toastHeight))
        contentView.needsDisplay = true

        // Reposition icon
        iconView?.frame = NSRect(x: 14, y: (toastHeight - 28) / 2, width: 28, height: 28)

        // Title
        let titleLabel = NSTextField(labelWithString: L("URL copied to the clipboard"))
        titleLabel.frame = NSRect(x: 50, y: toastHeight - 28, width: toastWidth - 140, height: 18)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)
        self.statusLabel = titleLabel

        // Link (subtitle)
        let linkLabel = NSTextField(wrappingLabelWithString: link)
        linkLabel.frame = NSRect(x: 50, y: 10, width: toastWidth - 140, height: linkH)
        linkLabel.font = linkFont
        linkLabel.textColor = .secondaryLabelColor
        linkLabel.isSelectable = false
        contentView.addSubview(linkLabel)
        self.linkLabel = linkLabel

        // "Open" button (native-looking, right side)
        let btn = NSButton(frame: NSRect(x: toastWidth - 76, y: (toastHeight - 28) / 2, width: 62, height: 28))
        btn.title = L("Open")
        btn.bezelStyle = .rounded
        btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        btn.target = self
        btn.action = #selector(openLink)
        contentView.addSubview(btn)
        self.openButton = btn

        // Auto-dismiss after 8 seconds
        scheduleDismiss(seconds: 8)
    }

    /// `asUploadFailure` prefixes the message with "Upload failed:". Failures
    /// that aren't uploads (a save that couldn't be written, a recording that
    /// produced nothing) pass false and supply their own wording.
    func showError(message: String, asUploadFailure: Bool = true) {
        // The app logs the other failures it shows here (`showFailureToast`).
        if asUploadFailure { Log.export.error("Upload failed: \(Log.scrub(message), privacy: .public)") }
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        iconView?.isHidden = false

        guard let panel = window, let contentView = panel.contentView else { return }

        // A server's answer can be longer than the screen is high.
        let message = message.count > 400 ? message.prefix(400) + "…" : message
        let fullMessage = asUploadFailure ? String(format: L("Upload failed: %@"), message) : message
        let maxLabelW = toastWidth - 66  // 50 left pad + 16 right pad
        // Update label to wrap
        statusLabel?.stringValue = fullMessage
        statusLabel?.textColor = .systemRed
        statusLabel?.lineBreakMode = .byWordWrapping
        statusLabel?.maximumNumberOfLines = 0
        let textHeight = statusLabel.map { Self.wrappedTextHeight(of: $0, width: maxLabelW) } ?? 18

        let toastHeight = max(56, textHeight + 28)

        // Resize and reposition
        guard let screen = NSScreen.preferred else { return }
        let visibleFrame = screen.visibleFrame
        let topPadding: CGFloat = 12
        let x = screen.frame.midX - toastWidth / 2
        let y = visibleFrame.maxY - toastHeight - topPadding

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().setFrame(NSRect(x: x, y: y, width: toastWidth, height: toastHeight), display: true)
        }
        contentView.frame = NSRect(origin: .zero, size: NSSize(width: toastWidth, height: toastHeight))
        contentView.needsDisplay = true

        statusLabel?.frame = NSRect(x: 50, y: (toastHeight - textHeight) / 2, width: maxLabelW, height: textHeight)

        // Reposition icon
        iconView?.frame = NSRect(x: 14, y: (toastHeight - 28) / 2, width: 28, height: 28)

        scheduleDismiss(seconds: 6)
    }

    /// A notice: the message above a row of buttons, such as a recovered
    /// recording's Open and Show in Finder. The panel never activates
    /// macshot, and hiding it always takes it off screen (see `show`).
    /// Clicking the toast outside its buttons dismisses it and calls
    /// `onClickAway`; with `dismissAfter`, it also leaves on its own after
    /// that many seconds on screen, without calling anything.
    func showNotice(_ message: String, actions: [NoticeAction], dismissAfter seconds: Double? = nil,
                    onClickAway: (() -> Void)? = nil) {
        show(status: message, asNotice: true)
        noticeClickAway = onClickAway
        if let seconds { scheduleDismiss(seconds: seconds) }
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        iconView?.isHidden = false
        guard let panel = window, let contentView = panel.contentView, let label = statusLabel,
              let screen = NSScreen.preferred else { return }
        noticeActions = actions

        let labelWidth = toastWidth - 66  // 50 left pad + 16 right pad
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        let textHeight = Self.wrappedTextHeight(of: label, width: labelWidth)
        let buttonHeight: CGFloat = 28
        let toastHeight = 14 + textHeight + 10 + buttonHeight + 12

        let x = screen.frame.midX - toastWidth / 2
        let y = screen.visibleFrame.maxY - toastHeight - 12
        panel.setFrame(NSRect(x: x, y: y, width: toastWidth, height: toastHeight), display: true)
        contentView.frame = NSRect(origin: .zero, size: NSSize(width: toastWidth, height: toastHeight))
        contentView.needsDisplay = true

        label.frame = NSRect(x: 50, y: toastHeight - 14 - textHeight, width: labelWidth, height: textHeight)
        iconView?.frame = NSRect(x: 14, y: toastHeight - 14 - 28, width: 28, height: 28)

        // Right-aligned, in order, the last action rightmost.
        var right = toastWidth - 14
        for (index, action) in actions.enumerated().reversed() {
            let button = NSButton(title: action.title, target: self, action: #selector(noticeButtonClicked(_:)))
            button.bezelStyle = .rounded
            button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            button.tag = index
            button.sizeToFit()
            let width = max(72, button.frame.width + 8)
            button.frame = NSRect(x: right - width, y: 12, width: width, height: buttonHeight)
            contentView.addSubview(button)
            right -= width + 8
        }
    }

    @objc private func noticeButtonClicked(_ sender: NSButton) {
        withExtendedLifetime(self) {
            guard noticeActions.indices.contains(sender.tag) else { return }
            let handler = noticeActions[sender.tag].handler
            dismiss()
            handler()
        }
    }

    private func backgroundClicked() {
        let handler = noticeClickAway
        noticeClickAway = nil
        animateOut()
        handler?()
    }

    /// Takes the toast off screen without dismissing it (while macshot
    /// captures the screen, so it is never in a screenshot or recording) and
    /// brings it back. An auto-dismiss countdown runs only while it is on
    /// screen, and starts over on return. Set before `show`, the toast starts
    /// off screen.
    func setTemporarilyHidden(_ hidden: Bool) {
        guard hidden != isTemporarilyHidden else { return }
        isTemporarilyHidden = hidden
        guard let window else { return }
        if hidden {
            dismissTask?.cancel()
            dismissTask = nil
            window.orderOut(nil)
        } else {
            window.orderFrontRegardless()
            if let seconds = autoDismissSeconds { scheduleDismiss(seconds: seconds) }
        }
    }

    private func scheduleDismiss(seconds: Double) {
        dismissTask?.cancel()
        dismissTask = nil
        autoDismissSeconds = seconds
        // A hidden toast's time starts once it is back on screen.
        guard !isTemporarilyHidden else { return }
        let task = DispatchWorkItem { [weak self] in
            self?.animateOut()
        }
        dismissTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    @objc private func openLink() {
        guard let link = currentLink, let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
        dismiss()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        autoDismissSeconds = nil
        noticeClickAway = nil
        isTemporarilyHidden = false
        window?.orderOut(nil)
        window?.close()
        window = nil
        statusLabel = nil
        linkLabel = nil
        openButton = nil
        iconView = nil
        spinner = nil
        noticeActions = []
        onDismiss?()
        onDismiss = nil
    }

    private func animateOut() {
        guard let window = window else { return }
        guard animatesOut else { dismiss(); return }
        let frame = window.frame
        guard let screen = NSScreen.preferred else { dismiss(); return }
        let offscreenY = screen.visibleFrame.maxY + 10

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().setFrame(
                NSRect(x: frame.minX, y: offscreenY, width: frame.width, height: frame.height),
                display: true
            )
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.dismiss()
        })
        // The slide never finishes while the display sleeps, and a toast's
        // `onDismiss` (the failure toast frees its slot there) must not wait
        // for it: the toast goes on time either way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            self.dismiss()
        }
    }

    /// The height `label` needs for all of its text at `width`, measured by
    /// the label's own cell, which wraps inside its padding: the string's
    /// bare bounding box can be a line short (an Arabic notice was clipped).
    static func wrappedTextHeight(of label: NSTextField, width: CGFloat) -> CGFloat {
        ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 18)
    }
}

// MARK: - Result message

extension UploadToastController {
    /// A finished result in plain text ("Saved to …"), optionally with one
    /// button under it, such as Show in Finder, which runs `action` and
    /// closes the toast. The toast leaves on its own, later with a button.
    func showMessage(_ message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        iconView?.isHidden = false
        guard let panel = window, let contentView = panel.contentView,
              let screen = NSScreen.preferred else { return }

        let labelWidth = toastWidth - 66  // 50 left pad + 16 right pad
        statusLabel?.stringValue = message
        statusLabel?.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        statusLabel?.textColor = .labelColor
        statusLabel?.lineBreakMode = .byWordWrapping
        statusLabel?.maximumNumberOfLines = 0
        let textHeight = statusLabel.map { Self.wrappedTextHeight(of: $0, width: labelWidth) } ?? 18
        var button: ToastActionButton?
        if let actionTitle, let action {
            let actionButton = ToastActionButton(frame: .zero)
            actionButton.title = actionTitle
            actionButton.bezelStyle = .rounded
            actionButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            actionButton.handler = { [weak self] in
                action()
                self?.dismiss()
            }
            actionButton.sizeToFit()
            contentView.addSubview(actionButton)
            button = actionButton
        }
        // The button sits under the message, so no translation of its title
        // is cut off and the message keeps the toast's width.
        let buttonHeight: CGFloat = 28
        let toastHeight = button == nil ? max(56, textHeight + 28) : 14 + textHeight + 10 + buttonHeight + 12

        let x = screen.frame.midX - toastWidth / 2
        let y = screen.visibleFrame.maxY - toastHeight - 12
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().setFrame(NSRect(x: x, y: y, width: toastWidth, height: toastHeight), display: true)
        }
        contentView.frame = NSRect(origin: .zero, size: NSSize(width: toastWidth, height: toastHeight))
        contentView.needsDisplay = true

        if let button {
            statusLabel?.frame = NSRect(x: 50, y: toastHeight - 14 - textHeight, width: labelWidth, height: textHeight)
            iconView?.frame = NSRect(x: 14, y: toastHeight - 14 - 28, width: 28, height: 28)
            let width = min(toastWidth - 64, max(72, button.frame.width + 8))
            button.frame = NSRect(x: toastWidth - 14 - width, y: 12, width: width, height: buttonHeight)
        } else {
            statusLabel?.frame = NSRect(x: 50, y: (toastHeight - textHeight) / 2, width: labelWidth, height: textHeight)
            iconView?.frame = NSRect(x: 14, y: (toastHeight - 28) / 2, width: 28, height: 28)
        }
        scheduleDismiss(seconds: button == nil ? 4 : 8)
    }
}

/// A toast button that runs its own closure, so the toast stores no action.
private final class ToastActionButton: NSButton {
    var handler: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(performHandler)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func performHandler() {
        // The handler closes the toast, which releases this button.
        withExtendedLifetime(self) { handler?() }
    }
}

// MARK: - Background view (mimics macOS notification appearance)

private class ToastBackgroundView: NSView {

    var cornerRadius: CGFloat = 14
    var onClicked: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        // Don't dismiss if clicking the "Open" button — let it handle itself
        let point = convert(event.locationInWindow, from: nil)
        let buttons = subviews.filter { $0 is NSButton }
        for subview in buttons {
            if subview.frame.contains(point) {
                super.mouseDown(with: event)
                return
            }
        }
        onClicked?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)

        // Use the system visual effect material colors for a native feel
        if NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            NSColor(white: 0.18, alpha: 0.92).setFill()
        } else {
            NSColor(white: 0.98, alpha: 0.95).setFill()
        }
        path.fill()

        // Subtle border
        NSColor.separatorColor.withAlphaComponent(0.3).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        border.lineWidth = 0.5
        border.stroke()
    }
}
