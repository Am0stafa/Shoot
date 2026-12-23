import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid
import Speech

/// Everything macshot needs the user's permission for, in the order Settings
/// lists it. macshot asks for nothing else.
nonisolated enum AppPermission: String, CaseIterable, Sendable {
    case screenRecording, accessibility, inputMonitoring, microphone, camera, speechRecognition

    enum State: String, CaseIterable, Sendable {
        case granted
        /// macOS hasn't asked yet, so it still can.
        case notAsked
        /// Only the user can turn it on, in System Settings.
        case off
        /// Something other than the user decides: a profile, or Screen Time.
        case restricted
        /// macOS refused a capture since macshot started. Turned on again, the
        /// permission works after a restart, so what it says now can't be
        /// trusted (`ScreenRecordingPermission`).
        case refused
    }

    /// What the permission's button in Settings does.
    enum Action: Equatable, Sendable {
        /// macOS asks, in a window of its own.
        case ask
        /// Asking puts macshot in System Settings' list, where the user has to
        /// turn it on.
        case askAndOpenSettings
        /// The window from the first launch. It asks at most once per process
        /// and says when a restart is needed.
        case showGuide
        case openSettings
    }

    func action(for state: State) -> Action {
        switch (self, state) {
        case (_, .granted), (_, .restricted): return .openSettings
        case (.screenRecording, _): return .showGuide
        case (.accessibility, _): return .askAndOpenSettings
        case (_, .notAsked): return .ask
        case (_, .off), (_, .refused): return .openSettings
        }
    }

    /// Its list in System Settings › Privacy & Security.
    var settingsURL: URL {
        let pane: String
        switch self {
        case .screenRecording: pane = "Privacy_ScreenCapture"
        case .accessibility: pane = "Privacy_Accessibility"
        case .inputMonitoring: pane = "Privacy_ListenEvent"
        case .microphone: pane = "Privacy_Microphone"
        case .camera: pane = "Privacy_Camera"
        case .speechRecognition: pane = "Privacy_SpeechRecognition"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    // MARK: - States, from what macOS answers

    /// - Parameters:
    ///   - worked: A capture went through since macshot started. That proves
    ///     the grant even while `preflight` still says no.
    static func screenRecording(refused: Bool, worked: Bool, preflight: Bool) -> State {
        if refused { return .refused }
        return worked || preflight ? .granted : .off
    }

    /// Accessibility allows listening too, without an entry of its own.
    static func inputMonitoring(preflight: Bool, access: IOHIDAccessType) -> State {
        if preflight || access == kIOHIDAccessTypeGranted { return .granted }
        return access == kIOHIDAccessTypeUnknown ? .notAsked : .off
    }

    static func device(_ status: AVAuthorizationStatus) -> State {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        case .restricted: return .restricted
        case .denied: return .off
        @unknown default: return .off
        }
    }

    static func speech(_ status: SFSpeechRecognizerAuthorizationStatus) -> State {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        case .restricted: return .restricted
        case .denied: return .off
        @unknown default: return .off
        }
    }
}

// MARK: - Asking macOS

@MainActor
extension AppPermission {
    /// What macOS says right now. Reading it never asks the user anything.
    var currentState: State {
        switch self {
        case .screenRecording:
            let permission = ScreenRecordingPermission.shared
            return Self.screenRecording(refused: permission.wasDenied, worked: permission.captureWorked,
                                        preflight: CGPreflightScreenCaptureAccess())
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .off
        case .inputMonitoring:
            return Self.inputMonitoring(preflight: KeystrokeOverlay.hasInputMonitoringPermission,
                                        access: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
        case .microphone: return Self.device(AVCaptureDevice.authorizationStatus(for: .audio))
        case .camera: return Self.device(AVCaptureDevice.authorizationStatus(for: .video))
        case .speechRecognition: return Self.speech(SFSpeechRecognizer.authorizationStatus())
        }
    }

    static func currentStates() -> [AppPermission: State] {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.currentState) })
    }

    /// Lets macOS ask. It shows its question only where it still has one, and
    /// lists macshot in System Settings from then on.
    func ask() {
        switch self {
        case .screenRecording: break  // Its guide asks, once per process.
        case .accessibility:
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        case .inputMonitoring: KeystrokeOverlay.requestInputMonitoringPermission()
        case .microphone: AVCaptureDevice.requestAccess(for: .audio) { @Sendable _ in }
        case .camera: AVCaptureDevice.requestAccess(for: .video) { @Sendable _ in }
        case .speechRecognition: SFSpeechRecognizer.requestAuthorization { @Sendable _ in }
        }
    }

    func openSettings() {
        NSWorkspace.shared.open(settingsURL)
    }
}
