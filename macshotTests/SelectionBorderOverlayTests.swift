import Cocoa
import XCTest

/// The marker around the recorded area. macshot leaves it out of the
/// recording, but anyone watching a shared screen sees it.
@MainActor
final class SelectionBorderOverlayTests: XCTestCase {

    private let area = NSRect(x: 100, y: 100, width: 200, height: 150)

    private func makeMarker() throws -> SelectionBorderOverlay {
        guard let screen = NSScreen.preferred else { throw XCTSkip("no screen in this environment") }
        let marker = SelectionBorderOverlay(screen: screen)
        marker.isReleasedWhenClosed = false
        marker.setSelectionRect(area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
        return marker
    }

    /// How opaque the marker is around `point`, in the window.
    private func opacity(of marker: SelectionBorderOverlay, at point: NSPoint) throws -> CGFloat {
        let view = try XCTUnwrap(marker.contentView)
        let probe = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: probe))
        view.cacheDisplay(in: probe, to: bitmap)
        return try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)).alphaComponent
    }

    private var inside: NSPoint { NSPoint(x: area.midX, y: area.midY) }
    private var outside: NSPoint { NSPoint(x: area.maxX + 40, y: area.midY) }
    /// The border is drawn just outside the area.
    private var edge: NSPoint { NSPoint(x: area.midX, y: area.maxY + 1) }

    func testSetupAndTheCountdownDimEverythingOutsideTheArea() throws {
        let marker = try makeMarker()
        defer { marker.close() }
        try withDefaults(["disableSelectionOutsideShadow": nil]) {
            XCTAssertEqual(try opacity(of: marker, at: outside), OverlayView.selectionScrimAlpha, accuracy: 0.02)
            XCTAssertEqual(try opacity(of: marker, at: inside), 0, accuracy: 0.001, "never over what is recorded")
            XCTAssertGreaterThan(try opacity(of: marker, at: edge), 0.6)
        }
    }

    /// A take with "Hide recording controls" keeps only the border.
    func testWithTheControlsHiddenOnlyTheBorderStays() throws {
        let marker = try makeMarker()
        defer { marker.close() }
        try withDefaults(["disableSelectionOutsideShadow": nil]) {
            marker.dimsSurroundings = false
            XCTAssertEqual(try opacity(of: marker, at: outside), 0, accuracy: 0.001,
                           "a shared screen must not go dark for the whole take")
            XCTAssertEqual(try opacity(of: marker, at: inside), 0, accuracy: 0.001)
            XCTAssertGreaterThan(try opacity(of: marker, at: edge), 0.6, "the area stays marked")

            marker.dimsSurroundings = true
            XCTAssertEqual(try opacity(of: marker, at: outside), OverlayView.selectionScrimAlpha, accuracy: 0.02)
        }
    }
}
