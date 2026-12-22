import Cocoa

/// A capture nobody selects anything for (Capture Active Window, Capture Full
/// Screen Instantly). Its overlay is never shown; its output is Quick Capture's.
enum InstantCapture: Equatable {
    /// The window in front, on its own. `openedByLink`: a macshot:// link
    /// asked for it, and opening one makes macshot the active app.
    case activeWindow(openedByLink: Bool)
    /// The display under the pointer.
    case fullScreen

    enum Outcome<Picture> {
        case captured(Picture)
        case failed
        /// Screen Recording isn't granted (`ScreenRecordingPermission`).
        case permissionDenied
    }

    /// Longest wait for the picture. While replayd is stuck ScreenCaptureKit
    /// never answers, and with nothing on screen to cancel, every later
    /// capture would be refused until macshot is relaunched.
    static let deadline: TimeInterval = 5

    /// A whole display.
    static func picture(of screen: NSScreen) async -> Outcome<CGImage> {
        await answeredInTime { await capture(screen) }
    }

    /// One window on its own, with its sheets, popovers and menus on it.
    static func picture(of target: FrontmostWindowTarget) async -> Outcome<SnappedWindowCompositor.Window> {
        await answeredInTime { await capture(target) }
    }

    private static func answeredInTime<Picture>(
        _ picture: @escaping @MainActor () async -> Outcome<Picture>
    ) async -> Outcome<Picture> {
        var outcome = Outcome<Picture>.failed
        let inTime = await RecordingEngine.waitAtMost(deadline) { outcome = await picture() }
        return inTime ? outcome : .failed
    }

    private static func capture(_ screen: NSScreen) async -> Outcome<CGImage> {
        // Read first: the pointer may have moved on by the time it is needed.
        let context = ScreenCaptureManager.makeImmediateCaptureContext().limited(to: screen)
        if #available(macOS 14.0, *),
           let batch = await ScreenCaptureManager.captureAllScreensImmediatelySCK(only: [screen]) {
            // Without the grant the fallback returns only the wallpaper.
            if batch.permissionDenied { return .permissionDenied }
            if let image = batch.captures.first?.image { return .captured(image) }
        }
        guard let image = ScreenCaptureManager.captureAllScreensImmediately(context: context).first?.image
        else { return .failed }
        return .captured(image)
    }

    private static func capture(_ target: FrontmostWindowTarget) async -> Outcome<SnappedWindowCompositor.Window> {
        // With sheets, popovers or menus on it, the window comes from the screen,
        // like in the overlay, and first, while they are up. Without any its own
        // capture is the whole picture: a display takes much longer to capture.
        var frozen: FrozenWindow?
        var frozenScreen: CGImage?
        if target.hasAttachedWindows {
            let windows = FrozenWindow.windowsOnScreen()
            switch await capture(target.screen) {
            case .captured(let image): frozenScreen = image
            case .permissionDenied: return .permissionDenied
            case .failed: break
            }
            frozen = FrozenWindow(target.windowID, in: FrozenWindow.windowsOnScreen(since: windows))
        }

        switch await ScreenCaptureManager.captureWindow(
            windowID: target.windowID, scale: target.screen.backingScaleFactor,
            includeShadow: ScreenCaptureManager.windowCaptureIncludesShadow) {
        case .failed: return .failed
        case .permissionDenied: return .permissionDenied
        case .captured(let window):
            let frame = target.screen.frame
            let overlay = SnappedWindowCompositor.Overlay(
                origin: frame.origin, primaryHeight: NSScreen.screens.first?.frame.height ?? frame.height,
                bounds: NSRect(origin: .zero, size: frame.size), selection: .zero, frozenScreen: frozenScreen)
            return .captured(await Task.detached(priority: .userInitiated) { [frozen] in
                SnappedWindowCompositor.window(from: window, as: frozen, in: overlay)
            }.value)
        }
    }
}
