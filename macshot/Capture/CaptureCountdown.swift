import Carbon
import Cocoa

/// Something a countdown starts and must stop when it ends: the one-second
/// tick, the Escape listener.
@MainActor
protocol CountdownResource: AnyObject {
    func stop()
}

/// Escape for a countdown.
@MainActor
protocol CountdownEscapeListener: CountdownResource {
    /// Whether Escape reaches the countdown while another app is active.
    /// False when macOS refused the binding (or hotkeys are parked while
    /// Settings records a shortcut): only a local monitor is left then,
    /// which hears Escape only while macshot itself is active.
    var hearsEscapeFromAnyApp: Bool { get }
}

/// What the countdown says about calling it off. It only offers what works
/// from the app being captured, which stays active.
enum CountdownHint: Equatable {
    case pressEscape
    case click
    case none

    init(kind: CaptureCountdown.Kind, escapeFromAnyApp: Bool) {
        if escapeFromAnyApp {
            self = .pressEscape
        } else {
            // A take's countdown also takes a click; a screenshot countdown
            // lets the pointer through to the hover being set up.
            self = kind == .recording ? .click : .none
        }
    }

    var text: String? {
        switch self {
        case .pressEscape: return L("Press Esc to cancel")
        case .click: return L("Click to cancel")
        case .none: return nil
        }
    }
}

/// The countdown on screen.
@MainActor
protocol CountdownDisplay: AnyObject {
    /// Set while a click on the display calls the countdown off. Nil lets
    /// clicks (and hovering) through to the app underneath.
    var onClick: (() -> Void)? { get set }
    func show(remaining: Int, hint: CountdownHint)
    func update(remaining: Int)
    func close()
}

/// How a countdown ticks and hears Escape. Tests drive both by hand.
@MainActor
protocol CountdownEnvironment {
    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) -> CountdownResource
    func listenForEscape(_ handler: @escaping () -> Void) -> CountdownEscapeListener
}

/// One delay countdown: the screenshot delay before the screen freezes, or
/// the single countdown right before a take. `CaptureCountdownCoordinator`
/// owns at most one, and no capture can start while it exists.
///
/// The display never activates macshot, so the app being captured keeps its
/// hover states, open menus and active window chrome. Escape calls the
/// countdown off from any app, and a click on a recording countdown does too;
/// the hint names only what works (`CountdownHint`).
/// Every exit (completion, Escape, a click, `cancel()`) stops the tick and
/// the Escape listener, closes the display and calls exactly one of the two
/// closures, once. An owner must end a countdown it started, never drop it:
/// a dropped one would keep its Escape binding.
@MainActor
final class CaptureCountdown {

    enum Kind: Equatable {
        /// Capture Delay, before the screen freezes.
        case screenshot
        /// Right before a take starts.
        case recording
    }

    enum State: Equatable {
        case pending
        case counting(remaining: Int)
        case completed
        case cancelled
    }

    let kind: Kind
    private(set) var state: State = .pending
    private let seconds: Int
    private let display: CountdownDisplay?
    private let environment: CountdownEnvironment
    private var ticker: CountdownResource?
    private var escapeListener: CountdownResource?
    private var onComplete: (() -> Void)?
    private var onCancel: (() -> Void)?

    var isFinished: Bool { state == .completed || state == .cancelled }

    /// `environment` defaults to the real timer and Escape key.
    init(kind: Kind, seconds: Int, display: CountdownDisplay?,
         environment: CountdownEnvironment? = nil,
         onComplete: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.kind = kind
        self.seconds = seconds
        self.display = display
        self.environment = environment ?? LiveCountdownEnvironment()
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    func start() {
        guard state == .pending else { return }
        guard seconds > 0 else {
            finish(.completed)
            return
        }
        state = .counting(remaining: seconds)
        let escape = environment.listenForEscape { [weak self] in self?.cancel() }
        escapeListener = escape
        // A screenshot countdown lets the pointer through: the user may be
        // setting up a hover under it.
        if kind == .recording {
            display?.onClick = { [weak self] in self?.cancel() }
        }
        display?.show(remaining: seconds,
                      hint: CountdownHint(kind: kind, escapeFromAnyApp: escape.hearsEscapeFromAnyApp))
        ticker = environment.startTicking(every: 1) { [weak self] in self?.tick() }
    }

    /// Calls the countdown off. Only the first way out counts, so this is
    /// safe from any path, including after completion.
    func cancel() {
        guard !isFinished else { return }
        finish(.cancelled)
    }

    private func tick() {
        guard case .counting(let remaining) = state else { return }
        let left = remaining - 1
        guard left > 0 else {
            finish(.completed)
            return
        }
        state = .counting(remaining: left)
        display?.update(remaining: left)
    }

    private func finish(_ outcome: State) {
        ticker?.stop()
        ticker = nil
        escapeListener?.stop()
        escapeListener = nil
        display?.onClick = nil
        display?.close()
        state = outcome
        let callback = outcome == .completed ? onComplete : onCancel
        onComplete = nil
        onCancel = nil
        callback?()
    }
}

/// When the delays apply. A screenshot waits before the screen freezes; a
/// take counts down once, right before it starts. Recording entry points
/// never count down before the freeze as well, which used to give Record
/// Area and Record Screen two countdowns.
enum CountdownPlan {
    /// Capture Delay before the freeze: screenshots only.
    static func secondsBeforeFreeze(configured: Int, startsRecording: Bool) -> Int {
        startsRecording ? 0 : max(0, configured)
    }

    /// Record Screen with a delay goes straight from the whole-screen
    /// selection into the take's countdown, instead of waiting for a click
    /// on Record.
    static func recordScreenStartsByItself(configured: Int) -> Bool {
        configured > 0
    }

    /// The take's countdown: the recording popover's choice for this
    /// session, else Capture Delay.
    static func secondsBeforeTake(sessionOverride: Int?, configured: Int) -> Int {
        max(0, sessionOverride ?? configured)
    }
}

/// What a record hotkey (Record Area, Record GIF, Record Screen) does. They
/// toggle: pressed during a take they stop it, during its countdown they
/// call it off, otherwise they set up a new take.
enum RecordHotkeyAction: Equatable {
    case stopTake
    case cancelCountdown
    case setUpTake

    init(takeRunning: Bool, pendingCountdown: CaptureCountdown.Kind?) {
        if takeRunning {
            self = .stopTake
        } else if pendingCountdown == .recording {
            self = .cancelCountdown
        } else {
            self = .setUpTake
        }
    }
}

// MARK: - Production environment

struct LiveCountdownEnvironment: CountdownEnvironment {
    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) -> CountdownResource {
        RunLoopTicker(interval: interval, tick: tick)
    }

    func listenForEscape(_ handler: @escaping () -> Void) -> CountdownEscapeListener {
        EscapeKeyListener(handler: handler)
    }
}

/// A repeating timer in the common run-loop modes, so a countdown keeps
/// going while a menu tracks the mouse (#142). A timer whose ticker is gone
/// stops itself.
final class RunLoopTicker: CountdownResource {
    private var timer: Timer?
    private let tick: () -> Void

    init(interval: TimeInterval, tick: @escaping () -> Void) {
        self.tick = tick
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Escape for a countdown, whichever app is active: a transient Carbon
/// hotkey, which needs no activation and no Input Monitoring and keeps the
/// key from the app being captured, plus a local monitor for while macshot
/// is active. Without the hotkey (macOS refused it, or hotkeys are parked
/// while Settings records a shortcut) only the monitor is left, and
/// `hearsEscapeFromAnyApp` says so.
final class EscapeKeyListener: CountdownEscapeListener {
    private let manager: HotkeyManager
    private var hotkey: TransientHotkey?
    private var monitor: Any?

    init(manager: HotkeyManager = .shared, handler: @escaping () -> Void) {
        self.manager = manager
        hotkey = manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0, callback: handler)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == UInt16(kVK_Escape) else { return event }
            handler()
            return nil
        }
    }

    var hearsEscapeFromAnyApp: Bool {
        guard let hotkey else { return false }
        return manager.isArmed(hotkey)
    }

    func stop() {
        if let hotkey { manager.unregisterTransient(hotkey) }
        hotkey = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
