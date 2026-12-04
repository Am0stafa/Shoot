import Foundation

/// Keeps the Mac awake for a take. While recording the display stays on too:
/// a dimmed, sleeping or locked display stops ScreenCaptureKit's frames, and
/// the video freezes while the narration goes on. While paused only idle
/// system sleep is held off, so an unattended paused take still lets the
/// display sleep and the screen lock.
final class RecordingPowerActivity {
    /// `.userInitiated` already includes `.idleSystemSleepDisabled`.
    static let recordingOptions: ProcessInfo.ActivityOptions = [.userInitiated, .idleDisplaySleepDisabled]
    static let pausedOptions: ProcessInfo.ActivityOptions = .userInitiated

    private var token: NSObjectProtocol?
    /// Options of the activity held now; nil when none is.
    private(set) var options: ProcessInfo.ActivityOptions?

    /// Holds the recording activity.
    func begin() {
        hold(Self.recordingOptions)
    }

    /// Switches a held activity to match the take's pause state.
    func setPaused(_ paused: Bool) {
        guard token != nil else { return }
        hold(paused ? Self.pausedOptions : Self.recordingOptions)
    }

    func end() {
        if let token { ProcessInfo.processInfo.endActivity(token) }
        token = nil
        options = nil
    }

    /// Begins the new activity before ending the old one, so sleep is never
    /// allowed in between.
    private func hold(_ options: ProcessInfo.ActivityOptions) {
        guard options != self.options else { return }
        let previous = token
        token = ProcessInfo.processInfo.beginActivity(options: options, reason: "Screen recording")
        self.options = options
        if let previous { ProcessInfo.processInfo.endActivity(previous) }
    }
}
