import AppKit

/// "Copy Diagnostics" in Settings › About, with a line that says what it
/// copies and then what came of it.
final class CopyDiagnosticsView: NSStackView {
    private let collect: @MainActor () async -> String
    private let pasteboard: NSPasteboard
    private let button = NSButton(title: L("Copy Diagnostics"), target: nil, action: nil)
    private let note = NSTextField(wrappingLabelWithString: "")
    private var reset: DispatchWorkItem?

    private static var idleNote: String {
        L("For problem reports: details about macshot and this Mac, permissions, settings and the last log lines. Names, files and keys are left out.")
    }

    init(pasteboard: NSPasteboard = .general,
         collect: @escaping @MainActor () async -> String = { await DiagnosticsCollector.reportText() }) {
        self.collect = collect
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        spacing = 6

        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(copyReport)
        addArrangedSubview(button)

        note.stringValue = Self.idleNote
        note.isSelectable = false
        note.alignment = .center
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
        addArrangedSubview(note)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func copyReport() {
        let clipboard = pasteboard.changeCount
        reset?.cancel()
        let hadFocus = window?.firstResponder === button
        button.isEnabled = false
        note.stringValue = L("Collecting…")
        Task { @MainActor [weak self, collect, pasteboard] in
            let report = await collect()
            // It can take seconds. Whatever was copied meanwhile stays.
            let isFree = pasteboard.changeCount == clipboard
            if isFree {
                pasteboard.clearContents()
                pasteboard.setString(report, forType: .string)
            }
            self?.finish(isFree ? L("Copied to clipboard!") : L("Not copied: the clipboard changed in the meantime."),
                         givingFocusBack: hadFocus)
        }
    }

    private func finish(_ result: String, givingFocusBack: Bool) {
        button.isEnabled = true
        // A button loses the keyboard when it is disabled.
        if givingFocusBack, let window, window.firstResponder === window { window.makeFirstResponder(button) }
        note.stringValue = result
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: result, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
        let reset = DispatchWorkItem { [weak self] in self?.note.stringValue = Self.idleNote }
        self.reset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: reset)
    }
}
