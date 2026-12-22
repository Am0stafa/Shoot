import Foundation

/// Whether history may keep what a redaction hides.
///
/// A capture with a redaction is stored as the finished picture only. The raw
/// image and the editable annotations beside it would let anyone who can read
/// the history folder (a backup, a synced folder, a borrowed Mac) undo the
/// redaction. The price is that such a capture can't be edited again from
/// history, so there is a setting for those who would rather keep that.
enum RedactedCapturePolicy {
    static let keepsEditableKey = "keepRedactedCapturesEditable"

    /// Off until the user turns it on in Settings > Capture.
    static var keepsEditable: Bool { UserDefaults.standard.bool(forKey: keepsEditableKey) }

    static func flattens(_ annotations: [Annotation]?) -> Bool {
        !keepsEditable && annotations?.contains(where: \.isRedaction) == true
    }
}
