import AppKit

/// Says when the pointer is over a view, whatever kind of view it is and
/// whichever app is active. It stands in for tooltips on windows that no
/// recording shows: a tooltip is a window of its own, which one would.
final class HoverObserver: NSObject {
    private let onChange: (Bool) -> Void

    init(view: NSView, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { onChange(true) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { onChange(false) }
}
