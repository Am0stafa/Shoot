import AppKit

/// Tells a modifier key tapped on its own from one held for something else: a
/// drag (⌥ resizes from the center), a chord, an accented letter. A tap counts
/// when the key comes up, soon and with nothing in between.
nonisolated struct ModifierTap {

    /// Held any longer, the key was meant for something that didn't happen.
    static let longest: TimeInterval = 0.4

    private static let keys: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    private var held: NSEvent.ModifierFlags
    private var pressed: (key: NSEvent.ModifierFlags, time: TimeInterval)?

    /// `held`: what is down already, as the keys of a capture's own hotkey are.
    init(held: NSEvent.ModifierFlags = []) {
        self.held = held.intersection(Self.keys)
    }

    /// Takes every modifier change in order. Returns the key that was tapped,
    /// if this change is it coming up again. `duringDrag` says the modifiers
    /// change a drag right now.
    mutating func change(to flags: NSEvent.ModifierFlags, at time: TimeInterval,
                         duringDrag: Bool = false) -> NSEvent.ModifierFlags? {
        let now = flags.intersection(Self.keys)
        let before = held
        let press = pressed
        held = now
        pressed = nil
        guard !duringDrag else { return nil }
        if before.isEmpty, now.rawValue.nonzeroBitCount == 1 {
            pressed = (now, time)
        } else if now.isEmpty, let press, time - press.time <= Self.longest {
            return press.key
        }
        // Anything else is a second key: another modifier, the other ⌥ (the
        // same flags again), Caps Lock or fn (none of `keys`).
        return nil
    }

    /// Another key, a mouse button or the scroll wheel was used.
    mutating func interrupt() {
        pressed = nil
    }
}
