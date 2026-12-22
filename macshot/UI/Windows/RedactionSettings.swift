import Cocoa

/// The redaction controls of the Settings window: what history keeps of a
/// redacted capture (Capture tab) and how automatic redactions cover what they
/// find (Tools tab). Settings places them; they read and write their own keys.
@MainActor
final class RedactionSettings: NSObject {

    // MARK: - History

    func makeHistoryCheckbox() -> NSButton {
        let checkbox = NSButton(checkboxWithTitle: L("Keep redacted captures editable in history"),
                                target: self, action: #selector(historyChanged(_:)))
        checkbox.state = RedactedCapturePolicy.keepsEditable ? .on : .off
        return checkbox
    }

    var historyNote: String {
        L("When off, history keeps only the finished image of a redacted capture, without the original underneath. Captures already in history stay as they are.")
    }

    @objc private func historyChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: RedactedCapturePolicy.keepsEditableKey)
    }

    // MARK: - Automatic redaction

    /// Heading and spacing are the tab's own.
    func makeCoverRow() -> NSView {
        let label = NSTextField(labelWithString: L("Cover with:"))
        let popup = NSPopUpButton()
        for mode in CensorMode.allCases {
            popup.addItem(withTitle: mode.label)
            popup.lastItem?.tag = mode.rawValue
        }
        popup.selectItem(withTag: RedactionPreferences.cover.rawValue)
        popup.target = self
        popup.action = #selector(coverChanged(_:))
        popup.setAccessibilityLabel(label.stringValue)
        return NSStackView(views: [label, popup])
    }

    var coverNote: String {
        L("Used for the text, faces and people that are found automatically. The censor tool keeps its own style.")
    }

    @objc private func coverChanged(_ sender: NSPopUpButton) {
        if let mode = CensorMode(rawValue: sender.selectedTag()) { RedactionPreferences.cover = mode }
    }
}
