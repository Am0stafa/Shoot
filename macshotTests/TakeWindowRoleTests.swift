import AppKit
import XCTest

/// Which of macshot's own windows a recording can show, and how one opens in
/// the middle of a recording. The windows are real, but outside every display.
@MainActor
final class TakeWindowRoleTests: XCTestCase {
    private static let nowhere = NSPoint(x: -20_000, y: -20_000)

    private func panel(_ role: TakeWindowRole? = nil) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: Self.nowhere, size: NSSize(width: 4, height: 4)),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        if let role { panel.takeRole = role }
        addTeardownBlock { await panel.close() }
        return panel
    }

    private func shownPanel(_ role: TakeWindowRole? = nil) throws -> NSPanel {
        let panel = panel(role)
        panel.orderFrontRegardless()
        try XCTSkipUnless(panel.isVisible && panel.windowNumber > 0, "windows can't be shown in this environment")
        return panel
    }

    private func leftOut(_ windows: [NSWindow?], hidesPreviewsAndPins: Bool) -> Set<CGWindowID> {
        Set(TakeWindowRole.leftOutWindows(among: windows.compactMap { $0 }, hidesPreviewsAndPins: hidesPreviewsAndPins)
            .map { CGWindowID($0.windowNumber) })
    }

    private func ids(_ windows: NSWindow?...) -> Set<CGWindowID> {
        Set(windows.compactMap { $0.map { CGWindowID($0.windowNumber) } })
    }

    // MARK: - Roles

    func testTheControlsOfATakeAreNeverRecorded() throws {
        _ = try shownPanel()
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let hud = RecordingHUDPanel()
        hud.setFrameOrigin(Self.nowhere)
        hud.orderFrontRegardless()
        // Without an area to mark it draws nothing.
        let border = SelectionBorderOverlay(screen: screen)
        border.orderFrontRegardless()
        defer {
            hud.close()
            border.close()
        }
        let hint = try XCTUnwrap(hud.childWindows?.first)
        XCTAssertEqual(leftOut([hud, hint, border], hidesPreviewsAndPins: false), ids(hud, hint, border))
    }

    func testTheSpeakerNotesAreNeverRecorded() throws {
        _ = try shownPanel()
        let notes = SpeakerNotesPanel(frame: NSRect(origin: Self.nowhere, size: SpeakerNotesPlacement.usualSize))
        notes.orderFrontRegardless()
        defer { notes.close() }
        XCTAssertEqual(leftOut([notes], hidesPreviewsAndPins: false), ids(notes))
        XCTAssertEqual(notes.sharingType, .none, "other apps are asked to leave them out too")
    }

    func testPreviewsAndPinsAreTheUsersChoice() throws {
        _ = try shownPanel()
        let image = ImageProbe.solidImage()
        var pinned: NSWindow?
        let pin = PinWindowController(image: image)
        pin.show {
            $0.setFrameOrigin(Self.nowhere)
            $0.orderFrontRegardless()
            pinned = $0
        }
        // Slides in from outside the screen, which takes an event loop.
        let screen = try XCTUnwrap(NSScreen.preferred)
        let preview = FloatingThumbnailController(image: image)
        preview.show(at: NSPoint(x: screen.visibleFrame.maxX, y: screen.visibleFrame.minY), corner: .bottomRight)
        defer {
            pin.close()
            preview.dismiss()
        }
        let previewID = try XCTUnwrap(preview.windowNumber)
        let windows = NSApplication.shared.windows
        let hidden = leftOut(windows, hidesPreviewsAndPins: true)
        XCTAssertTrue(hidden.isSuperset(of: ids(pinned).union([previewID])))
        let shown = leftOut(windows, hidesPreviewsAndPins: false)
        XCTAssertTrue(shown.isDisjoint(with: ids(pinned).union([previewID])))
    }

    func testAnyOtherWindowIsRecorded() throws {
        XCTAssertEqual(leftOut([try shownPanel()], hidesPreviewsAndPins: true), [])
    }

    func testAPopoverIsWhatItsWindowIs() throws {
        let notes = try shownPanel(.never)
        let popover = try shownPanel()
        notes.addChildWindow(popover, ordered: .above)
        XCTAssertEqual(leftOut([notes, popover], hidesPreviewsAndPins: false), ids(notes, popover))
        popover.takeRole = .ordinary
        XCTAssertEqual(leftOut([notes, popover], hidesPreviewsAndPins: false), ids(notes), "unless it says otherwise")
    }

    /// A filter would have to name it, and there is nothing to name.
    func testAWindowThatIsNotOnScreenNeedsNothing() throws {
        let notes = try shownPanel(.never)
        notes.orderOut(nil)
        XCTAssertEqual(leftOut([notes, panel(.never)], hidesPreviewsAndPins: true), [])
    }

    // MARK: - Opening during a take

    /// A take that answers when the test lets it.
    @MainActor
    private final class Take {
        private(set) var asked: [Set<CGWindowID>] = []
        private var waiting: [CheckedContinuation<Bool, Never>] = []

        func leaveOut(_ windows: Set<CGWindowID>) async -> Bool {
            asked.append(windows)
            return await withCheckedContinuation { waiting.append($0) }
        }

        func answer(_ isLeftOut: Bool) {
            waiting.forEach { $0.resume(returning: isLeftOut) }
            waiting = []
        }
    }

    private let take = Take()

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return XCTFail("not in time: \(what)", file: file, line: line)
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testAWindowIsInvisibleUntilTheTakeLeavesItOut() async throws {
        let presenter = LeftOutWindowPresenter()
        let notes = try shownPanel(.never)
        notes.orderOut(nil)
        presenter.show(notes, leavingOut: take.leaveOut)
        XCTAssertTrue(notes.isVisible, "a filter can only name it now")
        XCTAssertEqual(notes.alphaValue, 0)
        await waitUntil("the take is asked") { !take.asked.isEmpty }
        XCTAssertEqual(take.asked, [ids(notes)])
        XCTAssertEqual(notes.alphaValue, 0)

        take.answer(true)
        await waitUntil("it is shown") { notes.alphaValue == 1 }
        XCTAssertTrue(notes.isVisible)
        presenter.takeEnded()
        XCTAssertTrue(notes.isVisible)
    }

    func testAWindowThatCannotBeLeftOutOpensAfterTheTake() async throws {
        let presenter = LeftOutWindowPresenter()
        let pin = try shownPanel(.previewOrPin)
        presenter.show(pin, leavingOut: take.leaveOut)
        await waitUntil("the take is asked") { !take.asked.isEmpty }
        take.answer(false)
        await waitUntil("it is gone") { !pin.isVisible }

        presenter.takeEnded()
        XCTAssertTrue(pin.isVisible)
        XCTAssertEqual(pin.alphaValue, 1)
        pin.orderOut(nil)
        presenter.takeEnded()
        XCTAssertFalse(pin.isVisible, "closed since: the next take doesn't bring it back")
    }

    /// Asked for twice in a row, it must not stay invisible.
    func testAWindowClosedAndOpenedAgainWhileItWaits() async throws {
        let presenter = LeftOutWindowPresenter()
        let notes = try shownPanel(.never)
        presenter.show(notes, leavingOut: take.leaveOut)
        notes.orderOut(nil)
        presenter.show(notes, leavingOut: take.leaveOut)
        await waitUntil("the take is asked") { take.asked.count == 2 }
        take.answer(true)
        await waitUntil("it is shown") { notes.isVisible && notes.alphaValue == 1 }
    }

    func testAWindowClosedWhileItWaitsStaysClosed() async throws {
        let presenter = LeftOutWindowPresenter()
        let notes = try shownPanel(.never)
        presenter.show(notes, leavingOut: take.leaveOut)
        await waitUntil("the take is asked") { !take.asked.isEmpty }
        notes.orderOut(nil)
        take.answer(false)
        await waitUntil("the answer is in") { notes.alphaValue == 1 }
        presenter.takeEnded()
        XCTAssertFalse(notes.isVisible)
    }

    func testWithoutATakeAWindowSimplyOpens() throws {
        let notes = try shownPanel(.never)
        notes.orderOut(nil)
        LeftOutWindowPresenter().show(notes, leavingOut: nil)
        XCTAssertTrue(notes.isVisible)
        XCTAssertEqual(notes.alphaValue, 1)
    }
}
