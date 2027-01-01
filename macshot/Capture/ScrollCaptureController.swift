import Cocoa
import os

/// What the HUD shows of a running scroll capture.
struct ScrollCaptureStatus: Equatable {

    /// The one thing the user has to know right now.
    enum Message: Equatable, CaseIterable {
        /// Another app's window is over the page.
        case covered
        /// The page moved further at once than a frame shows, or a part was
        /// taken back and the page is still beyond it.
        case lost
        case cannotScroll
        case needsPermission
        case nearLimit
    }

    /// The image if it were finished now.
    var pixelSize = CGSize.zero
    var isAutoScrolling = false
    var canUndo = false
    var message: Message?

    /// What keeps the capture from going on comes first.
    static func message(isCovered: Bool, isLost: Bool, note: Message?, isNearLimit: Bool) -> Message? {
        if isCovered { return .covered }
        if isLost { return .lost }
        return note ?? (isNearLimit ? .nearLimit : nil)
    }
}

/// One scroll capture, from its first frame to the finished image.
///
/// - `ScrollCaptureEngine` places every frame to the pixel and adds what is new.
///   A frame it can't place is left out, never guessed at.
/// - While the user scrolls, a frame is taken every 50 ms: a mouse wheel moves
///   the page long after its event, and rows that no frame shows are lost.
/// - Auto Scroll goes one step at a time (`AutoScrollPlan`): scroll, wait until
///   the page rests, see how far it went. The wait is bounded, because a page
///   with something playing never rests.
/// - Nothing is taken or scrolled while another app's window is over the page.
@MainActor
final class ScrollCaptureController {

    deinit {}  // as in Annotation: goes with the capture

    /// Why the capture ended.
    enum Ending: Equatable {
        case stopped
        /// Auto Scroll got there.
        case endOfPage
        /// The image is as long as it may get.
        case limit(ScrollCaptureLimit)
    }

    var onStatus: ((ScrollCaptureStatus) -> Void)?
    var onPreviewUpdated: ((NSImage) -> Void)?
    /// How many times taller than wide the preview can be.
    var tallestPreview: CGFloat = 5
    /// Called once, unless the capture is cancelled. Nil when nothing was captured.
    var onSessionDone: ((NSImage?) -> Void)?
    /// The HUD on screen, where Auto Scroll leaves the pointer.
    var hudFrame: () -> NSRect? = { nil }

    private(set) var ending = Ending.stopped
    private(set) var status = ScrollCaptureStatus()
    var isActive: Bool { phase == .active }
    private(set) var autoScrollActive = false

    private enum Phase { case starting, active, finishing, ended }
    private var phase = Phase.starting

    private let captureRect: NSRect
    private let backingScale: CGFloat
    /// The captured area in screen points from the top left.
    private let area: CGRect
    private let environment: ScrollCaptureEnvironment
    private var settings: ScrollCaptureSettings
    private let engine = ScrollCaptureEngine()
    private var progress = ScrollCaptureEngine.Progress()
    private var limit = ScrollCaptureLimit(setting: 0, breadth: 1)
    private var target: ScrollCaptureTarget?

    /// Following the user's scrolling, Auto Scroll, or finishing. One at a time.
    private(set) var work: Task<Void, Never>?
    /// Undoes what watches for scrolling and for windows over the page.
    private var watches: [() -> Void] = []

    // MARK: - Session

    /// - Parameters:
    ///   - captureRect: the captured area in AppKit screen coordinates.
    ///   - anchor: macshot's overlay over that area (`ScrollCaptureEnvironment.live`).
    init(captureRect: NSRect, screen: NSScreen, anchor: CGWindowID = kCGNullWindowID,
         environment: ScrollCaptureEnvironment? = nil, settings: ScrollCaptureSettings = .stored()) {
        self.captureRect = captureRect
        backingScale = screen.backingScaleFactor
        area = Self.fromTopLeft(captureRect, screenHeight: NSScreen.screens.first?.frame.height ?? screen.frame.height)
        self.environment = environment ?? .live(area: area, anchor: anchor)
        self.settings = settings
    }

    static func fromTopLeft(_ rect: NSRect, screenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    func startSession() async {
        guard phase == .starting else { return }
        await bringPageToFront()
        guard phase == .starting else { return }
        watches = [environment.watchScrolling { [weak self] in self?.pageWasScrolled(deltaX: $0, deltaY: $1) }]
        guard let firstFrame = await firstFrame() else { return finish(.stopped) }
        let progress = await engine.begin(with: firstFrame, findsPinnedContent: settings.findsPinnedContent,
                                          maximumLength: settings.maximumLength)
        guard phase == .starting else { return }
        phase = .active
        limit = ScrollCaptureLimit(setting: settings.maximumLength, breadth: firstFrame.width)
        watches.append(environment.every(0.5) { [weak self] in self?.lookAtThePage() })
        show(progress, imageChanged: true)
        if settings.startsAutoScroll { startAutoScroll(asking: false) }
        if work == nil, wasScrolled { follow() }
    }

    /// The app of the page gets the scrolling and the keys without a click
    /// first. Its window looks different while it isn't the active one.
    private func bringPageToFront() async {
        guard let page = ScrollCaptureTarget(in: environment.windows(), area: area, ownProcess: getpid()) else { return }
        if !environment.isActive(page.processID) {
            environment.activate(page.processID)
            let deadline = environment.now() + 0.6
            while phase == .starting, environment.now() < deadline, !environment.isActive(page.processID) {
                await environment.sleep(0.03)
            }
        }
        // What is over it now is in the first frame, and part of the picture.
        target = ScrollCaptureTarget(in: environment.windows(), area: area, ownProcess: getpid()) ?? page
    }

    private func firstFrame() async -> CGImage? {
        while phase == .starting {
            // One that is scrolled already begins as it was before that. With something playing
            // on it, waiting for it to rest would skip what goes by meanwhile.
            if let frame = await settledFrame(timeout: 2.4, capture: grabPage, until: { [self] in wasScrolled }) { return frame }
            // Without a window in the way there is just nothing to see.
            guard isCovered else { return nil }
        }
        return nil
    }

    /// Finishes the image and delivers it. It delivers at most once: Done,
    /// Return and ⌘C can all arrive for one capture. Before the first frame has
    /// been taken, which takes a while on a page that keeps moving, there is
    /// nothing to deliver, but the capture still ends.
    func stopSession() { finish(.stopped) }

    /// The page is gone from the screen. What was captured beyond the first
    /// frame is still delivered.
    func interruptSession() {
        guard phase == .starting || phase == .active else { return }
        guard phase == .active, progress.hasStrips else {
            cancelSession()
            onSessionDone?(nil)
            return
        }
        finish(.stopped, lookingAgain: false)
    }

    private func finish(_ ending: Ending, lookingAgain: Bool = true) {
        if phase == .starting {
            phase = .ended
            stopWork()
            onSessionDone?(nil)
            return
        }
        guard phase == .active else { return }
        // Done can come before the last bit of scrolling was looked at.
        let last = lookingAgain && ending == .stopped ? grabPage() : nil
        let pointer = last.flatMap(pointerRect), axis = preferredAxis
        // Or while the page is on its way back from beyond its end.
        let isMoving = environment.now() - lastScrolled < Self.glidingTime
        self.ending = ending
        phase = .finishing
        Log.capture.info("Scroll capture finished: \(String(describing: ending), privacy: .public), \(self.progress.length) px")
        stopWork()
        work = Task {
            if let last {
                _ = await engine.add(last, pointer: pointer, preferredAxis: axis)
                if isMoving, let rest = await settledFrame(timeout: 0.6, capture: grabPage) {
                    _ = await engine.add(rest, pointer: pointerRect(in: rest), preferredAxis: axis)
                }
                if wentBack == nil { _ = await engine.dropOverscroll() }
            }
            let image = await engine.finish()
            guard phase == .finishing else { return }
            phase = .ended
            onSessionDone?(image.map(sized))
        }
    }

    /// Ends the capture without a result.
    func cancelSession() {
        guard phase != .ended else { return }
        phase = .ended
        stopWork()
    }

    private func stopWork() {
        work?.cancel()
        work = nil
        autoScrollActive = false
        watches.forEach { $0() }
        watches = []
    }

    private func sized(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) / backingScale, height: CGFloat(image.height) / backingScale))
    }

    // MARK: - Frames

    /// The page as it looks now, or nil while something is over it. That is
    /// checked after taking the frame, so one with a window that just came up is
    /// left out; one that just went away counts for a moment longer.
    private func grabPage() -> CGImage? {
        if isCovered, pageIsCovered() { return nil }
        guard let frame = environment.grab(), !pageIsCovered() else { return nil }
        return frame
    }

    private var isCovered = false
    private var lastCovered = -TimeInterval.infinity
    /// How long a window may still be seen after it left the window list.
    private static let uncoveringTime: TimeInterval = 0.3

    /// Whether something is over the page, or was until a moment ago. The HUD follows.
    private func pageIsCovered() -> Bool {
        let now = environment.now()
        if let target, target.isCovered(in: environment.windows(), area: area, ownProcess: getpid()) { lastCovered = now }
        let covered = now - lastCovered < Self.uncoveringTime
        if covered != isCovered {
            isCovered = covered
            pointerNeedsPlace = true
            Log.capture.info("Scroll capture: page \(covered ? "covered" : "back", privacy: .public)")
            showStatus()
        }
        return covered
    }

    /// Whether the page's window can still be seen, on whichever Space the displays show now.
    var pageIsOnScreen: Bool { target?.isOnScreen(in: environment.windows(), area: area, ownProcess: getpid()) ?? false }

    /// How far apart two looks at the page are at least: two refreshes of a 60 Hz
    /// display. Closer together they can show the same one while the page glides.
    private static let shortestLook: TimeInterval = 0.035

    /// The page once two looks at it are the same. One that keeps moving by
    /// itself never is: then it is what it showed last.
    /// - Parameter isEnough: Ends the wait with the last look there is.
    func settledFrame(timeout: TimeInterval, capture: () -> CGImage?, until isEnough: () -> Bool = { false }) async -> CGImage? {
        let deadline = environment.now() + timeout
        var previous: CGImage?, wait = Self.shortestLook
        while phase != .ended, !Task.isCancelled, environment.now() < deadline, previous == nil || !isEnough() {
            if let frame = capture() {
                if let previous, await engine.isSame(previous, frame) {
                    return phase != .ended && !Task.isCancelled ? frame : nil
                }
                previous = frame
            }
            await environment.sleep(wait)
            wait = min(wait * 1.5, 0.08)
        }
        return phase != .ended && !Task.isCancelled ? previous : nil
    }

    /// Where the pointer is in a frame, generous enough for the largest
    /// accessibility pointer: what it hovers looks different.
    private func pointerRect(in frame: CGImage) -> CGRect? {
        let pointer = environment.pointer()
        guard area.insetBy(dx: -40, dy: -40).contains(pointer), hudArea?.contains(pointer) != true else { return nil }
        let scale = CGFloat(frame.width) / max(1, area.width)
        // The hotspot is the arrow's tip: the pointer extends down and right.
        return CGRect(x: (pointer.x - area.minX - 8) * scale, y: (pointer.y - area.minY - 8) * scale, width: 48 * scale, height: 56 * scale)
    }

    private var hudArea: CGRect? {
        hudFrame().map { Self.fromTopLeft($0, screenHeight: area.maxY + captureRect.minY) }
    }

    /// Hands a frame to the engine and shows what came of it.
    /// - Returns: Whether the page is somewhere else now.
    @discardableResult
    private func add(_ frame: CGImage) async -> Bool {
        let taken = environment.now(), before = progress.offset
        let progress = await engine.add(frame, pointer: pointerRect(in: frame), preferredAxis: preferredAxis)
        guard phase == .active else { return false }
        if progress.outcome == .appended, let wentBack, wentBack < taken { self.wentBack = nil }
        show(progress, imageChanged: progress.outcome == .appended)
        return abs(progress.offset - before) > 1
    }

    // MARK: - Showing it

    /// What stopped Auto Scroll, until something else happens.
    private var note: ScrollCaptureStatus.Message?

    private func show(_ progress: ScrollCaptureEngine.Progress, imageChanged: Bool) {
        self.progress = progress
        if imageChanged { updatePreview() }
        showStatus()
        if limit.isReached(at: progress.length) || progress.isFull { finish(.limit(limit)) }
    }

    private func showStatus() {
        let screen = progress.scrollingLength(along: progress.axis ?? .vertical)
        // The warning stays until the HUD goes.
        let isNearLimit = limit.isClose(at: progress.length, screen: screen) || limit.isReached(at: progress.length)
        let status = ScrollCaptureStatus(
            pixelSize: progress.pixelSize, isAutoScrolling: autoScrollActive, canUndo: progress.canUndo,
            message: ScrollCaptureStatus.message(isCovered: isCovered, isLost: progress.isLost, note: note,
                                                 isNearLimit: isNearLimit))
        guard status != self.status else { return }
        self.status = status
        onStatus?(status)
    }

    private var previewTask: Task<Void, Never>?
    private var previewIsOld = false

    /// At most ten times a second: scaling a long image costs more than a strip.
    private func updatePreview() {
        previewIsOld = true
        guard onPreviewUpdated != nil, previewTask == nil else { return }
        previewTask = Task { [weak self] in
            while let self, self.previewIsOld, self.phase == .active {
                self.previewIsOld = false
                if let image = await self.engine.preview(tallest: self.tallestPreview), self.phase == .active {
                    self.onPreviewUpdated?(self.sized(image))
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            self?.previewTask = nil
        }
    }

    // MARK: - The user scrolls

    private var lastScrolled = -TimeInterval.infinity
    private var wasScrolled: Bool { lastScrolled > -.infinity }
    /// A page glides on silently for so long after the last event of a mouse wheel.
    private static let glidingTime: TimeInterval = 0.6
    /// When the page last went back, up or to the left, unless something new was added since. What
    /// the image has below it then was captured, and isn't what shows beyond the page's end.
    private var wentBack: TimeInterval?
    /// How far was scrolled each way before the page shows which one it moves.
    private var scrolledX: CGFloat = 0
    private var scrolledY: CGFloat = 0

    private func pageWasScrolled(deltaX: CGFloat, deltaY: CGFloat) {
        guard phase == .starting || phase == .active, !autoScrollActive, deltaX != 0 || deltaY != 0 else { return }
        if progress.axis == nil {
            scrolledX += abs(deltaX)
            scrolledY += abs(deltaY)
        }
        let delta = progress.axis == .horizontal || (progress.axis == nil && abs(deltaX) > abs(deltaY)) ? deltaX : deltaY
        if delta > 0 { wentBack = environment.now() }
        lastScrolled = environment.now()
        if note != nil { note = nil; showStatus() }
        if phase == .active, work == nil { follow() }
    }

    private func follow() { work = Task { [weak self] in await self?.followScrolling() } }

    /// Every half a second. Keys and the scroller move a page without an event that macshot hears.
    private func lookAtThePage() {
        guard isActive, !pageIsCovered(), work == nil, let frame = environment.grab() else { return }
        let seen = lastScrolled
        work = Task { [weak self] in
            guard let self else { return }
            let hasMoved = await self.engine.hasMoved(in: frame)
            guard self.isActive, !Task.isCancelled else { return }
            if hasMoved {
                // Nobody knows which way.
                (self.lastScrolled, self.wentBack) = (self.environment.now(), self.environment.now())
                if self.note != nil { self.note = nil; self.showStatus() }
            }
            guard hasMoved || self.lastScrolled != seen else { return self.work = nil }
            await self.followScrolling()
        }
    }

    /// Which way the page probably scrolls, for the first frames: a page of
    /// equal rows and columns can look moved either way.
    private var preferredAxis: ScrollAxis? {
        if autoScrollActive { return autoScrollAxis }
        guard scrolledX + scrolledY > 0 else { return nil }
        return scrolledX > scrolledY ? .horizontal : .vertical
    }

    /// Takes frames until the page has come to rest after the user's scrolling.
    private func followScrolling() async {
        while isActive, !Task.isCancelled {
            // A wheel sends one event per notch and the page glides on silently (#484), and a key
            // that is held down sends none at all.
            while isActive, !Task.isCancelled, environment.now() - lastScrolled <= Self.glidingTime {
                if let frame = grabPage(), await add(frame) { lastScrolled = environment.now() }
                await environment.sleep(0.05)
            }
            let seen = lastScrolled
            await environment.sleep(0.25)
            guard isActive, !Task.isCancelled else { return }
            if lastScrolled == seen, let frame = await settledFrame(timeout: 0.45, capture: grabPage) {
                await add(frame)
                // Pulled past its end the page showed what isn't part of it. It is back now.
                if lastScrolled == seen, wentBack == nil, isActive, let progress = await engine.dropOverscroll(), isActive {
                    show(progress, imageChanged: true)
                }
            }
            guard isActive, !Task.isCancelled else { return }
            if lastScrolled == seen {
                await engine.endPart()
                if lastScrolled == seen { break }
            }
        }
        if !Task.isCancelled { work = nil }
    }

    // MARK: - Auto Scroll

    private var autoScrollAxis = ScrollAxis.vertical
    /// Whether Auto Scroll itself has moved the page. Only then does standing
    /// still mean that the page is at its end.
    private var autoScrollWorks = false
    private var pointerNeedsPlace = true

    func toggleAutoScroll() {
        switch phase {
        case .starting: settings.startsAutoScroll.toggle()
        case .active: if autoScrollActive { stopAutoScroll() } else { startAutoScroll(asking: true) }
        case .finishing, .ended: break
        }
    }

    /// - Parameter asking: whether macOS may ask the user for the permission now.
    private func startAutoScroll(asking: Bool) {
        guard isActive, !autoScrollActive else { return }
        guard environment.access() != .missing else {
            // The capture goes on with the user's own scrolling.
            if asking { environment.requestAccess() }
            note = .needsPermission
            return showStatus()
        }
        note = nil
        autoScrollActive = true
        autoScrollAxis = progress.axis ?? .vertical
        pointerNeedsPlace = true
        showStatus()
        let before = work
        before?.cancel()
        work = Task { [weak self] in
            await before?.value
            await self?.autoScroll()
        }
    }

    private func stopAutoScroll(_ note: ScrollCaptureStatus.Message? = nil) {
        guard autoScrollActive else { return }
        autoScrollActive = false
        work?.cancel()
        work = nil
        self.note = note
        showStatus()
    }

    private func autoScroll() async {
        let scale = progress.pixelSize.width / max(1, area.width)
        var plan = AutoScrollPlan(speed: settings.speed, area: progress.scrollingLength(along: autoScrollAxis),
                                  scale: scale, hasMoved: autoScrollWorks)
        if let target, !environment.isActive(target.processID) {
            environment.activate(target.processID)
            await environment.sleep(0.3)
        }
        while autoScrollActive, !Task.isCancelled {
            guard await pageIsInFront() else { return }
            let before = progress.offset
            switch plan.next() {
            case .stop(let reason):
                return autoScrollEnded(reason)
            case .lookAgain:
                await environment.sleep(0.25)
            case .scroll(let amount, let unit):
                let resting = environment.grab()
                environment.scroll(amount, unit, autoScrollAxis, ScrollCaptureInput.scrollPoint(in: area))
                await waitForMovement(from: resting)
            }
            guard let frame = await restingFrame() else {
                guard autoScrollActive, !Task.isCancelled else { return }
                plan.record(moved: nil)
                continue
            }
            await add(frame)
            guard autoScrollActive, !Task.isCancelled else { return }
            plan.limitArea(to: progress.scrollingLength(along: autoScrollAxis))
            plan.record(moved: progress.outcome == .noMatch ? nil : progress.offset - before)
            if progress.offset > before { autoScrollWorks = true }
            await engine.endPart()
        }
    }

    private func autoScrollEnded(_ reason: AutoScrollPlan.Stop) {
        Log.capture.info("Auto Scroll stopped: \(String(describing: reason), privacy: .public)")
        switch reason {
        case .endOfPage: finish(.endOfPage)
        case .lostPage: stopAutoScroll(.lost)
        case .cannotScroll: stopAutoScroll(environment.access() == .allowed ? .cannotScroll : .needsPermission)
        }
    }

    /// Waits until nothing is over the page, then gets the pointer out of the way.
    /// - Returns: false when Auto Scroll was stopped meanwhile.
    private func pageIsInFront() async -> Bool {
        while autoScrollActive, !Task.isCancelled, pageIsCovered() { await environment.sleep(0.2) }
        guard autoScrollActive, !Task.isCancelled else { return false }
        guard pointerNeedsPlace else { return true }
        pointerNeedsPlace = false
        if let place = ScrollCaptureInput.restingPlace(for: environment.pointer(), area: area,
                                                       window: target?.frame(in: environment.windows()), hud: hudArea) {
            environment.movePointer(place)
            await environment.sleep(0.15)
        }
        return autoScrollActive && !Task.isCancelled
    }

    /// An app can take a while to react, and a page that loads more at its end
    /// takes longer still.
    private func waitForMovement(from resting: CGImage?) async {
        guard let resting else { return await environment.sleep(0.1) }
        let deadline = environment.now() + 0.6
        while autoScrollActive, !Task.isCancelled, environment.now() < deadline {
            await environment.sleep(0.03)
            if let frame = environment.grab(), await !engine.isSame(resting, frame) { return }
        }
    }

    /// The page at rest with nothing over it.
    private func restingFrame() async -> CGImage? {
        while await pageIsInFront() {
            if let frame = await settledFrame(timeout: 0.45, capture: grabPage) { return frame }
            guard isCovered else { return nil }
        }
        return nil
    }

    // MARK: - Undo

    /// Takes back what the last scroll added. Auto Scroll stops, or it would
    /// capture the same again at once.
    func undoLastPart() {
        guard isActive, progress.canUndo else { return }
        stopAutoScroll()
        note = nil
        Task {
            let progress = await engine.undoPart()
            guard isActive else { return }
            show(progress, imageChanged: true)
        }
    }
}
