import Cocoa

/// What starts a take once its countdown is over, built once when the take
/// is requested. The immediate and the delayed start use the same request,
/// so neither can lose a choice made in recording setup: the delayed start
/// used to drop "Hide recording controls" and restart the webcam preview.
struct TakeRequest {
    let rect: NSRect
    let screen: NSScreen
    let fpsOverride: Int?
    let onStopOverride: String?
    /// The live preview from recording setup, reused so the camera doesn't
    /// restart. Whoever abandons the take closes it.
    var existingWebcam: WebcamOverlay?
    let hideHUD: Bool
    /// Settled when the take is requested, and again when it starts over: the
    /// user answers for a microphone that isn't connected.
    var microphone: TakeMicrophone
    /// The take's countdown, 0 for none. A restart counts down again.
    var countdownSeconds = 0
}

/// Owns the one pending delay countdown and routes everything that can end
/// it: Escape, a click, a record hotkey, Stop Recording and Quit. AppDelegate
/// keeps the side effects (freezing the screen, starting or abandoning a
/// take, putting back what a capture hid) and hands them in, so how a
/// countdown starts, ends and holds off other captures is tested without a
/// display, a recording or the real Escape key.
///
/// Every countdown handed in ends in exactly one of its two closures, once,
/// and the coordinator forgets it before that closure runs.
@MainActor
final class CaptureCountdownCoordinator {

    private(set) var pending: CaptureCountdown?
    private let environment: CountdownEnvironment?

    /// `environment` defaults to the real timer and Escape key.
    init(environment: CountdownEnvironment? = nil) {
        self.environment = environment
    }

    var pendingKind: CaptureCountdown.Kind? { pending?.kind }

    /// Whether a new capture may start. `capturing` is an accepted capture
    /// that isn't over yet (its overlay, or the screenshot countdown before
    /// it), `takeRunning` a recording. A pending countdown owns the next
    /// screenshot or take, so nothing else starts until it ends.
    func allowsNewCapture(capturing: Bool, takeRunning: Bool) -> Bool {
        !capturing && !takeRunning && pending == nil
    }

    /// Capture Delay, before the screen freezes. `capture` runs when it is
    /// over, `restore` when it is called off, or at once when there is no
    /// display to count down on (every display asleep, or headless).
    func startScreenshotCountdown(seconds: Int, display: CountdownDisplay?,
                                  capture: @escaping () -> Void, restore: @escaping () -> Void) {
        guard let display else {
            restore()
            return
        }
        start(.screenshot, seconds: seconds, display: display, onComplete: capture, onCancel: restore)
    }

    /// The take's one countdown. `begin` or `abandon` gets the request back
    /// unchanged.
    func startTakeCountdown(_ take: TakeRequest, seconds: Int, display: CountdownDisplay,
                            begin: @escaping (TakeRequest) -> Void, abandon: @escaping (TakeRequest) -> Void) {
        start(.recording, seconds: seconds, display: display,
              onComplete: { begin(take) }, onCancel: { abandon(take) })
    }

    /// A record hotkey (Record Area, Record GIF, Record Screen). They toggle:
    /// during a take they stop it, during its countdown they call it off.
    /// Returns false when the press should set up a new take.
    func recordHotkeyPressed(takeRunning: Bool, stopTake: () -> Void) -> Bool {
        switch RecordHotkeyAction(takeRunning: takeRunning, pendingCountdown: pendingKind) {
        case .stopTake:
            stopTake()
            return true
        case .cancelCountdown:
            pending?.cancel()
            return true
        case .setUpTake:
            return false
        }
    }

    /// Stop Recording before the take has started (macshot://stop-recording,
    /// the stop item): calls off the take's countdown. A screenshot countdown
    /// is not a take and is left alone.
    func stopRequestedBeforeTake() {
        guard let pending, pending.kind == .recording else { return }
        pending.cancel()
    }

    /// Quit: no countdown may start a capture or a take while Quit waits for
    /// background work, or after it.
    func cancelForQuit() {
        pending?.cancel()
    }

    private func start(_ kind: CaptureCountdown.Kind, seconds: Int, display: CountdownDisplay,
                       onComplete: @escaping () -> Void, onCancel: @escaping () -> Void) {
        // Never two countdowns, and never a dropped one: callers check
        // `allowsNewCapture` first, and a request that slips past it is
        // called off at once instead of replacing the pending countdown.
        guard pending == nil else {
            display.close()
            onCancel()
            return
        }
        let countdown = CaptureCountdown(
            kind: kind, seconds: seconds, display: display, environment: environment,
            onComplete: { [weak self] in
                self?.pending = nil
                onComplete()
            },
            onCancel: { [weak self] in
                self?.pending = nil
                onCancel()
            })
        pending = countdown
        countdown.start()
    }
}
