import AppKit

/// Something the user asked for that a missing permission stops, and the alert
/// that says so. "Open Settings" is its first button.
enum MissingPermission: CaseIterable {
    case scrollCapture, autoScroll, elementSnapping, inputOverlays, microphone, webcam

    var permission: AppPermission {
        switch self {
        case .scrollCapture, .autoScroll, .elementSnapping: return .accessibility
        case .inputOverlays: return .inputMonitoring
        case .microphone: return .microphone
        case .webcam: return .camera
        }
    }

    var title: String {
        switch self {
        case .scrollCapture, .autoScroll, .elementSnapping: return L("Accessibility Access Required")
        case .inputOverlays: return L("Input Monitoring Required")
        case .microphone: return L("Microphone Access Required")
        case .webcam: return L("Camera Access Required")
        }
    }

    var explanation: String {
        switch self {
        case .scrollCapture:
            return L("macshot needs Accessibility permission for scroll capture. Please grant access in System Settings, then try again.")
        case .autoScroll:
            return L("macshot needs Accessibility permission to auto-scroll other apps. Please grant access in System Settings, then try again.")
        case .elementSnapping:
            return L("macshot needs Accessibility permission to snap to individual interface elements. Please grant access in System Settings, then try again.")
        case .inputOverlays:
            return L("macshot needs Input Monitoring permission to highlight mouse clicks or show keystrokes during recording. Please grant access in System Settings, then try again.")
        case .microphone:
            return L("macshot needs microphone permission to record voice audio. Open System Settings to grant access.")
        case .webcam:
            return L("macshot needs camera permission for the webcam overlay. Open System Settings to grant access.")
        }
    }

    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = [explanation, permission.whereInSettings].compactMap { $0 }.joined(separator: "\n\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("Open Settings"))
        alert.addButton(withTitle: L("Cancel"))
        return alert
    }

    /// Asks macOS first, which also lists macshot in System Settings, then
    /// explains. Nothing may cover the alert: end the capture before.
    func explain() {
        permission.ask()
        if alert().runModal() == .alertFirstButtonReturn { permission.openSettings() }
    }
}
