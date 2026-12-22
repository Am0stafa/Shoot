import AppKit
import ObjectiveC

/// What a window of macshot's own is to a recording. It is said once, where
/// the window is made (`NSWindow.takeRole`), and holds for every take.
///
/// The overlays of a take don't say it: whether the camera, clicks and
/// keystrokes are part of the picture depends on the take
/// (`RecordingConfiguration.excludedWindows`, `keptWindows`).
enum TakeWindowRole {
    /// Recorded like a window of any other app.
    case ordinary
    /// Never recorded: the controls of a take, and what only the presenter
    /// is meant to see.
    case never
    /// A floating preview or a pin: recorded only if the user wants that.
    case previewOrPin

    func isLeftOut(hidesPreviewsAndPins: Bool) -> Bool {
        switch self {
        case .ordinary: return false
        case .never: return true
        case .previewOrPin: return hidesPreviewsAndPins
        }
    }

    /// The windows on screen that a take has to leave out.
    static func leftOutWindows(among windows: [NSWindow], hidesPreviewsAndPins: Bool) -> Set<CGWindowID> {
        Set(windows.filter {
            $0.isVisible && $0.windowNumber > 0 && $0.takeRole.isLeftOut(hidesPreviewsAndPins: hidesPreviewsAndPins)
        }.map { CGWindowID($0.windowNumber) })
    }
}

extension NSWindow {
    private static var takeRoleKey: UInt8 = 0

    /// A popover or another child window is what its parent is, unless it has
    /// a role of its own.
    var takeRole: TakeWindowRole {
        get { objc_getAssociatedObject(self, &Self.takeRoleKey) as? TakeWindowRole ?? parent?.takeRole ?? .ordinary }
        set { objc_setAssociatedObject(self, &Self.takeRoleKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

/// Puts windows on screen that a running take may have to leave out. Its
/// filter can only name windows that exist, so one that opens during a take
/// comes up invisible, and is shown once no frame can have it in it. If that
/// can't be done, it comes up when the take is over.
final class LeftOutWindowPresenter {
    /// Weak: a pin that is closed while it waits is gone.
    private let waiting = NSHashTable<NSWindow>.weakObjects()

    /// - Parameter leaveOut: Asks the running take, if there is one, to leave
    ///   out a window (`RecordingEngine.leaveOut`).
    func show(_ window: NSWindow, leavingOut leaveOut: ((Set<CGWindowID>) async -> Bool)?) {
        forget(window)
        guard let leaveOut else {
            window.orderFrontRegardless()
            return
        }
        // Invisible already when it is asked for twice.
        let alpha = window.alphaValue > 0 ? window.alphaValue : 1
        window.alphaValue = 0
        window.orderFrontRegardless()
        Task {
            let isLeftOut = await leaveOut([CGWindowID(window.windowNumber)])
            // It can have been closed in the meantime.
            if !isLeftOut, window.isVisible {
                window.orderOut(nil)
                waiting.add(window)
            }
            window.alphaValue = alpha
        }
    }

    /// The window was closed for good: it doesn't come up after the take.
    func forget(_ window: NSWindow) {
        waiting.remove(window)
    }

    func takeEnded() {
        let windows = waiting.allObjects
        waiting.removeAllObjects()
        windows.forEach { $0.orderFrontRegardless() }
    }
}
