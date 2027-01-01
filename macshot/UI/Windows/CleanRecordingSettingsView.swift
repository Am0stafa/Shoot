import AppKit

/// Settings › Recording › Clean recording: what recordings leave out
/// (`CleanRecordingOptions`).
final class CleanRecordingSettingsView: NSStackView {
    let desktopItems = NSButton(checkboxWithTitle: L("Hide desktop icons and widgets"), target: nil, action: nil)
    let notifications = NSButton(checkboxWithTitle: L("Hide notification banners"), target: nil, action: nil)
    let previewsAndPins = NSButton(checkboxWithTitle: L("Hide macshot previews and pins"), target: nil, action: nil)
    let apps = NeverRecordedAppsView()

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8

        let options = CleanRecordingOptions.stored()
        bind(desktopItems, to: CleanRecordingOptions.hidesDesktopItemsKey, isOn: options.hidesDesktopItems)
        bind(notifications, to: CleanRecordingOptions.hidesNotificationsKey, isOn: options.hidesNotifications)
        bind(previewsAndPins, to: CleanRecordingOptions.hidesPreviewsAndPinsKey, isOn: options.hidesPreviewsAndPins)

        addArrangedSubview(desktopItems)
        add(notifications, note: L("Also hides Notification Center. To silence notifications, turn on a Focus."))
        add(previewsAndPins, note: L("You still see your pins. Previews come back when the recording ends."))
        add(apps, note: L("Their windows and sounds are left out of every recording."))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func bind(_ checkbox: NSButton, to key: String, isOn: Bool) {
        checkbox.identifier = NSUserInterfaceItemIdentifier(key)
        checkbox.state = isOn ? .on : .off
        checkbox.target = self
        checkbox.action = #selector(checkboxChanged(_:))
    }

    @objc private func checkboxChanged(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        UserDefaults.standard.set(sender.state == .on, forKey: key)
    }

    private func add(_ view: NSView, note text: String) {
        addArrangedSubview(view)
        setCustomSpacing(2, after: view)
        addArrangedSubview(NSTextField.settingsNote(text))
    }
}

extension NSTextField {
    /// What the Settings window has room for beside its label column. A note that
    /// counts on more loses its last line in some languages.
    static let settingsNoteWidth: CGFloat = 390

    /// The small gray text below a setting.
    static func settingsNote(_ text: String) -> NSTextField {
        let note = NSTextField(wrappingLabelWithString: text)
        note.isSelectable = false
        note.font = NSFont.systemFont(ofSize: 10)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = settingsNoteWidth
        return note
    }
}
