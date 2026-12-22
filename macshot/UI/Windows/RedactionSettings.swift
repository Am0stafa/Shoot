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
}
