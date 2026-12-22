import AppKit
import os

/// Keeps what the user asked to hide out of one take, from its first filter to
/// its last. An app can launch, a window of macshot's can open and the
/// camera's file can fail in the middle of it. Each time the plan is made anew
/// from the same rules, so nothing that was left out can come back.
@MainActor
final class RecordingExclusions {
    nonisolated struct Timing {
        /// How long to wait before each look at what could be recorded. macOS
        /// lists an app once it has a window, a moment after its launch, and
        /// can refuse to answer now and then.
        var looks: [TimeInterval] = [0, 0.3, 0.7, 2, 5]
        /// How long frames are held back before the user has to help.
        var patience: TimeInterval = 3
        /// The longest macOS may take for an answer while a take runs.
        var answer: TimeInterval = 5
    }

    /// Called whenever what the take tells about its exclusions changes.
    var onChange: ((TakeExclusionState) -> Void)?
    /// A window of these apps is in the recorded area and can't be left out.
    /// It isn't recorded, but nothing else is either.
    var onBlocked: (([String]) -> Void)?

    /// Every frame and every system sound has to pass it.
    let gate: RecordingFrameGate
    /// The filter in place.
    private(set) var plan: RecordingContentFilterPlan?
    private(set) var state = TakeExclusionState()

    private let source: RecordingFilterSource
    private let options: CleanRecordingOptions
    private let neverRecorded: NeverRecordedApps
    private let runningProcesses: @MainActor () -> [NeverRecordedApps.Process]
    private let frontProcess: @MainActor () -> NeverRecordedApps.Process?
    private let hiddenWindows: () -> Set<CGWindowID>
    private let keptWindows: Set<CGWindowID>
    private let cameraWindow: CGWindowID?
    private let timing: Timing

    private var content = RecordingContent()
    /// The running processes of never-recorded apps.
    private var matches: [NeverRecordedApps.Match] = []
    /// Running apps that must be left out as a whole and that the filter in
    /// place doesn't name.
    private var unnamedProcesses: Set<pid_t> = []
    /// Running apps with something to hide. A filter names their process or
    /// their windows, and a relaunch changes both.
    private var concernedProcesses: Set<pid_t> = []
    private var blockingApps: [String] = []
    private var audibleApps: [String] = []
    /// All of them since the take began. The movie keeps what was heard.
    private(set) var appsEverAudible: Set<String> = []
    private var isHiddenAppInFront = false
    private var hiddenAppLeftFront = -TimeInterval.infinity
    private var showsNotifications = false
    private var withholdsWindow = false

    private var recordsSystemAudio = false
    private var hasCameraFailed = false
    private var isRunning = false
    private var hasEnded = false
    private var looksOnceRunning = false
    private var waitingForStart: [CheckedContinuation<Void, Never>] = []
    private var launches: NSKeyValueObservation?
    private var switches: NSKeyValueObservation?
    private var lastRefresh: Task<Void, Never>?
    private var looks: Task<Void, Never>?
    private var patience: Task<Void, Never>?

    private static let log = Logger(subsystem: "com.sw33tlie.macshot", category: "RecordingFilter")

    /// - Parameters:
    ///   - region: The recorded area in global Core Graphics coordinates.
    ///   - hiddenWindows: The windows of macshot's own that must stay out,
    ///     asked for whenever the filter is made.
    ///   - keptWindows: Overlays that are part of the picture.
    ///   - cameraWindow: The camera's bubble, when it stays out because the
    ///     camera records to a file of its own.
    init(source: RecordingFilterSource, options: CleanRecordingOptions, region: CGRect? = nil,
         hiddenWindows: @escaping () -> Set<CGWindowID> = { [] }, keptWindows: Set<CGWindowID> = [],
         cameraWindow: CGWindowID? = nil, neverRecorded: NeverRecordedApps? = nil,
         runningProcesses: @escaping @MainActor () -> [NeverRecordedApps.Process] = NeverRecordedApps.runningProcesses,
         frontProcess: @escaping @MainActor () -> NeverRecordedApps.Process? = NeverRecordedApps.frontProcess,
         windowList: @escaping () -> NSArray = RecordingFrameGate.windowsOnScreen, timing: Timing = Timing()) {
        self.source = source
        self.options = options
        self.neverRecorded = neverRecorded ?? NeverRecordedApps(bundleIDs: options.neverRecordedApps)
        self.runningProcesses = runningProcesses
        self.frontProcess = frontProcess
        self.hiddenWindows = hiddenWindows
        self.keptWindows = keptWindows
        self.cameraWindow = cameraWindow
        self.timing = timing
        gate = RecordingFrameGate(region: region, windowList: windowList)
        gate.onHold = { [weak self] in
            DispatchQueue.main.async { self?.framesAreHeldBack() }
        }
    }

    // MARK: - The take

    /// Makes the plan the take starts with.
    func start(recordsSystemAudio: Bool) async throws -> RecordingContentFilterPlan {
        self.recordsSystemAudio = recordsSystemAudio
        // From before the first look on: no launch may slip by.
        launches = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.runningAppsChanged() }
        }
        switches = NSWorkspace.shared.observe(\.frontmostApplication) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.frontAppChanged() }
        }
        try await loadFirstContent()
        let plan = RecordingContentFilterPlan(content: content, rules: rules())
        self.plan = plan
        report(plan)
        // Listed or not, banners stay out as long as the app that shows them
        // is known.
        let known = plan.excludedApps.map(\.bundleID) + runningProcesses().compactMap(\.bundleID)
        showsNotifications = options.hidesNotifications && !known.contains(RecordingExclusionRules.notificationCenter)
        followRunningApps()
        noteAudibleApps()
        looksOnceRunning = isMissingSomething
        return plan
    }

    /// The take's stream runs: from now on its filter can be replaced.
    func takeIsRunning() {
        guard !hasEnded else { return }
        isRunning = true
        letWaitersGo()
        // A microphone can take seconds to start, and much can change in them.
        if looksOnceRunning || RecordingContentFilterPlan(content: content, rules: rules()) != plan { lookForAWhile() }
    }

    /// The user went on with a paused take. Whatever still blocks it gets
    /// another chance.
    func takeResumed() {
        blockingApps = []
        publish()
        if !gate.blockingProcesses().isEmpty { framesAreHeldBack() }
    }

    func end() {
        hasEnded = true
        launches = nil
        switches = nil
        looks?.cancel()
        patience?.cancel()
        letWaitersGo()
    }

    /// The camera's own file failed: its bubble is part of the picture now.
    func cameraFailed() {
        hasCameraFailed = true
        lookForAWhile()
    }

    /// Waits until no frame can show those of these windows that have to stay
    /// out: the filter leaves them out, or the take is over. False when that
    /// can't be done.
    func leaveOut(_ windows: Set<CGWindowID>) async -> Bool {
        let windows = windows.intersection(hiddenWindows())
        guard !windows.isEmpty else { return true }
        if !isRunning, !hasEnded { await withCheckedContinuation { waitingForStart.append($0) } }
        for delay in timing.looks.prefix(3) where !areLeftOut(windows) {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            await refresh()
        }
        if isMissingSomething { lookForAWhile() }
        withholdsWindow = !areLeftOut(windows)
        publish()
        return !withholdsWindow
    }

    private func areLeftOut(_ windows: Set<CGWindowID>) -> Bool {
        guard !hasEnded, let plan else { return hasEnded }
        return windows.allSatisfy { plan.leavesOut(ownWindow: $0) }
    }

    // MARK: - What changes the filter

    /// Apps launched or quit.
    func runningAppsChanged() {
        guard !hasEnded, plan != nil else { return }
        let known = concernedProcesses
        followRunningApps()
        if !concernedProcesses.isSubset(of: known) { lookForAWhile() }
    }

    private func framesAreHeldBack() {
        guard !hasEnded else { return }
        lookForAWhile()
        patience?.cancel()
        patience = Task { [weak self, seconds = timing.patience] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.hasEnded else { return }
            let blocking = self.gate.blockingProcesses()
            // None for a banner: it leaves by itself.
            self.blockingApps = NeverRecordedApps.names(of: self.matches.filter { blocking.contains($0.pid) })
            guard !self.blockingApps.isEmpty else { return }
            self.publish()
            self.onBlocked?(self.blockingApps)
        }
    }

    /// Brings the filter in line with the rules, and again a little later:
    /// what is needed for that can take a moment to be listed.
    private func lookForAWhile() {
        guard isRunning else { looksOnceRunning = true; return }
        looks?.cancel()
        looks = Task { [weak self, delays = timing.looks] in
            for delay in delays {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
            if !Task.isCancelled { self?.noteAudibleApps() }
        }
    }

    private var isMissingSomething: Bool {
        !unnamedProcesses.isEmpty || (plan?.leavesOutMacshotForNow ?? false)
    }

    // MARK: - The filter

    /// One change at a time. Each is made from how things are when its turn
    /// comes.
    private func refresh() async {
        let task = Task { [weak self, previous = lastRefresh] in
            await previous?.value
            await self?.changeFilter()
        }
        lastRefresh = task
        await task.value
    }

    private func changeFilter() async {
        guard isRunning, !hasEnded else { return }
        if let everything = await answer({ try await self.source.loadContent(onScreenOnly: false) }) {
            content = everything
        } else if let onScreen = await answer({ try await self.source.loadContent(onScreenOnly: true) }) {
            // Added to what is known: whatever is hidden so far stays so,
            // also while it isn't on screen.
            content.add(onScreen)
        }
        guard !hasEnded else { return }
        let next = RecordingContentFilterPlan(content: content, rules: rules())
        if next != plan {
            guard await answer({ try await self.source.apply(next) }) != nil else { return }
            plan = next
            report(next)
        }
        followRunningApps()
    }

    /// Asks for everything first: only then are apps listed that aren't on
    /// screen. Without an answer, what is on screen has to do.
    private func loadFirstContent() async throws {
        var firstProblem: Error?
        for onScreenOnly in [false, false, true] {
            do {
                content = try await source.loadContent(onScreenOnly: onScreenOnly)
                return
            } catch {
                Self.reportNoAnswer(error)
                firstProblem = firstProblem ?? error
            }
        }
        if let firstProblem { throw firstProblem }
    }

    /// macOS's answer, or nil when there is none in time.
    private func answer<Answer>(_ ask: @escaping @MainActor () async throws -> Answer) async -> Answer? {
        var answer: Answer?
        _ = await RecordingEngine.waitAtMost(timing.answer) {
            do { answer = try await ask() } catch { Self.reportNoAnswer(error) }
        }
        return answer
    }

    private func rules() -> RecordingExclusionRules {
        var rules = RecordingExclusionRules(options: options, hiddenWindows: hiddenWindows(), keptWindows: keptWindows,
                                            neverRecordedProcesses: Set(neverRecorded.matches(in: runningProcesses()).map(\.pid)))
        if let cameraWindow {
            if hasCameraFailed { rules.keptWindows.insert(cameraWindow) } else { rules.hiddenWindows.insert(cameraWindow) }
        }
        rules.hiddenWindows.subtract(rules.keptWindows)
        return rules
    }

    // MARK: - Running apps

    private func followRunningApps() {
        let running = runningProcesses()
        let apps = running.map { RecordingContent.App(pid: $0.pid, bundleID: $0.bundleID ?? "") }
        let rules = rules()
        matches = neverRecorded.matches(in: running)
        concernedProcesses = Set(apps.filter(rules.concerns).map(\.pid))
        unnamedProcesses = Set(apps.filter(rules.hidesNewWindows).map(\.pid))
            .subtracting(plan?.excludedApps.map(\.pid) ?? [])
        gate.watch(unnamedProcesses)
        // The warning goes as soon as the app does or is left out.
        audibleApps = audibleApps.filter(unnamedApps.contains)
        publish()
    }

    /// Helpers aside: a menu bar item's own process makes no sound.
    private var unnamedApps: [String] {
        NeverRecordedApps.names(of: matches.filter { !$0.isHelper && unnamedProcesses.contains($0.pid) })
    }

    /// Whoever isn't listed by now probably won't be.
    private func noteAudibleApps() {
        audibleApps = recordsSystemAudio ? unnamedApps : []
        appsEverAudible.formUnion(audibleApps)
        publish()
    }

    /// A paused take comes first, then what the user has just asked for.
    private var warning: TakeExclusionState.Warning? {
        if !blockingApps.isEmpty { return .blocked(blockingApps) }
        if withholdsWindow { return .withheldWindow }
        if !audibleApps.isEmpty { return .audible(audibleApps) }
        return showsNotifications ? .notifications : nil
    }

    private func publish() {
        guard !hasEnded else { return }
        let next = TakeExclusionState(hiddenApps: NeverRecordedApps.names(of: matches), warning: warning)
        guard next != state else { return }
        state = next
        onChange?(next)
    }

    private func letWaitersGo() {
        let waiting = waitingForStart
        waitingForStart = []
        waiting.forEach { $0.resume() }
    }

    // MARK: - Typing

    /// Whether what was typed at that time (since startup) went into a
    /// never-recorded app. Its window is left out, so the take must not tell in
    /// another way what was typed into it.
    func hidesTyping(at time: TimeInterval) -> Bool {
        frontAppChanged()
        return isHiddenAppInFront || time <= hiddenAppLeftFront
    }

    /// A key is heard of after it was typed. The app it went to can be gone by
    /// then, so this keeps when it went.
    func frontAppChanged() {
        let isHidden = frontProcess().map { front in
            matches.contains { $0.pid == front.pid } || !neverRecorded.matches(in: [front]).isEmpty
        } ?? false
        if isHiddenAppInFront, !isHidden { hiddenAppLeftFront = ProcessInfo.processInfo.systemUptime }
        isHiddenAppInFront = isHidden
    }

    // MARK: - Log

    /// How much a take leaves out, to recognise a macOS that calls its parts
    /// something else. Which apps the user hides stays private.
    private func report(_ plan: RecordingContentFilterPlan) {
        let ids = plan.excludedApps.map(\.bundleID).sorted()
        Self.log.info("""
            Leaves out \(ids.count) apps (\(ids.joined(separator: " "), privacy: .private); notifications: \
            \(ids.contains(RecordingExclusionRules.notificationCenter))) and names \(plan.exceptingWindows.count) \
            of \(self.content.windows.count) windows
            """)
    }

    private static func reportNoAnswer(_ error: Error) {
        log.error("ScreenCaptureKit refused: \(error.localizedDescription, privacy: .public)")
    }
}
