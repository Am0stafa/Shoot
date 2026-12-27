import Cocoa
import XCTest

/// Whole scroll captures on a simulated page (`SimulatedPage`): what the image
/// shows at the end, and what the user is told on the way.
@MainActor
final class ScrollCaptureControllerTests: XCTestCase {

    private final class Capture {
        let mac: SimulatedPage
        let controller: ScrollCaptureController
        var messages: [ScrollCaptureStatus.Message?] = []
        var images: [NSImage?] = []

        init(_ page: ScrollPage, settings: ScrollCaptureSettings = ScrollCaptureSettings(), prepare: (SimulatedPage) -> Void = { _ in }) throws {
            mac = try SimulatedPage(page)
            prepare(mac)
            controller = ScrollCaptureController(captureRect: mac.captureRect, screen: mac.screen, environment: mac.environment, settings: settings)
            controller.onStatus = { [unowned self] status in
                if messages.last != .some(status.message) { messages.append(status.message) }
            }
            controller.onSessionDone = { [unowned self] in images.append($0) }
        }

        var image: CGImage? { (images.last ?? nil)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        var length: Int { Int(controller.status.pixelSize.height) }

        /// The capture with whatever the user does meanwhile, then Done unless it ended by itself.
        func run(for seconds: TimeInterval) async {
            await controller.startSession()
            await mac.run(controller, for: seconds)
            await stop()
        }

        func stop() async {
            controller.stopSession()
            await controller.work?.value
        }

        /// The image is taken apart off the main thread.
        func undo() async throws {
            let before = length
            controller.undoLastPart()
            for _ in 0..<3000 where length == before { try await Task.sleep(nanoseconds: 1_000_000) }
        }
    }

    private let auto = ScrollCaptureSettings(startsAutoScroll: true)

    /// Small, and still with some lines of text on the screen: whole captures take a while in a debug build.
    private func smallPage(_ length: Int, header: Int = 0, banner: Int = 0) -> ScrollPage {
        ScrollPage(width: 160, viewport: 140, length: length, header: header, banner: banner)
    }

    /// The image shows the page from its top to `length`, once, with a banner
    /// at the very end and nowhere else.
    private func assertShows(_ capture: Capture, to length: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        let page = capture.mac.page
        XCTAssertEqual(capture.images.count, 1, "delivered once \(message)", file: file, line: line)
        let image = try XCTUnwrap(capture.image, message, file: file, line: line)
        XCTAssertEqual(image.height, length, message, file: file, line: line)
        assertSamePixels(image, page.whole(), rows: page.header..<min(image.height, length - page.banner), message, file: file, line: line)
        if page.banner > 0 {
            let banner = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: image.height - page.banner, width: image.width, height: page.banner)))
            let expected = try XCTUnwrap(page.frame(at: 0).cropping(to: CGRect(x: 0, y: page.viewport - page.banner, width: page.width, height: page.banner)))
            assertSamePixels(banner, expected, rows: 0..<page.banner, "banner \(message)", file: file, line: line)
        }
    }

    // MARK: - Auto Scroll

    /// Long pages are captured to their very end at every speed, whatever is
    /// pinned to them, and the capture ends there by itself.
    func testAutoScrollCapturesAPageToItsEnd() async throws {
        let page = smallPage(437, header: 20, banner: 24)
        for speed in 1...4 {
            let capture = try Capture(page, settings: ScrollCaptureSettings(startsAutoScroll: true, speed: speed))
            await capture.run(for: 1)
            XCTAssertEqual(capture.controller.ending, .endOfPage, "speed \(speed)")
            try assertShows(capture, to: page.length, "speed \(speed)")
            XCTAssertFalse(capture.mac.scrolls.contains { $0.amount < 0 }, "speed \(speed) went back")
            XCTAssertEqual(capture.messages, [nil], "speed \(speed)")
            XCTAssertEqual(capture.mac.watching, 0)
        }
    }

    /// Something on the page plays all the time, so it never comes to rest. The
    /// capture still goes on at a steady pace.
    func testAPageThatNeverRestsIsCapturedToItsEnd() async throws {
        let page = ScrollPage(width: 200, viewport: 150, length: 600, video: CGRect(x: 32, y: 200, width: 96, height: 64))
        let capture = try Capture(page, settings: auto) { $0.isPlaying = true }
        let start = capture.mac.now
        await capture.run(for: 1)
        XCTAssertEqual(capture.controller.ending, .endOfPage)
        XCTAssertEqual(capture.image?.height, page.length)
        let steps = capture.mac.scrolls.count
        XCTAssertLessThan(capture.mac.now - start, 4 + Double(steps) * 1.5, "\(steps) steps")
    }

    /// A video that fills most of the window leaves a line or two to go by.
    func testAPageWithALargeVideoIsCapturedToItsEnd() async throws {
        let page = ScrollPage(width: 240, viewport: 200, length: 800, video: CGRect(x: 16, y: 240, width: 208, height: 144))
        for speed in [1, 4] {
            let capture = try Capture(page, settings: ScrollCaptureSettings(startsAutoScroll: true, speed: speed)) { $0.isPlaying = true }
            await capture.run(for: 1)
            XCTAssertEqual(capture.controller.ending, .endOfPage, "speed \(speed)")
            XCTAssertEqual(capture.messages, [nil], "speed \(speed)")
            let image = try XCTUnwrap(capture.image)
            XCTAssertEqual(image.height, page.length, "speed \(speed)")
            for rows in [0..<240, 384..<800] where image.height == page.length {
                assertSamePixels(image, page.whole(), rows: rows, "speed \(speed)")
            }
        }
    }

    /// A page that loads more when its end is reached isn't at its end yet.
    func testAPageThatLoadsMoreGoesOn() async throws {
        let page = smallPage(700)
        let capture = try Capture(page, settings: auto) { $0.loaded = 300 }
        await capture.run(for: 1)
        XCTAssertEqual(capture.controller.ending, .endOfPage)
        try assertShows(capture, to: page.length)
    }

    /// Some apps react to the lines of a mouse wheel only.
    func testAutoScrollFindsOutWhatAnAppReactsTo() async throws {
        let page = smallPage(500)
        let capture = try Capture(page, settings: auto) { $0.units = [.lines] }
        await capture.run(for: 1)
        XCTAssertEqual(capture.controller.ending, .endOfPage)
        try assertShows(capture, to: page.length)
    }

    /// Nothing moves whatever is sent: the user is told, and the capture stays
    /// open for their own scrolling.
    func testAPageThatCannotBeScrolledIsLeftToTheUser() async throws {
        let page = smallPage(500)
        let capture = try Capture(page, settings: auto) { $0.units = [] }
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 20)
        XCTAssertEqual(capture.controller.status.message, .cannotScroll)
        XCTAssertFalse(capture.controller.status.isAutoScrolling)
        XCTAssertTrue(capture.controller.isActive)
        XCTAssertLessThanOrEqual(capture.mac.scrolls.count, 6, "it gives up soon")
        XCTAssertTrue(capture.images.isEmpty)

        capture.mac.swipe(160, after: 0.1, during: 0.6)
        await capture.mac.run(capture.controller, for: 1)
        XCTAssertNil(capture.controller.status.message, "gone once the user scrolls")
        await capture.stop()
        try assertShows(capture, to: 160 + page.viewport)
    }

    /// Without the permission to control other apps only Auto Scroll is missing.
    func testWithoutPermissionTheUserScrolls() async throws {
        let page = smallPage(500)
        for access in [ScrollCaptureAccess.missing, .partial] {
            let capture = try Capture(page, settings: auto) { $0.access = access; $0.units = [] }
            await capture.controller.startSession()
            await capture.mac.run(capture.controller, for: 10)
            XCTAssertEqual(capture.controller.status.message, .needsPermission, "\(access)")
            XCTAssertEqual(capture.mac.scrolls.isEmpty, access == .missing, "\(access)")
            XCTAssertEqual(capture.mac.askedForAccess, 0, "macOS asks only when the user turns Auto Scroll on")
            if access == .missing {
                capture.controller.toggleAutoScroll()
                XCTAssertEqual(capture.mac.askedForAccess, 1)
            }
            capture.mac.swipe(90, after: 0.1, during: 0.4)
            await capture.mac.run(capture.controller, for: 1)
            await capture.stop()
            try assertShows(capture, to: 90 + page.viewport, "\(access)")
        }
    }

    /// A pointer on the page would hover what scrolls under it.
    func testAutoScrollPutsThePointerOnTheBar() async throws {
        let page = smallPage(340)
        for (startsOnThePage, moves) in [(true, true), (false, false)] {
            let capture = try Capture(page, settings: auto) { mac in
                mac.pointer = startsOnThePage ? CGPoint(x: mac.area.midX, y: mac.area.midY) : CGPoint(x: 3000, y: 20)
            }
            let hud = NSRect(x: capture.mac.captureRect.minX, y: capture.mac.captureRect.minY - 46, width: 320, height: 36)
            capture.controller.hudFrame = { hud }
            let before = capture.mac.pointer
            await capture.run(for: 1)
            let onTheBar = ScrollCaptureController.fromTopLeft(hud, screenHeight: capture.mac.screen.frame.height).contains(capture.mac.pointer)
            XCTAssertEqual(onTheBar, moves)
            XCTAssertEqual(capture.mac.pointer == before, !moves)
            try assertShows(capture, to: page.length)
        }
    }

    // MARK: - Another window over the page

    /// Nothing is captured and nothing is scrolled while another app's window is
    /// over the page. Both go on by themselves once it is gone.
    func testAWindowOverThePagePausesAutoScroll() async throws {
        let page = smallPage(700, header: 20)
        let capture = try Capture(page, settings: auto) { $0.cover(after: 2, for: 5) }
        await capture.run(for: 8)
        XCTAssertEqual(capture.messages, [nil, .covered, nil])
        XCTAssertFalse(capture.mac.scrolls.contains(where: \.wasCovered), "scrolled the other window")
        XCTAssertEqual(capture.controller.ending, .endOfPage)
        try assertShows(capture, to: page.length)
    }

    func testAWindowOverThePagePausesTheUsersScrolling() async throws {
        let page = smallPage(500)
        let capture = try Capture(page)
        capture.mac.swipe(100, after: 1, during: 0.4)
        // The page is behind the other window, but its app scrolls on: what
        // passes meanwhile isn't lost, because the user goes back to it.
        capture.mac.cover(after: 2, for: 1.5)
        capture.mac.swipe(60, after: 2.2, during: 0.4)
        capture.mac.swipe(80, after: 4, during: 0.4)
        await capture.run(for: 6)
        XCTAssertEqual(capture.messages.compactMap { $0 }, [.covered])
        try assertShows(capture, to: 240 + page.viewport)
    }

    /// Notifications, menus, macshot's panels and windows of the page's own app
    /// don't count. They are the picture the user selected, or gone in a moment.
    func testWhatBelongsToThePageOrFloatsDoesNotPause() async throws {
        let page = smallPage(500)
        for (layer, process) in [(25, 99), (0, SimulatedPage.app), (0, getpid())] as [(Int, pid_t)] {
            let capture = try Capture(page)
            capture.mac.cover(after: 1, for: 1, layer: layer, processID: process)
            capture.mac.swipe(80, after: 3, during: 0.4)
            await capture.run(for: 4)
            XCTAssertEqual(capture.messages, [nil], "layer \(layer), process \(process)")
        }
    }

    /// The first frame waits too: a window that comes up just then isn't the page.
    func testTheFirstFrameIsThePage() async throws {
        let page = smallPage(500)
        // The page's app is activated first, which takes until then.
        let capture = try Capture(page) { mac in mac.cover(after: 0.001, for: 2) }
        capture.mac.swipe(80, after: 4, during: 0.4)
        await capture.run(for: 6)
        try assertShows(capture, to: 80 + page.viewport)
    }

    // MARK: - The user scrolls

    /// Creeping along moves less between two frames than a strip needs. That
    /// isn't a failure, however long it goes on.
    func testSlowScrollingIsCapturedCompletely() async throws {
        let page = smallPage(500, header: 20)
        let capture = try Capture(page)
        capture.mac.swipe(29, after: 0.5, during: 3)
        await capture.run(for: 6)
        XCTAssertEqual(capture.messages, [nil])
        try assertShows(capture, to: 29 + page.viewport)
    }

    /// A wheel sends one event per notch and the page glides on after it.
    func testAWheelIsCapturedCompletely() async throws {
        let page = smallPage(800, banner: 24)
        let capture = try Capture(page) { $0.glide = 0.35 }
        for notch in 0..<5 { capture.mac.turnWheel(80, after: 0.5 + Double(notch) * 0.5) }
        await capture.run(for: 6)
        try assertShows(capture, to: 400 + page.viewport)
    }

    /// Done right after the last bit of scrolling, before the page was looked at again.
    func testDoneTakesTheLastRowsAlong() async throws {
        let page = smallPage(500)
        let capture = try Capture(page) { $0.glide = 0 }
        capture.mac.swipe(100, after: 0.5, during: 0.3)
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 1.5)
        capture.mac.move(to: 112)
        await capture.stop()
        try assertShows(capture, to: 112 + page.viewport)
    }

    /// Pulled past its end, a page shows what isn't part of it.
    func testWhatShowsBeyondTheEndIsNotKept() async throws {
        let page = smallPage(340)
        let capture = try Capture(page) { $0.glide = 0.1 }
        capture.mac.swipe(260, after: 0.5, during: 1)
        capture.mac.pullPastTheEnd(by: 45, after: 1.6)
        await capture.run(for: 4)
        try assertShows(capture, to: page.length)
    }

    /// Neither when Done comes while it is still on its way back.
    func testDoneRightAfterAPullKeepsNothingBeyondTheEnd() async throws {
        let page = smallPage(340)
        for pressedAfter in [0.05, 0.25, 0.45] {
            let capture = try Capture(page) { $0.glide = 0.1 }
            capture.mac.swipe(260, after: 0.5, during: 1)
            await capture.controller.startSession()
            await capture.mac.run(capture.controller, for: 2)
            // Not `run`, which waits until the capture has nothing left to do.
            capture.mac.pullPastTheEnd(by: 45, after: 0)
            capture.mac.after(pressedAfter) { capture.controller.stopSession() }
            await capture.mac.run(capture.controller, for: 2)
            try assertShows(capture, to: page.length, "Done after \(pressedAfter) s")
        }
    }

    /// Back up and then on a little: what is below was taken for something from beyond the end.
    func testGoingBackKeepsWhatWasCaptured() async throws {
        let page = smallPage(700)
        let capture = try Capture(page)
        capture.mac.swipe(300, after: 0.5, during: 1.5)
        capture.mac.swipe(-90, after: 3.5, during: 0.6)
        capture.mac.swipe(40, after: 4.2, during: 0.3)
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 7)
        XCTAssertEqual(capture.length, 300 + page.viewport)
        await capture.stop()
        try assertShows(capture, to: 300 + page.viewport)

        // Done while it is back up there.
        let other = try Capture(page)
        other.mac.swipe(300, after: 0.5, during: 1.5)
        other.mac.swipe(-60, after: 3.5, during: 0.4)
        await other.controller.startSession()
        await other.mac.run(other.controller, for: 3.4)
        other.mac.after(0.65) { other.controller.stopSession() }
        await other.mac.run(other.controller, for: 2)
        try assertShows(other, to: 300 + page.viewport)

        // Once something new has been added, the end of the page is its end again.
        let third = try Capture(smallPage(440))
        third.mac.swipe(200, after: 0.5, during: 1)
        third.mac.swipe(-60, after: 2.5, during: 0.4)
        third.mac.swipe(160, after: 3.5, during: 0.8)
        third.mac.pullPastTheEnd(by: 45, after: 4.4)
        await third.run(for: 8)
        try assertShows(third, to: 440)
    }

    /// Something plays, so the page never rests, and the wait for that skipped what went by.
    func testAPageThatNeverRestsBeginsWhereItWasBeforeItWasScrolled() async throws {
        let page = ScrollPage(width: 200, viewport: 150, length: 900, video: CGRect(x: 32, y: 30, width: 96, height: 50))
        let capture = try Capture(page) { $0.isPlaying = true }
        capture.mac.swipe(400, after: 0.4, during: 2.4)
        await capture.run(for: 5)
        let image = try XCTUnwrap(capture.image)
        XCTAssertEqual(image.height, 400 + page.viewport)
        for rows in [0..<30, 80..<image.height] { assertSamePixels(image, page.whole(), rows: rows, "rows \(rows)") }
    }

    /// Arrow keys and the scroller send no scroll events. The image was the first screen then.
    func testAPageMovedWithoutScrollEventsIsCaptured() async throws {
        let page = smallPage(900)
        let capture = try Capture(page) { $0.glide = 0.1 }
        for press in 0..<24 { capture.mac.after(1 + Double(press) * 0.1) { [mac = capture.mac] in mac.move(to: Double(20 * (press + 1))) } }
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 6)
        XCTAssertEqual(capture.messages, [nil])
        // Up again, with the same keys: nothing says that this isn't a page springing back.
        for press in 1...3 { capture.mac.after(Double(press) * 0.1) { [mac = capture.mac] in mac.move(to: Double(480 - 20 * press)) } }
        await capture.mac.run(capture.controller, for: 4)
        await capture.stop()
        try assertShows(capture, to: 480 + page.viewport)
    }

    /// Page Down goes further than a frame shows. The bar says so without waiting for a scroll event.
    func testAJumpWithoutScrollEventsIsNamed() async throws {
        let page = smallPage(1500)
        let capture = try Capture(page) { $0.glide = 0.1 }
        capture.mac.after(1) { [mac = capture.mac] in mac.move(to: 400) }
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 4)
        XCTAssertEqual(capture.controller.status.message, .lost)
        capture.mac.after(0) { [mac = capture.mac] in mac.move(to: 60) }
        await capture.mac.run(capture.controller, for: 3)
        XCTAssertNil(capture.controller.status.message)
        await capture.stop()
        try assertShows(capture, to: 60 + page.viewport)
    }

    /// Nobody scrolls: a video alone is no reason to look twenty times a second, nor to say that the page is lost.
    func testAPageThatOnlyPlaysSomethingIsLeftAlone() async throws {
        for video in [CGRect(x: 32, y: 30, width: 96, height: 50), CGRect(x: 0, y: 0, width: 200, height: 146)] {
            let page = ScrollPage(width: 200, viewport: 150, length: 900, video: video)
            let capture = try Capture(page) { $0.isPlaying = true }
            await capture.controller.startSession()
            let looks = capture.mac.looks
            await capture.mac.run(capture.controller, for: 10)
            XCTAssertLessThanOrEqual(capture.mac.looks - looks, 21, "\(video)")
            XCTAssertEqual(capture.messages, [nil], "\(video)")
            await capture.stop()
            XCTAssertEqual(capture.image?.height, page.viewport, "\(video)")
        }
    }

    /// The page went further at once than a frame shows. Nothing is glued on;
    /// the user is told to go back, and then the capture goes on without a gap.
    func testAPageThatMovedTooFarIsNamedAndCaughtUpWith() async throws {
        let page = smallPage(900)
        let capture = try Capture(page) { $0.glide = 0 }
        capture.mac.swipe(60, after: 0.5, during: 0.4)
        capture.mac.turnWheel(300, after: 1.5)
        capture.mac.swipe(20, after: 1.6, during: 0.6)
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 3)
        XCTAssertEqual(capture.controller.status.message, .lost)
        // The last few rows of a scroll are added once the page has moved on from them.
        XCTAssertTrue((50...60).contains(capture.length - page.viewport), "\(capture.length)")
        capture.mac.swipe(-320, after: 0.1, during: 1.6)
        capture.mac.swipe(200, after: 2.6, during: 1.6)
        await capture.mac.run(capture.controller, for: 5)
        XCTAssertNil(capture.controller.status.message)
        await capture.stop()
        try assertShows(capture, to: 260 + page.viewport)
    }

    // MARK: - The longest image

    /// The user hears about the limit before it is reached. There the capture
    /// ends by itself and keeps everything.
    func testTheLimitIsAnnouncedAndKeepsEverything() async throws {
        let page = smallPage(1500, banner: 24)
        let capture = try Capture(page, settings: ScrollCaptureSettings(startsAutoScroll: true, maximumLength: 500))
        await capture.run(for: 1)
        XCTAssertEqual(capture.messages, [nil, .nearLimit])
        guard case .limit(let limit) = capture.controller.ending else { return XCTFail("\(capture.controller.ending)") }
        XCTAssertTrue(limit.isSetting)
        let height = try XCTUnwrap(capture.image?.height)
        XCTAssertGreaterThanOrEqual(height, 500)
        try assertShows(capture, to: height)
    }

    // MARK: - Undo

    func testUndoTakesBackTheLastScrollAndGoesOn() async throws {
        let page = smallPage(500, banner: 24)
        let capture = try Capture(page)
        capture.mac.swipe(50, after: 0.5, during: 0.3)
        capture.mac.swipe(40, after: 2.5, during: 0.3)
        await capture.controller.startSession()
        XCTAssertFalse(capture.controller.status.canUndo)
        await capture.mac.run(capture.controller, for: 2)
        // The last few rows of a scroll are added together with the next ones.
        let first = capture.length
        XCTAssertTrue((44...50).contains(first - page.viewport), "\(first)")
        await capture.mac.run(capture.controller, for: 2)
        XCTAssertTrue((84...90).contains(capture.length - page.viewport), "\(capture.length)")
        XCTAssertTrue(capture.controller.status.canUndo)
        try await capture.undo()
        XCTAssertEqual(capture.length, first)
        capture.mac.swipe(60, after: 0.2, during: 0.4)
        await capture.mac.run(capture.controller, for: 2)
        await capture.stop()
        try assertShows(capture, to: 150 + page.viewport)
    }

    /// Auto Scroll would capture the same again at once.
    func testUndoStopsAutoScroll() async throws {
        let page = smallPage(2000)
        let capture = try Capture(page, settings: auto)
        capture.mac.after(2) { capture.controller.undoLastPart() }
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 6)
        XCTAssertFalse(capture.controller.status.isAutoScrolling)
        XCTAssertTrue(capture.controller.isActive)
        let length = capture.length
        await capture.mac.run(capture.controller, for: 3)
        XCTAssertEqual(capture.length, length)
        capture.controller.toggleAutoScroll()
        await capture.mac.run(capture.controller, for: 2)
        XCTAssertGreaterThan(capture.length, length)
        await capture.stop()
        try assertShows(capture, to: try XCTUnwrap(capture.image?.height))
    }

    // MARK: - Ending

    /// Every way out gives back what the capture watched, and reports at most once.
    func testEveryWayOutEndsTheCaptureForGood() async throws {
        let page = smallPage(900)
        enum WayOut: CaseIterable { case done, cancel, interrupt, interruptWithNothing }
        for way in WayOut.allCases {
            let capture = try Capture(page)
            await capture.controller.startSession()
            XCTAssertGreaterThan(capture.mac.watching, 0)
            if way != .interruptWithNothing {
                capture.mac.swipe(90, after: 0.2, during: 0.4)
                await capture.mac.run(capture.controller, for: 1.5)
            }
            for _ in 0..<2 {
                switch way {
                case .done: capture.controller.stopSession()
                case .cancel: capture.controller.cancelSession()
                case .interrupt, .interruptWithNothing: capture.controller.interruptSession()
                }
            }
            await capture.controller.work?.value
            XCTAssertEqual(capture.mac.watching, 0, "\(way)")
            XCTAssertFalse(capture.controller.isActive, "\(way)")
            let grabs = capture.mac.scrolls.count, length = capture.length
            capture.mac.swipe(90, after: 0.2, during: 0.4)
            await capture.mac.run(capture.controller, for: 1.5)
            XCTAssertEqual(capture.mac.scrolls.count, grabs)
            XCTAssertEqual(capture.length, length)
            switch way {
            case .done, .interrupt: try assertShows(capture, to: 90 + page.viewport, "\(way)")
            case .cancel: XCTAssertTrue(capture.images.isEmpty)
            case .interruptWithNothing: XCTAssertEqual(capture.images, [nil])
            }
        }
    }

    /// Escape during the wait for the first frame, with Auto Scroll about to start.
    func testACaptureCancelledBeforeItStartedNeverStarts() async throws {
        // Something plays at its top, so the wait for a frame at rest is a long one.
        let page = ScrollPage(width: 160, viewport: 140, length: 500, video: CGRect(x: 16, y: 16, width: 64, height: 48))
        let capture = try Capture(page, settings: auto) { $0.isPlaying = true }
        capture.mac.after(0.05) { capture.controller.cancelSession() }
        await capture.controller.startSession()
        await capture.mac.run(capture.controller, for: 3)
        XCTAssertTrue(capture.images.isEmpty)
        XCTAssertTrue(capture.mac.scrolls.isEmpty)
        XCTAssertEqual(capture.mac.watching, 0)
    }
}
