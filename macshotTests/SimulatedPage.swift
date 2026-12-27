import Cocoa
import XCTest

/// A page in a window on a Mac of its own, with a clock that only moves while
/// somebody waits. Whole scroll captures run on it, always the same way and
/// without taking anything from the Mac the tests run on.
@MainActor
final class SimulatedPage {

    let page: ScrollPage

    // What the app and the Mac are like.
    /// Seconds a step takes to glide to its end.
    var glide: TimeInterval = 0.12
    /// Which kinds of wheel events the app reacts to.
    var units: [AutoScrollPlan.Unit] = [.points, .lines]
    /// Pixels the page moves for a point; apps differ.
    lazy var pixelsPerPoint = Double(scale)
    var access = ScrollCaptureAccess.allowed
    /// Something on the page looks different at every moment.
    var isPlaying = false
    /// Pixels that are there at first. The rest is loaded half a second after
    /// the end was reached.
    var loaded: Int?
    /// Windows over the page, front to back. The page can't be seen where they are.
    var covers: [ScrollWindow] = []
    var pointer = CGPoint(x: 5000, y: 5000)
    /// The display shows another Space now: the page's window isn't on it.
    var isOnAnotherSpace = false

    private(set) var now: TimeInterval = 100
    private(set) var scrolls: [(amount: Int, unit: AutoScrollPlan.Unit, wasCovered: Bool)] = []
    private(set) var askedForAccess = 0
    private(set) var activated: [pid_t] = []
    /// What macshot watches right now; nothing may be left after a capture.
    private(set) var watching = 0
    /// How often macshot has looked at the page.
    private(set) var looks = 0

    static let app: pid_t = 4711
    static let window = CGWindowID(77)

    let screen: NSScreen
    let scale: CGFloat
    /// The captured area in points, from the bottom left (AppKit) and the top left.
    let captureRect: NSRect
    let area: CGRect

    init(_ page: ScrollPage) throws {
        self.page = page
        screen = try XCTUnwrap(NSScreen.screens.first, "no screen attached")
        scale = screen.backingScaleFactor
        captureRect = NSRect(x: 200, y: 150, width: CGFloat(page.width) / scale, height: CGFloat(page.viewport) / scale)
        area = ScrollCaptureController.fromTopLeft(captureRect, screenHeight: screen.frame.height)
    }

    // MARK: - The page

    private var from = 0.0, to = 0.0, startedAt = 0.0, reachedEndAt: TimeInterval?
    private var end: Double { Double(max(0, min(page.length, loaded ?? page.length) - page.viewport)) }

    /// Where the page is right now, in pixels.
    var offset: Int {
        let part = glide > 0 ? min(1, max(0, (now - startedAt) / glide)) : 1
        return Int((from + (to - from) * (1 - (1 - part) * (1 - part))).rounded())
    }

    func move(to target: Double, beyondTheEnd: Bool = false) {
        (from, startedAt) = (Double(offset), now)
        to = beyondTheEnd ? target : min(end, max(0, target))
    }

    private func load() {
        guard let loaded, loaded < page.length, offset >= Int(end) else { return reachedEndAt = nil }
        guard let since = reachedEndAt else { return reachedEndAt = now }
        if now - since >= 0.5 { self.loaded = min(page.length, loaded + page.viewport * 2); reachedEndAt = nil }
    }

    private func picture() -> CGImage {
        let frame = page.frame(at: offset, moment: isPlaying ? Int(now * 1000) : 0)
        guard !covers.isEmpty else { return frame }
        return ScrollPage.draw(width: frame.width, height: frame.height) { context in
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(frame.height))
            context.scaleBy(x: 1, y: -1)
            context.draw(frame, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
            context.restoreGState()
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.1, blue: 0.3, alpha: 1))
            for cover in covers {
                context.fill(CGRect(x: (cover.frame.minX - area.minX) * scale, y: (cover.frame.minY - area.minY) * scale,
                                    width: cover.frame.width * scale, height: cover.frame.height * scale))
            }
        }
    }

    // MARK: - Time

    private var script: [(time: TimeInterval, action: () -> Void)] = []
    private var timers: [Int: (due: TimeInterval, interval: TimeInterval, action: () -> Void)] = [:]
    private var scrollReports: [Int: (CGFloat, CGFloat) -> Void] = [:]
    private var lastID = 0

    /// Has something happen a number of seconds from now.
    func after(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
        script.append((now + seconds, action))
        script.sort { $0.time < $1.time }
    }

    private func pass(_ seconds: TimeInterval) {
        let end = now + max(0, seconds)
        while true {
            let next = min(script.first?.time ?? .infinity, timers.values.map(\.due).min() ?? .infinity)
            guard next <= end else { break }
            now = max(now, next)
            load()
            while let first = script.first, first.time <= now { script.removeFirst().action() }
            for (id, timer) in timers where timer.due <= now {
                timers[id]?.due = now + timer.interval
                timer.action()
            }
        }
        now = end
        load()
    }

    /// Lets time pass: `seconds`, and until the capture has nothing left to do.
    func run(_ controller: ScrollCaptureController, for seconds: TimeInterval) async {
        let end = now + seconds
        while now < end {
            // What the capture does moves the clock on by itself.
            let before = now
            await controller.work?.value
            if now == before { pass(0.02) }
            await Task.yield()
        }
        await controller.work?.value
    }

    // MARK: - The user

    /// Two fingers on a trackpad: many small events, and the page follows them.
    func swipe(_ pixels: Int, after delay: TimeInterval, during seconds: TimeInterval) {
        let events = max(1, Int(seconds / 0.016))
        for event in 1...events {
            let part = Double(pixels) * Double(event) / Double(events) - Double(pixels) * Double(event - 1) / Double(events)
            after(delay + Double(event) * 0.016) { [self] in
                (from, to) = (min(end, max(0, to + part)), min(end, max(0, to + part)))
                scrollReports.values.forEach { $0(0, -part / scale) }
            }
        }
    }

    /// One notch of a mouse wheel: one event, and the page glides on after it.
    func turnWheel(_ pixels: Int, after delay: TimeInterval) {
        after(delay) { [self] in
            move(to: to + Double(pixels))
            scrollReports.values.forEach { $0(0, -CGFloat(pixels) / scale) }
        }
    }

    /// Pulls the page beyond its end; it springs back when let go.
    func pullPastTheEnd(by pixels: Int, after delay: TimeInterval) {
        after(delay) { [self] in
            move(to: end + Double(pixels), beyondTheEnd: true)
            scrollReports.values.forEach { $0(0, -CGFloat(pixels) / scale) }
        }
        after(delay + 0.3) { [self] in move(to: end) }
    }

    /// A window of another app over the lower half of the page.
    func cover(after delay: TimeInterval, for seconds: TimeInterval, layer: Int = 0, processID: pid_t = 99) {
        let frame = CGRect(x: area.minX - 50, y: area.midY, width: area.width + 100, height: area.height)
        let window = ScrollWindow(id: 900, processID: processID, layer: layer, frame: frame)
        after(delay) { [self] in covers.insert(window, at: 0) }
        after(delay + seconds) { [self] in covers.removeAll { $0 == window } }
    }

    // MARK: - What macshot sees and does

    var environment: ScrollCaptureEnvironment {
        ScrollCaptureEnvironment(
            grab: { [self] in looks += 1; return picture() },
            windows: { [self] in
                [ScrollWindow(id: 1, processID: getpid(), layer: 257, frame: CGRect(x: 0, y: 0, width: 4000, height: 4000))] + covers
                    + (isOnAnotherSpace ? [] : [ScrollWindow(id: Self.window, processID: Self.app, frame: area.insetBy(dx: -60, dy: -60))])
            },
            pointer: { [self] in pointer },
            movePointer: { [self] in pointer = $0 },
            scroll: { [self] amount, unit, _, point in
                let isCovered = covers.contains { $0.layer == 0 && $0.frame.contains(point) }
                scrolls.append((amount, unit, isCovered || !covers.filter { $0.layer == 0 && $0.processID != Self.app }.isEmpty))
                guard units.contains(unit), !isCovered else { return }
                move(to: to + Double(amount) * pixelsPerPoint * (unit == .points ? 1 : 12))
            },
            watchScrolling: { [self] report in
                lastID += 1
                watching += 1
                let id = lastID
                scrollReports[id] = report
                return { [self] in scrollReports[id] = nil; watching -= 1 }
            },
            isActive: { [self] in activated.last == $0 },
            activate: { [self] in activated.append($0) },
            access: { [self] in access },
            requestAccess: { [self] in askedForAccess += 1 },
            now: { [self] in now },
            sleep: { [self] seconds in
                pass(seconds)
                await Task.yield()
            },
            every: { [self] interval, action in
                lastID += 1
                watching += 1
                let id = lastID
                timers[id] = (now + interval, interval, action)
                return { [self] in timers[id] = nil; watching -= 1 }
            })
    }
}
