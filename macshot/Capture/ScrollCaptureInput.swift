import CoreGraphics
import Darwin

/// The events Auto Scroll sends.
///
/// They are posted at the session tap, not the HID tap. Mouse utilities such as
/// Mac Mouse Fix and LinearMouse rewrite wheel events at the HID tap and would
/// apply the user's "reverse direction" setting to these too, scrolling the page
/// up instead of down, or left instead of right (#186).
nonisolated enum ScrollCaptureInput {

    /// Scrolls the window at `point` by a positive `amount` down or right, or
    /// back by a negative one.
    ///
    /// The window server takes the pointer to `point` with the event, so it is
    /// sent back right behind it. Resting on the page it would hover whatever
    /// scrolls under it, and a link's preview card (Wikipedia) or a menu would
    /// cover the rows being captured.
    static func scroll(_ amount: Int, _ unit: AutoScrollPlan.Unit, _ axis: ScrollAxis, at point: CGPoint) {
        let pointer = CGEvent(source: nil)?.location
        // Wheel 1 is vertical and wheel 2 horizontal; negative deltas go on.
        let sideways = axis == .horizontal, delta = Int32(clamping: -amount)
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: unit == .points ? .pixel : .line,
                                  wheelCount: sideways ? 2 : 1, wheel1: sideways ? 0 : delta,
                                  wheel2: sideways ? delta : 0, wheel3: 0) else { return }
        event.location = point
        event.post(tap: .cgSessionEventTap)
        if let pointer, pointer != point { reportPointer(at: pointer) }
    }

    static func movePointer(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        reportPointer(at: point)
    }

    /// Tells the windows where the pointer is. The scroll capture's own tap
    /// keeps the user's movements from them (`isOwn`), but not this one.
    private static func reportPointer(at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cgSessionEventTap)
    }

    /// Whether macshot sent an event itself.
    static func isOwn(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
    }

    /// Where Auto Scroll's events land: in the upper part of the captured area,
    /// away from where new rows come in.
    static func scrollPoint(in area: CGRect) -> CGPoint {
        CGPoint(x: area.midX, y: area.minY + area.height * 0.35)
    }

    /// Where the pointer goes before Auto Scroll starts; nil to leave it.
    ///
    /// Over the captured window it would hover what scrolls under it, so it goes
    /// onto the HUD, beside the buttons. Anywhere else it stays.
    /// - Parameter window: the captured window; the area stands in for it when it isn't known.
    static func restingPlace(for pointer: CGPoint, area: CGRect, window: CGRect?, hud: CGRect?) -> CGPoint? {
        guard (window ?? area).contains(pointer), let hud, !hud.contains(pointer) else { return nil }
        return CGPoint(x: hud.minX + min(40, hud.width / 4), y: hud.midY)
    }
}
