import AppKit

/// Rows shared by the panels in `VideoInspector+*.swift`.
extension VideoInspectorView {

    /// A push button that runs a closure.
    func actionButton(_ title: String, symbol: String?, primary: Bool = false,
                      run: @escaping () -> Void) -> VideoPillButton {
        let handler = ClosureTarget(run)
        let button = VideoPillButton(title: title, symbol: symbol, target: handler, action: #selector(ClosureTarget.run(_:)))
        objc_setAssociatedObject(button, &ClosureTarget.key, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if primary {
            button.fill = VideoEditorStyle.accent
            button.textColor = .white
        }
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return button
    }

    /// "Label … [swatch]": one color of the project.
    func colorRow(_ title: String, get: @escaping () -> VideoRGBA, change: VideoEditChange = [.render],
                  set: @escaping (VideoProject, VideoRGBA) -> Void) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.addArrangedSubview(VideoEditorStyle.label(title, size: 12))
        row.addArrangedSubview(NSView())
        let swatch = ColorSwatchButton(color: NSColor(get())) { [weak self] color in
            self?.document.edit(change) { set($0, color.videoRGBA) }
            self?.document.rememberLook()
        }
        swatch.setAccessibilityLabel(title)
        row.addArrangedSubview(swatch)
        refreshers.append { [weak swatch] in swatch?.color = NSColor(get()) }
        return row
    }

    /// Text of the project, saved when editing ends (Return, Tab or a click
    /// elsewhere), so typing a word is one undo step.
    func textField(_ placeholder: String, height: CGFloat = 24, get: @escaping () -> String,
                   change: VideoEditChange = [.render, .segments],
                   set: @escaping (VideoProject, String) -> Void) -> NSTextField {
        let field = NSTextField(string: get())
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if height > 30 {
            field.usesSingleLineMode = false
            field.lineBreakMode = .byWordWrapping
            field.cell?.wraps = true
            field.cell?.isScrollable = false
        } else {
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
        }
        field.heightAnchor.constraint(equalToConstant: height).isActive = true
        let handler = ClosureTarget { [weak self, weak field] in
            guard let self, let field, field.stringValue != get() else { return }
            self.document.edit(change) { set($0, field.stringValue) }
        }
        field.target = handler
        field.action = #selector(ClosureTarget.run(_:))
        field.cell?.sendsActionOnEndEditing = true
        objc_setAssociatedObject(field, &ClosureTarget.key, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        refreshers.append { [weak field] in
            // Never replace what is being typed.
            guard let field, field.currentEditor() == nil else { return }
            field.stringValue = get()
        }
        return field
    }
}

/// Target for controls that run a closure; keep it alive by associating it
/// with the control.
final class ClosureTarget: NSObject {
    static var key: UInt8 = 0
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run(_ sender: Any?) { action() }
}
