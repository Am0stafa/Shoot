import AppKit

/// What a job in the background is doing, how far it is, and Cancel. A panel
/// is rebuilt often, so the job is asked for its state when this appears.
final class VideoJobProgressView: NSStackView {
    let status = VideoEditorStyle.label("", size: 12)
    private let bar = NSProgressIndicator()
    private let onCancel: () -> Void
    private(set) var cancelButton: VideoPillButton!

    init(_ text: String, progress: Double, cancel: @escaping () -> Void) {
        onCancel = cancel
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 0
        status.cell?.wraps = true
        status.preferredMaxLayoutWidth = VideoInspectorView.panelWidth - 32 - 24
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        cancelButton = VideoPillButton(title: L("Cancel"), target: self, action: #selector(cancelJob))
        cancelButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        for view in [status, bar] as [NSView] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        addArrangedSubview(cancelButton)
        show(text, progress: progress)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String? = nil, progress: Double) {
        if let text {
            status.stringValue = text
            bar.setAccessibilityLabel(text)
        }
        bar.doubleValue = min(1, max(0, progress))
    }

    @objc private func cancelJob() { onCancel() }
}
