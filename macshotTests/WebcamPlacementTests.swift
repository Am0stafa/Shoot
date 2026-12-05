import Cocoa
import XCTest

final class WebcamPlacementTests: XCTestCase {
    func testResizeDoesNotJumpWhenGrabbingInsideTheBubble() {
        let bounds = NSRect(x: 0, y: 0, width: 1000, height: 500)
        for corner in [WebcamPosition.bottomLeft, .bottomRight, .topLeft, .topRight] {
            let frame = WebcamPlacement.cornerFrame(corner, size: 120, in: bounds)
            let direction = WebcamPlacement.handleDirection(for: frame, in: bounds)
            let mouse = NSPoint(x: frame.midX + 120 * 0.31 * direction.dx,
                                y: frame.midY + 120 * 0.31 * direction.dy)
            let gesture = WebcamPlacement.ResizeGesture(frame: frame, mouse: mouse, bounds: bounds)
            XCTAssertEqual(gesture.frame(at: mouse, in: bounds), frame)
            let moved = NSPoint(x: mouse.x + 20 * direction.dx, y: mouse.y + 20 * direction.dy)
            let resized = gesture.frame(at: moved, in: bounds)
            XCTAssertEqual(resized.width, 140, accuracy: 0.001)
            XCTAssertEqual(direction.dx > 0 ? resized.minX : resized.maxX, gesture.anchor.x)
            XCTAssertEqual(direction.dy > 0 ? resized.minY : resized.maxY, gesture.anchor.y)
        }
    }

    func testResizeAtAnEdgeKeepsTheOppositeCornerFixed() {
        let bounds = NSRect(x: 100, y: 200, width: 500, height: 300)
        let frame = NSRect(x: 250, y: 300, width: 120, height: 120)
        let mouse = NSPoint(x: 347.2, y: 322.8)
        let gesture = WebcamPlacement.ResizeGesture(frame: frame, mouse: mouse, bounds: bounds)
        let result = gesture.frame(at: NSPoint(x: 2000, y: -2000), in: bounds)
        XCTAssertEqual(result.minX, gesture.anchor.x)
        XCTAssertEqual(result.maxY, gesture.anchor.y)
        XCTAssertTrue(bounds.insetBy(dx: 12, dy: 12).contains(result))
    }

    // MARK: Refitting into the recorded area

    /// A selection with fractional edges, and the area a take records of it:
    /// whole pixels with even sides, here up to 1.7 pt smaller.
    private let selection = NSRect(x: 100.4, y: 200.4, width: 401.3, height: 301.3)
    private var recorded: NSRect {
        RecordingConfiguration.capturedRect(for: selection, displayBounds: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                            backingScale: 1) ?? .null
    }

    func testTheRecordedAreaIsSmallerThanTheSelection() {
        XCTAssertEqual(recorded, NSRect(x: 100, y: 202, width: 400, height: 300))
        XCTAssertLessThan(recorded.maxX, selection.maxX)
        XCTAssertGreaterThan(recorded.minY, selection.minY)
    }

    func testARefittedBubbleKeepsItsCornerSlot() {
        for corner in [WebcamPosition.bottomLeft, .bottomRight, .topLeft, .topRight] {
            let setup = WebcamPlacement.cornerFrame(corner, size: 120, in: selection)
            XCTAssertEqual(WebcamPlacement.refitted(setup, from: selection, to: recorded),
                           WebcamPlacement.cornerFrame(corner, size: 120, in: recorded), "\(corner)")
        }
    }

    func testARefittedFreeBubbleStaysInsideTheRecordedArea() {
        let inner = recorded.insetBy(dx: WebcamPlacement.padding, dy: WebcamPlacement.padding)
        // Dragged against the selection's right edge during setup.
        let atEdge = WebcamPlacement.clamped(NSRect(x: 1000, y: 300, width: 100, height: 100), to: selection)
        XCTAssertNil(WebcamPlacement.snapCorner(for: atEdge, in: selection, threshold: 0.5))
        XCTAssertGreaterThan(atEdge.maxX, inner.maxX, "the setup bounds let it past the recorded area's padding")
        let refitted = WebcamPlacement.refitted(atEdge, from: selection, to: recorded)
        XCTAssertTrue(inner.contains(refitted))
        XCTAssertEqual(refitted.width, atEdge.width)
        XCTAssertEqual(refitted.maxX, inner.maxX, accuracy: 1e-9)
        XCTAssertEqual(refitted.midY, atEdge.midY, accuracy: 1e-9)
        // Anywhere else it keeps its center.
        let free = NSRect(x: 250, y: 300, width: 100, height: 100)
        XCTAssertEqual(WebcamPlacement.refitted(free, from: selection, to: recorded), free)
    }
}
