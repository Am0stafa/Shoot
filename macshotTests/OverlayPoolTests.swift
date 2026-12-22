import Cocoa
import XCTest

/// An overlay made for one arrangement of the displays must not come up in the
/// next: it would cover the wrong display, or part of two (#522).
@MainActor
final class OverlayPoolTests: XCTestCase {

    /// A display that can be moved. AppKit may keep the object through a
    /// change and give it a new frame, or replace it though nothing changed.
    private final class Display: NSScreen {
        var place: NSRect
        init(_ place: NSRect) {
            self.place = place
            super.init()
        }
        override var frame: NSRect { place }
        override var backingScaleFactor: CGFloat { 2 }
    }

    private let builtIn = Display(NSRect(x: 0, y: 0, width: 1440, height: 900))
    private let external = Display(NSRect(x: 1440, y: 0, width: 1920, height: 1080))
    private var connected: [NSScreen] = []
    private var pool: OverlayPool!

    override func setUp() async throws {
        _ = NSApplication.shared
        connected = [builtIn, external]
        pool = OverlayPool()
        pool.connectedScreens = { [unowned self] in connected }
        pool.makeOverlay = { OverlayWindowController(screen: $0) }  // never put on screen
        pool.rebuild()
    }

    override func tearDown() async throws {
        pool.tearDown()
    }

    private func window(of overlay: OverlayWindowController) throws -> NSWindow {
        try XCTUnwrap(NSApp.windows.first { $0.windowNumber == Int(overlay.windowNumber) })
    }

    private func assertOverlaysFit(file: StaticString = #filePath, line: UInt = #line) throws {
        for screen in connected {
            let overlay = pool.overlay(for: screen)
            XCTAssertEqual(try window(of: overlay).frame, screen.frame, file: file, line: line)
            XCTAssertTrue(overlay.screen === screen, "captures are matched to it", file: file, line: line)
        }
        XCTAssertEqual(pool.count, connected.count, "one per display", file: file, line: line)
    }

    func testOverlaysAreKeptForTheNextCapture() throws {
        let overlays = connected.map(pool.overlay(for:))
        try assertOverlaysFit()
        XCTAssertTrue(zip(overlays, connected.map(pool.overlay(for:))).allSatisfy { $0 === $1 })
    }

    func testARearrangedDisplayGetsAnOverlayWhereItIsNow() throws {
        external.place.origin = NSPoint(x: -1920, y: -90)
        try assertOverlaysFit()
    }

    /// The other display became the main one, at the origin.
    func testDisplaysThatChangePlacesDoNotChangeOverlays() throws {
        builtIn.place.origin = NSPoint(x: 1920, y: 0)
        external.place.origin = .zero
        try assertOverlaysFit()
    }

    func testANewResolutionGetsAnOverlayOfItsSize() throws {
        builtIn.place.size = NSSize(width: 1728, height: 1117)
        external.place.origin.x = 1728
        try assertOverlaysFit()
    }

    func testAPluggedInDisplayGetsAnOverlay() throws {
        connected.append(Display(NSRect(x: -1024, y: 0, width: 1024, height: 768)))
        try assertOverlaysFit()
    }

    func testAnUnpluggedDisplayLeavesNoOverlayBehind() throws {
        connected = [builtIn]
        builtIn.place.size = NSSize(width: 1728, height: 1117)
        try assertOverlaysFit()
    }

    /// After sleep, for one: the overlay is as good as new, but a capture
    /// comes with the new object.
    func testANewObjectForTheSameDisplayKeepsItsOverlay() throws {
        let overlay = pool.overlay(for: builtIn)
        connected = [Display(builtIn.place), Display(external.place)]
        XCTAssertTrue(pool.overlay(for: connected[0]) === overlay)
        try assertOverlaysFit()
    }

    /// What a capture asks about the overlays it has up when displays change.
    func testAnOverlayIsOutOfPlaceOnceItsDisplayIsGone() {
        let overlays = connected.map(pool.overlay(for:))
        XCTAssertTrue(overlays.allSatisfy(pool.isInPlace))
        connected = [builtIn, Display(NSRect(x: -1024, y: 0, width: 1024, height: 768))]
        XCTAssertEqual(overlays.map(pool.isInPlace), [true, false])
    }

    /// AppKit asks this when a window comes up. An overlay it moved, below the
    /// menu bar say, would be made anew for every capture.
    func testComingUpLeavesAnOverlayInPlace() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let overlay = OverlayWindowController(screen: screen)
        defer { overlay.tearDown() }
        let window = try window(of: overlay)
        window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        XCTAssertTrue(overlay.covers(screen.frame))
    }

    /// macOS moves windows off a display that goes away.
    func testAnOverlayThatWasMovedIsNotUsed() throws {
        try window(of: pool.overlay(for: external)).setFrameOrigin(NSPoint(x: 200, y: 100))
        try assertOverlaysFit()
    }
}
