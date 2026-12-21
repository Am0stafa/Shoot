import AppKit

/// Which overlay, if any, takes the keyboard back when another app activates
/// during a capture (see `AppDelegate.otherAppDidActivate`), and what inside
/// it gets the keys.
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
    ///
    /// nil when the pointer is on one of `displays`, the frames of every
    /// connected display, that has no overlay (`OverlayDisplayScope`). That
    /// display stays usable during the capture, so the app activated there
    /// keeps the keyboard, whether or not an overlay holds a selection.
    static func target(among candidates: [Candidate], displays: [NSRect], pointer: NSPoint) -> Int? {
        // Not NSRect.contains: with the pointer pushed against a display's top
        // edge, where the menu bar is, its y is the frame's maxY.
        func isUnderPointer(_ frame: NSRect) -> Bool { NSMouseInRect(pointer, frame, false) }
        if displays.contains(where: isUnderPointer),
           !candidates.contains(where: { isUnderPointer($0.screenFrame) }) {
            return nil
        }
        let presented = candidates.indices.filter { candidates[$0].isPresented }
        return presented.first { candidates[$0].hasSelection }
            ?? presented.first { candidates[$0].screenFrame.contains(pointer) }
            ?? presented.first
    }

    /// Whether the overlay view must be made first responder when its window
    /// takes the keyboard back. Not while something inside the overlay has
    /// it (a text annotation being typed, a size field being edited): the
    /// window hands the keys back to it with key status, and taking them
    /// would leave the text box open but deaf to typing.
    static func needsFirstResponder(_ responder: NSResponder?, overlayView: NSView) -> Bool {
        guard let view = responder as? NSView else { return true }
        return !view.isDescendant(of: overlayView)
    }

    /// Makes `overlayView` first responder unless something inside it already is.
    static func restoreFirstResponder(in window: NSWindow, overlayView: NSView) {
        guard needsFirstResponder(window.firstResponder, overlayView: overlayView) else { return }
        window.makeFirstResponder(overlayView)
    }
}

/// Where Capture Last Area puts the saved selection. Displays are captured
/// one at a time, the one under the pointer first, so the saved display may
/// not show its capture yet: an overlay brought up on it then would be in
/// its capture, macshot's own dimmed overlay instead of the screen. The
/// selection waits for that display's capture.
enum LastSelectionRestore: Equatable {
    /// Into the overlay at this index, which shows its capture.
    case restore(Int)
    /// The saved display's capture hasn't landed yet.
    case wait
    /// No overlay is on the saved display (or nothing was saved).
    case drop

    init(savedScreenFrame: NSRect, screenFrames: [NSRect], presented: [Bool]) {
        guard let index = screenFrames.firstIndex(of: savedScreenFrame) else {
            self = .drop
            return
        }
        self = presented.indices.contains(index) && presented[index] ? .restore(index) : .wait
    }
}
