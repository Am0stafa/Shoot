import AppKit

/// The clipboard as it was when an output was asked for. An output that is
/// ready only later, such as an export or a recording whose audio is merged
/// first, must not replace what the user copied meanwhile.
@MainActor
struct ClipboardMoment {
    private let pasteboard: NSPasteboard
    private let changes: Int
    private let screenshots: Int

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        changes = pasteboard.changeCount
        screenshots = ImageEncoder.copiesStarted
    }

    /// Nothing was copied since. A screenshot counts from the click, while it
    /// is still being encoded: it gives way to anything written before it.
    var isCurrent: Bool { pasteboard.changeCount == changes && ImageEncoder.copiesStarted == screenshots }
}
