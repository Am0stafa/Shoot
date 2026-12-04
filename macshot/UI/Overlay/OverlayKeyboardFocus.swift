import AppKit

/// Which overlay takes the keyboard back when another app activates under a
/// capture (see `AppDelegate.otherAppDidActivate`).
enum OverlayKeyboardFocus {

    struct Candidate {
        /// On screen with its capture. Displays are captured one at a time,
        /// so an overlay whose capture hasn't landed is still ordered out and
        /// must not be brought up empty over the live desktop.
        let isPresented: Bool
        let hasSelection: Bool
        let screenFrame: NSRect
    }

    /// The index of the overlay to make key: of those showing their capture,
    /// the one holding a selection, else the one under the pointer, else the
    /// first, so Esc reaches a capture even with the pointer on a display
    /// whose capture is still on its way.
    static func target(among candidates: [Candidate], pointer: NSPoint) -> Int? {
        let presented = candidates.indices.filter { candidates[$0].isPresented }
        return presented.first { candidates[$0].hasSelection }
            ?? presented.first { candidates[$0].screenFrame.contains(pointer) }
            ?? presented.first
    }
}
