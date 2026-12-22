import ApplicationServices
import CoreGraphics

/// How far macOS lets macshot scroll other apps.
///
/// Capturing what the user scrolls needs Screen Recording and nothing else.
/// Auto Scroll sends events to another app, and that needs the permission to
/// control other apps.
nonisolated enum ScrollCaptureAccess: Equatable {
    /// Events reach other apps.
    case allowed
    /// macshot has some access, but events may not get through (macOS 27.3 can
    /// give it for chosen apps only). Auto Scroll tries, and names the
    /// permission if the page never moves.
    case partial
    case missing

    init(canPostEvents: Bool, isTrusted: Bool) {
        self = canPostEvents ? .allowed : isTrusted ? .partial : .missing
    }

    static var current: ScrollCaptureAccess {
        ScrollCaptureAccess(canPostEvents: CGPreflightPostEventAccess(), isTrusted: AXIsProcessTrusted())
    }

    /// Has macOS ask for the permission. It shows an alert of its own the first
    /// time and lists macshot in System Settings.
    static func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}
