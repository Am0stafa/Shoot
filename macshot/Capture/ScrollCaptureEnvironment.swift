import Cocoa

/// What a scroll capture sees and does outside macshot. What to do is decided in
/// `ScrollCaptureController`, so tests run whole captures on a page of their own.
///
/// Points are screen points from the top left of the main display, as window
/// lists, grabs and events have them.
@MainActor
struct ScrollCaptureEnvironment {
    /// The captured area as it looks now, without macshot's windows.
    var grab: () -> CGImage?
    /// The windows on screen, front to back.
    var windows: () -> [ScrollWindow]
    var pointer: () -> CGPoint
    var movePointer: (CGPoint) -> Void
    /// Scrolls what is at a point; positive amounts go on, down or to the right.
    var scroll: (_ amount: Int, _ unit: AutoScrollPlan.Unit, _ axis: ScrollAxis, _ point: CGPoint) -> Void
    /// Reports how far something was scrolled, by whom and in which app ever,
    /// until the returned closure is called.
    var watchScrolling: (@escaping (_ deltaX: CGFloat, _ deltaY: CGFloat) -> Void) -> () -> Void
    /// Whether an app is the active one.
    var isActive: (pid_t) -> Bool
    var activate: (pid_t) -> Void
    var access: () -> ScrollCaptureAccess
    var requestAccess: () -> Void
    /// Seconds that never go back.
    var now: () -> TimeInterval
    var sleep: (TimeInterval) async -> Void
    /// Calls back every so many seconds until the returned closure is called.
    var every: (TimeInterval, @escaping () -> Void) -> () -> Void
}

extension ScrollCaptureEnvironment {

    /// - Parameters:
    ///   - area: the captured area.
    ///   - anchor: macshot's overlay over it. Frames show what is behind that
    ///     window, so neither it nor the HUD above it is ever in one. It has to
    ///     be the overlay of the captured display: the others are behind other windows (#112).
    static func live(area: CGRect, anchor: CGWindowID) -> ScrollCaptureEnvironment {
        ScrollCaptureEnvironment(
            grab: {
                CGWindowListCreateImage(area, anchor == kCGNullWindowID ? .optionOnScreenOnly : .optionOnScreenBelowWindow,
                                        anchor, .boundsIgnoreFraming)
            },
            windows: ScrollWindow.onScreen,
            pointer: { CGEvent(source: nil)?.location ?? .zero },
            movePointer: ScrollCaptureInput.movePointer,
            scroll: ScrollCaptureInput.scroll,
            watchScrolling: { report in
                let monitors = [
                    NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { report($0.scrollingDeltaX, $0.scrollingDeltaY) },
                    NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { report($0.scrollingDeltaX, $0.scrollingDeltaY); return $0 },
                ]
                return { monitors.forEach { if let monitor = $0 { NSEvent.removeMonitor(monitor) } } }
            },
            isActive: { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0 },
            // Without the option macOS 26 often leaves the other app in the background.
            activate: { NSRunningApplication(processIdentifier: $0)?.activate(options: .activateIgnoringOtherApps) },
            access: { ScrollCaptureAccess.current },
            requestAccess: { AppPermission.accessibility.ask() },
            now: { ProcessInfo.processInfo.systemUptime },
            sleep: { try? await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) },
            every: { interval, action in
                let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { action() } }
                RunLoop.main.add(timer, forMode: .common)
                return { timer.invalidate() }
            })
    }
}
