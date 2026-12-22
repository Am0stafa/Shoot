import CoreGraphics
import XCTest

/// A take's exclusions from its first filter to its last, on a desktop that
/// changes under it. `Desktop` stands in for ScreenCaptureKit, and what would
/// be in the movie is asked of the filter that is in place.
@MainActor
final class RecordingExclusionsTests: XCTestCase {
    private typealias App = RecordingContent.App
    private typealias Window = RecordingContent.Window

    private struct Refused: Error, Equatable { var attempt = 0 }

    @MainActor
    private final class Desktop: RecordingFilterSource {
        static let macshot = App(pid: getpid(), bundleID: "com.example.macshot")
        static let banners = App(pid: 300, bundleID: "com.apple.notificationcenterui")
        static let browser = App(pid: 700, bundleID: "com.example.browser")
        static let chat = App(pid: 600, bundleID: "com.example.chat")

        static let bar = Window(id: 11, owner: macshot, layer: 27)
        static let camera = Window(id: 13, owner: macshot, layer: 258)
        static let editor = Window(id: 14, owner: macshot, layer: 0)
        static let banner = Window(id: 8, owner: banners, layer: 23)
        static let page = Window(id: 10, owner: browser, layer: 0)
        static let conversation = Window(id: 9, owner: chat, layer: 0)

        var running: Set<App> = [macshot, banners, browser]
        /// What macOS lists of it, which can lag behind.
        var windows = [bar, camera, editor, banner, page]
        /// Apps macOS doesn't list, although they run.
        var unlisted: Set<App> = []
        /// On screen now, for the window server's own list.
        var visible: [Window] = []

        /// How many of the next calls fail.
        var failingLoads = 0
        var fullListFails = false
        var refusesFilters = false
        private(set) var loads: [String] = []
        private(set) var applied: [RecordingContentFilterPlan] = []

        func loadContent(onScreenOnly: Bool) async throws -> RecordingContent {
            loads.append(onScreenOnly ? "on screen" : "all")
            if failingLoads > 0 {
                failingLoads -= 1
                throw Refused(attempt: loads.count)
            }
            if fullListFails, !onScreenOnly { throw Refused(attempt: loads.count) }
            let shown = onScreenOnly ? windows.filter { window in visible.contains { $0.id == window.id } } : windows
            let listed = shown.filter { window in !(window.owner.map(unlisted.contains) ?? false) }
            let apps = onScreenOnly ? Set(listed.compactMap(\.owner)) : running.subtracting(unlisted)
            return RecordingContent(apps: apps, windows: listed)
        }

        func apply(_ plan: RecordingContentFilterPlan) async throws {
            if refusesFilters { throw Refused() }
            applied.append(plan)
        }

        func launch(_ app: App) { running.insert(app) }

        func open(_ window: Window) {
            windows.append(window)
            visible.append(window)
        }

        var processes: [NeverRecordedApps.Process] {
            running.map { NeverRecordedApps.Process(pid: $0.pid, bundleID: $0.bundleID, name: $0.bundleID.components(separatedBy: ".").last ?? "") }
        }

        var windowList: NSArray {
            visible.map { window -> [String: Any] in [kCGWindowOwnerPID as String: window.owner?.pid ?? 0, kCGWindowAlpha as String: 1.0] } as NSArray
        }
    }

    private let desktop = Desktop()
    private var hidden: Set<CGWindowID> = [Desktop.bar.id]
    private var states: [TakeExclusionState] = []
    private var blockedBy: [[String]] = []
    private var front: App?

    private func exclusions(never: Set<String> = [], notifications: Bool = true, camera: CGWindowID? = nil,
                            patience: TimeInterval = 0.1) -> RecordingExclusions {
        let desktop = desktop
        let exclusions = RecordingExclusions(
            source: desktop, options: CleanRecordingOptions(hidesNotifications: notifications, neverRecordedApps: never),
            hiddenWindows: { [unowned self] in self.hidden }, cameraWindow: camera,
            neverRecorded: NeverRecordedApps(bundleIDs: never, installed: [:]),
            runningProcesses: { desktop.processes },
            frontProcess: { [unowned self] in desktop.processes.first { $0.pid == self.front?.pid } },
            windowList: { MainActor.assumeIsolated { desktop.windowList } },
            timing: .init(looks: [0, 0.01, 0.01, 0.02, 0.02], patience: patience, answer: 2))
        exclusions.onChange = { [unowned self] in self.states.append($0) }
        exclusions.onBlocked = { [unowned self] in self.blockedBy.append($0) }
        return exclusions
    }

    /// The windows of the desktop that would be in the movie now.
    private func recorded(by exclusions: RecordingExclusions) -> Set<CGWindowID> {
        guard let plan = exclusions.plan else { return [] }
        return Set(desktop.windows.filter(plan.records).map(\.id))
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return XCTFail("not in time: \(what)", file: file, line: line)
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: - One plan for everything

    func testATakeStartsWithWhatItsRulesAllow() async throws {
        let exclusions = exclusions(never: [Desktop.browser.bundleID], camera: Desktop.camera.id)
        _ = try await exclusions.start(recordsSystemAudio: true)
        XCTAssertEqual(recorded(by: exclusions), [Desktop.editor.id])
        exclusions.takeIsRunning()
        XCTAssertEqual(desktop.loads, ["all"], "nothing is missing, so there is nothing to look for")
        XCTAssertEqual(states.last, TakeExclusionState(hiddenApps: ["browser"]))
    }

    /// Only the camera comes back. Whatever else the take left out must not
    /// come back with it.
    func testAFailedCameraFileBringsBackOnlyItsBubble() async throws {
        let exclusions = exclusions(never: [Desktop.browser.bundleID], camera: Desktop.camera.id)
        _ = try await exclusions.start(recordsSystemAudio: false)
        exclusions.takeIsRunning()
        exclusions.cameraFailed()
        await waitUntil("the camera is back") { recorded(by: exclusions).contains(Desktop.camera.id) }
        XCTAssertEqual(recorded(by: exclusions), [Desktop.editor.id, Desktop.camera.id])
        exclusions.end()
    }

    /// The stream can't take a new filter before it runs, and a microphone can
    /// take seconds to start.
    func testACameraThatFailsBeforeTheStreamRunsIsNotForgotten() async throws {
        let exclusions = exclusions(camera: Desktop.camera.id)
        _ = try await exclusions.start(recordsSystemAudio: false)
        exclusions.cameraFailed()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(desktop.applied.isEmpty)
        exclusions.takeIsRunning()
        await waitUntil("the camera is back") { recorded(by: exclusions).contains(Desktop.camera.id) }
        exclusions.end()
    }

    /// macOS lists the app a moment after its window opened.
    func testAnAppLaunchedInTheMiddleNeverGetsIn() async throws {
        let exclusions = exclusions(never: [Desktop.chat.bundleID], patience: 5)
        _ = try await exclusions.start(recordsSystemAudio: true)
        exclusions.takeIsRunning()
        XCTAssertTrue(exclusions.gate.admits(frameAt: 1))

        desktop.unlisted = [Desktop.chat]
        desktop.launch(Desktop.chat)
        exclusions.runningAppsChanged()
        desktop.open(Desktop.conversation)
        XCTAssertFalse(exclusions.gate.admits(frameAt: 1), "the filter in place would let it in")
        XCTAssertFalse(exclusions.gate.admitsSound(at: 1))
        XCTAssertTrue(try XCTUnwrap(exclusions.plan).records(Desktop.conversation))

        desktop.unlisted = []
        await waitUntil("the app is left out") { exclusions.plan?.records(Desktop.conversation) == false }
        XCTAssertTrue(exclusions.gate.admits(frameAt: .infinity))
        XCTAssertEqual(recorded(by: exclusions), [Desktop.camera.id, Desktop.editor.id, Desktop.page.id])
        XCTAssertEqual(states.last, TakeExclusionState(hiddenApps: ["chat"]))
        XCTAssertEqual(blockedBy, [])
        exclusions.end()
    }

    /// A pin or the notes, opened while the take runs.
    func testAWindowOfMacshotsWaitsUntilItIsLeftOut() async throws {
        let exclusions = exclusions()
        _ = try await exclusions.start(recordsSystemAudio: false)
        let notes = Window(id: 42, owner: Desktop.macshot, layer: 27)
        desktop.open(notes)
        hidden.insert(notes.id)
        let opened = Task { await exclusions.leaveOut([notes.id]) }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(desktop.applied.isEmpty, "the stream doesn't run yet")

        exclusions.takeIsRunning()
        let isLeftOut = await opened.value
        XCTAssertTrue(isLeftOut)
        XCTAssertEqual(recorded(by: exclusions), [Desktop.camera.id, Desktop.editor.id, Desktop.page.id])
        exclusions.end()
    }

    func testAWindowMacOSDoesNotListIsLeftOutWithMacshotAsAWhole() async throws {
        let exclusions = exclusions()
        _ = try await exclusions.start(recordsSystemAudio: false)
        exclusions.takeIsRunning()
        let notes = Window(id: 42, owner: Desktop.macshot, layer: 27)
        hidden.insert(notes.id)
        let isLeftOut = await exclusions.leaveOut([notes.id])
        XCTAssertTrue(isLeftOut)
        XCTAssertEqual(exclusions.plan?.records(notes), false)
        XCTAssertTrue(recorded(by: exclusions).contains(Desktop.editor.id))

        desktop.open(notes)
        await waitUntil("macshot is recorded again") { exclusions.plan?.leavesOutMacshotForNow == false }
        XCTAssertEqual(exclusions.plan?.records(notes), false)
        exclusions.end()
    }

    func testAWindowThatCannotBeLeftOutIsReported() async throws {
        let exclusions = exclusions()
        _ = try await exclusions.start(recordsSystemAudio: false)
        exclusions.takeIsRunning()
        desktop.refusesFilters = true
        desktop.open(Window(id: 42, owner: Desktop.macshot, layer: 27))
        hidden.insert(42)
        let refused = await exclusions.leaveOut([42])
        XCTAssertFalse(refused)
        XCTAssertEqual(exclusions.state.warning, .withheldWindow, "the user asked for it and is told")

        desktop.refusesFilters = false
        let isLeftOut = await exclusions.leaveOut([42])
        XCTAssertTrue(isLeftOut)
        XCTAssertNil(exclusions.state.warning)
        exclusions.end()
        let ended = await exclusions.leaveOut([42])
        XCTAssertTrue(ended, "no take is left to show it")
    }

    /// Nothing to wait for, though the take is still starting.
    func testAWindowThatMayBeRecordedOpensAtOnce() async {
        let isFree = await exclusions().leaveOut([Desktop.editor.id])
        XCTAssertTrue(isFree)
        XCTAssertEqual(states, [])
    }

    /// Whoever waits for a take that never starts must not wait for good.
    func testATakeThatEndsEarlyLetsWindowsOpen() async {
        hidden.insert(42)
        let exclusions = exclusions()
        let opened = Task { await exclusions.leaveOut([42]) }
        await Task.yield()
        exclusions.end()
        let isLeftOut = await opened.value
        XCTAssertTrue(isLeftOut)
    }

    // MARK: - macOS refuses

    /// What is on screen is known: everything visible is left out, and the
    /// rest is looked for again as soon as the take runs.
    func testWithoutTheFullListWhatIsOnScreenIsLeftOut() async throws {
        desktop.launch(Desktop.chat)
        desktop.windows.append(Desktop.conversation)
        desktop.visible = [Desktop.bar, Desktop.page]
        desktop.fullListFails = true
        let exclusions = exclusions(never: [Desktop.browser.bundleID, Desktop.chat.bundleID])
        _ = try await exclusions.start(recordsSystemAudio: false)
        XCTAssertEqual(desktop.loads, ["all", "all", "on screen"], "one more try first")
        XCTAssertEqual(exclusions.plan?.records(Desktop.page), false)
        XCTAssertEqual(exclusions.plan?.records(Desktop.bar), false)

        // Not on screen at the start, so unknown. It never gets in all the same.
        desktop.visible = [Desktop.bar, Desktop.conversation, Desktop.banner]
        XCTAssertFalse(exclusions.gate.admits(frameAt: .infinity))
        exclusions.takeIsRunning()
        await waitUntil("the newcomers are left out") { exclusions.gate.blockingProcesses().isEmpty }
        for window in [Desktop.conversation, Desktop.banner, Desktop.page, Desktop.bar] {
            XCTAssertEqual(exclusions.plan?.records(window), false, "window \(window.id)")
        }
        exclusions.end()
    }

    func testATakeNeedsAnAnswer() async {
        desktop.failingLoads = 3
        do {
            _ = try await exclusions().start(recordsSystemAudio: false)
            XCTFail("nothing is known about what would be recorded")
        } catch {
            XCTAssertEqual(error as? Refused, Refused(attempt: 1))
        }
    }

    /// The filter can't leave the app out, and the user is told who it is.
    func testAnAppThatStaysInFrontIsReportedOnceItLastsTooLong() async throws {
        desktop.launch(Desktop.chat)
        desktop.unlisted = [Desktop.chat]
        let exclusions = exclusions(never: [Desktop.chat.bundleID])
        _ = try await exclusions.start(recordsSystemAudio: false)
        exclusions.takeIsRunning()
        desktop.open(Desktop.conversation)
        XCTAssertFalse(exclusions.gate.admits(frameAt: 1))
        await waitUntil("the user is asked for help") { !blockedBy.isEmpty }
        XCTAssertEqual(blockedBy, [["chat"]])
        XCTAssertEqual(exclusions.state.warning, .blocked(["chat"]))

        exclusions.takeResumed()
        XCTAssertNil(exclusions.state.warning)
        await waitUntil("asked again, since it is still there") { blockedBy.count == 2 }

        desktop.visible = []
        exclusions.takeResumed()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(blockedBy.count, 2, "it is hidden now")
        exclusions.end()
    }

    /// A banner leaves by itself: the picture stands still for as long as it
    /// is there, and nobody has to do anything.
    func testABannerThatIsNotListedNeverGetsInAndAsksForNothing() async throws {
        desktop.unlisted = [Desktop.banners]
        let exclusions = exclusions()
        _ = try await exclusions.start(recordsSystemAudio: true)
        exclusions.takeIsRunning()
        desktop.visible = [Desktop.banner]
        XCTAssertFalse(exclusions.gate.admits(frameAt: 1))
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(blockedBy, [])
        XCTAssertNil(exclusions.state.warning)
        desktop.visible = []
        _ = exclusions.gate.admits(frameAt: 2)
        XCTAssertTrue(exclusions.gate.admits(frameAt: .infinity))
        exclusions.end()
    }

    // MARK: - What the user hears

    /// No window, so macOS doesn't list it, and a sound can't be told apart.
    func testTheSoundOfAnUnlistedAppIsAnnounced() async throws {
        desktop.launch(Desktop.chat)
        desktop.unlisted = [Desktop.chat]
        let silent = exclusions(never: [Desktop.chat.bundleID])
        _ = try await silent.start(recordsSystemAudio: false)
        XCTAssertEqual(silent.state, TakeExclusionState(hiddenApps: ["chat"]), "a take without system audio has no sound of it")

        let exclusions = exclusions(never: [Desktop.chat.bundleID])
        _ = try await exclusions.start(recordsSystemAudio: true)
        XCTAssertEqual(exclusions.state.warning, .audible(["chat"]))

        desktop.running.remove(Desktop.chat)
        exclusions.runningAppsChanged()
        XCTAssertEqual(exclusions.state, TakeExclusionState(), "it quit")
        XCTAssertEqual(exclusions.appsEverAudible, ["chat"], "the movie still has what was heard until then")
        XCTAssertEqual(silent.appsEverAudible, [])
    }

    /// Only a macOS that shows banners in another way gets this far.
    func testBannersThatCannotBeHiddenAreAnnounced() async throws {
        desktop.running.remove(Desktop.banners)
        desktop.windows.removeAll { $0.id == Desktop.banner.id }
        let exclusions = exclusions()
        _ = try await exclusions.start(recordsSystemAudio: false)
        XCTAssertEqual(exclusions.state.warning, .notifications)

        let allowed = self.exclusions(notifications: false)
        _ = try await allowed.start(recordsSystemAudio: false)
        XCTAssertNil(allowed.state.warning, "they may be recorded")
    }

    /// Only one fits next to the recording bar: a paused take before what
    /// the user has just asked for, and that before what was so all along.
    func testTheMostUrgentWarningIsShown() async throws {
        desktop.running.remove(Desktop.banners)
        desktop.launch(Desktop.chat)
        desktop.unlisted = [Desktop.chat]
        let exclusions = exclusions(never: [Desktop.chat.bundleID])
        _ = try await exclusions.start(recordsSystemAudio: true)
        exclusions.takeIsRunning()
        XCTAssertEqual(exclusions.state.warning, .audible(["chat"]))

        desktop.refusesFilters = true
        hidden.insert(42)
        _ = await exclusions.leaveOut([42])
        XCTAssertEqual(exclusions.state.warning, .withheldWindow)
        desktop.open(Desktop.conversation)
        XCTAssertFalse(exclusions.gate.admits(frameAt: 1))
        await waitUntil("the take is paused") { exclusions.state.warning == .blocked(["chat"]) }

        desktop.visible = []
        exclusions.takeResumed()
        XCTAssertEqual(exclusions.state.warning, .withheldWindow)
        desktop.refusesFilters = false
        _ = await exclusions.leaveOut([42])
        XCTAssertEqual(exclusions.state.warning, .audible(["chat"]))
        desktop.running.remove(Desktop.chat)
        exclusions.runningAppsChanged()
        XCTAssertEqual(exclusions.state.warning, .notifications)
        exclusions.end()
    }

    /// A recording can show the menu bar: an app that should stay out isn't
    /// named there while something is recorded.
    func testTheMenuBarNamesNoHiddenApp() {
        let audible = TakeExclusionState.Warning.audible(["Mail", "Chat"])
        XCTAssertTrue(audible.text.contains("“Mail”, “Chat”"), audible.text)
        XCTAssertFalse(audible.menuBarText.contains("Mail"), audible.menuBarText)
        XCTAssertFalse(audible.isPending)
        let blocked = TakeExclusionState.Warning.blocked(["Mail"])
        XCTAssertTrue(blocked.menuBarText.contains("“Mail”"), "the take is paused, and the user has to know which")
        XCTAssertTrue(blocked.isPending)
    }

    // MARK: - Typing

    /// A password typed into a never-recorded app must not come back as
    /// keystrokes.
    func testWhatIsTypedIntoANeverRecordedAppStaysPrivate() async throws {
        let exclusions = exclusions(never: [Desktop.chat.bundleID])
        _ = try await exclusions.start(recordsSystemAudio: false)
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        front = Desktop.browser
        XCTAssertFalse(exclusions.hidesTyping(at: now()))

        // Launched a moment ago, it is in front before anything else is known of it.
        desktop.launch(Desktop.chat)
        front = Desktop.chat
        XCTAssertTrue(exclusions.hidesTyping(at: now()))

        // The take hears of the last key after the app is gone.
        let last = now()
        front = Desktop.browser
        exclusions.frontAppChanged()
        XCTAssertTrue(exclusions.hidesTyping(at: last))
        XCTAssertFalse(exclusions.hidesTyping(at: now() + 0.001))
        exclusions.end()
    }

    // MARK: - What the engine does about a blocked take

    func testABlockedTakeKeepsWhatItHas() {
        XCTAssertEqual(BlockedTake.next(hasStarted: true, isPaused: false), .pause)
        XCTAssertEqual(BlockedTake.next(hasStarted: false, isPaused: false), .end)
        XCTAssertEqual(BlockedTake.next(hasStarted: true, isPaused: true), .wait, "the user has paused it already")
        XCTAssertEqual(BlockedTake.next(hasStarted: false, isPaused: true), .wait)
        let reason = BlockedTake.NeverStarted(apps: ["Mail"]).localizedDescription
        XCTAssertTrue(reason.contains("“Mail”"), reason)
    }
}
