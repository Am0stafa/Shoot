import Cocoa

/// A modeless native progress window owned by the export, not its editor.
/// It remains available for cancellation if the editor closes mid-export.
@MainActor
final class MediaExportProgressController: NSObject, NSWindowDelegate {
    private static var active: [UUID: MediaExportProgressController] = [:]
    private let job: MediaExportCoordinator.Job
    private var panel: NSPanel?
    private var ownerCloseObserver: NSObjectProtocol?
    private let label = NSTextField(labelWithString: "")
    /// Frames per second and time left.
    private let paceLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let cancelButton = NSButton(title: L("Cancel"), target: nil, action: nil)

    /// - Parameter owner: The window the export came from (an editor). The
    ///   panel stays above it: a normal-level panel vanished behind an
    ///   editor covering the screen as soon as the editor was clicked,
    ///   taking the only Cancel with it. If the owner closes first, the
    ///   panel stays on screen on its own.
    static func show(for job: MediaExportCoordinator.Job, above owner: NSWindow? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak owner] in
            guard !job.isFinished else { return }
            let controller = MediaExportProgressController(job: job)
            active[job.id] = controller
            controller.show(above: owner)
        }
    }

    private init(job: MediaExportCoordinator.Job) {
        self.job = job
        super.init()
    }

    private func show(above owner: NSWindow?) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 130),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = job.title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.delegate = self
        let content = NSView()
        panel.contentView = content
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        paceLabel.lineBreakMode = .byTruncatingTail
        paceLabel.font = UIFonts.monospacedDigit(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        paceLabel.textColor = .secondaryLabelColor
        progress.style = .bar
        progress.minValue = 0; progress.maxValue = 1
        progress.isIndeterminate = true
        progress.setAccessibilityLabel(job.status)
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        for view in [label, progress, paceLabel, cancelButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            progress.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            progress.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 14),
            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            paceLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            paceLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -12),
            paceLabel.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
        ])
        self.panel = panel
        job.observe { [weak self] in self?.update() }
        update()
        if let owner, owner.isVisible {
            attach(panel, to: owner)
        } else {
            panel.center()
        }
        panel.orderFront(nil)
    }

    /// Centers `panel` on `owner` and keeps it above the owner until the
    /// owner closes.
    private func attach(_ panel: NSPanel, to owner: NSWindow) {
        let frame = owner.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        owner.addChildWindow(panel, ordered: .above)
        ownerCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                    object: owner, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.detachFromOwner() }
        }
    }

    /// A child window leaves with its parent; the export outlives the editor.
    private func detachFromOwner() {
        if let ownerCloseObserver { NotificationCenter.default.removeObserver(ownerCloseObserver) }
        ownerCloseObserver = nil
        if let panel, let owner = panel.parent { owner.removeChildWindow(panel) }
    }

    private func update() {
        if job.isFinished {
            detachFromOwner()
            panel?.close()
            panel = nil
            Self.active.removeValue(forKey: job.id)
            (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
            return
        }
        label.stringValue = job.statusText
        paceLabel.stringValue = job.paceText ?? ""
        // Finishing the file has no progress of its own: the bar keeps
        // moving instead of standing still at its end.
        if let fraction = job.progress, fraction < 1, !job.isCancelling {
            progress.isIndeterminate = false
            progress.doubleValue = fraction
        } else {
            progress.isIndeterminate = true
            progress.startAnimation(nil)
        }
        cancelButton.isEnabled = job.canCancel
    }

    @objc private func cancel() { job.cancel() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { job.cancel(); return false }
}
