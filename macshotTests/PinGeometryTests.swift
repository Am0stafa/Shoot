import AppKit
import XCTest

/// Where a pin goes when it is dragged, pulled at an edge or zoomed.
final class PinGeometryTests: XCTestCase {
    private let display = NSRect(x: 0, y: 70, width: 1440, height: 805)
    /// To the left of the main display and a bit higher.
    private let second = NSRect(x: -1920, y: 300, width: 1920, height: 1050)

    private func pin(_ size: NSSize = NSSize(width: 400, height: 200), at origin: NSPoint = NSPoint(x: 300, y: 300),
                     content: NSRect? = nil, scale: CGFloat = 1) -> PinGeometry {
        PinGeometry(imageSize: size, content: content, frame: NSRect(
            origin: origin, size: NSSize(width: size.width * scale, height: size.height * scale)))
    }

    private func assertEqual(_ a: NSRect, _ b: NSRect, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.0001, "\(a) is not \(b) \(message)", file: file, line: line)
        }
    }

    // MARK: - What a press takes hold of

    func testAPressNearAnEdgePullsAtItAndElsewhereMovesThePin() {
        let box = NSRect(x: 0, y: 0, width: 400, height: 200)
        func edges(_ x: CGFloat, _ y: CGFloat) -> PinEdges { PinEdges(at: NSPoint(x: x, y: y), of: box) }
        XCTAssertEqual(edges(200, 100), [])
        XCTAssertEqual(edges(9, 100), [])
        XCTAssertEqual(edges(3, 100), .left)
        XCTAssertEqual(edges(397, 100), .right)
        XCTAssertEqual(edges(200, 3), .bottom)
        XCTAssertEqual(edges(200, 197), .top)
        XCTAssertEqual(edges(2, 198), [.left, .top])
        XCTAssertEqual(edges(12, 198), [.left, .top], "the end of an edge belongs to the corner")
        XCTAssertEqual(edges(398, 13), [.right, .bottom])
        XCTAssertEqual(edges(30, 198), .top)
    }

    func testASmallPinCanStillBeMoved() {
        for size in [NSSize(width: 40, height: 10), NSSize(width: 12, height: 12), NSSize(width: 10, height: 300)] {
            let box = NSRect(origin: .zero, size: size)
            XCTAssertEqual(PinEdges(at: NSPoint(x: box.midX, y: box.midY), of: box), [])
            XCTAssertEqual(PinEdges(at: NSPoint(x: box.width * 0.3, y: box.height * 0.3), of: box), [], "\(size)")
            XCTAssertEqual(PinEdges(at: NSPoint(x: box.maxX - 0.5, y: box.midY), of: box), .right, "\(size)")
        }
    }

    func testAShadowedCaptureIsResizedAtTheEdgeOfItsWindow() {
        let window = NSRect(x: 40, y: 50, width: 300, height: 200)
        XCTAssertEqual(PinEdges(at: NSPoint(x: 37, y: 150), of: window), .left, "just outside it")
        XCTAssertEqual(PinEdges(at: NSPoint(x: 20, y: 150), of: window), [], "out in its shadow")
    }

    // MARK: - Zoom

    func testWhatIsUnderThePointerStaysThere() {
        let start = pin(NSSize(width: 401, height: 233), content: NSRect(x: 30, y: 40, width: 300, height: 150))
        let pointer = NSPoint(x: 377.5, y: 411.25)
        func spot(_ pin: PinGeometry) -> NSPoint {
            NSPoint(x: (pointer.x - pin.origin.x) / pin.scale, y: (pointer.y - pin.origin.y) / pin.scale)
        }
        var zoomed = start
        for step in 0..<60 {
            zoomed = zoomed.scaled(to: zoomed.scale * (step < 40 ? 1.013 : 0.96), around: pointer)
            XCTAssertEqual(spot(zoomed).x, spot(start).x, accuracy: 0.0001)
            XCTAssertEqual(spot(zoomed).y, spot(start).y, accuracy: 0.0001)
            XCTAssertTrue(zoomed.windowFrame.contains(zoomed.frame), "all of the picture is in its window")
        }
    }

    func testZoomingInAndOutComesBack() {
        let start = pin(), pointer = NSPoint(x: 333, y: 444)
        var zoomed = start
        for _ in 0..<30 { zoomed = zoomed.scaled(to: zoomed.scale * 1.02, around: pointer) }
        for _ in 0..<30 { zoomed = zoomed.scaled(to: zoomed.scale / 1.02, around: pointer) }
        assertEqual(zoomed.frame, start.frame)
    }

    func testTheSizeHasLimits() {
        let small = pin().scaled(to: 0.0001, around: .zero), large = pin().scaled(to: 1000, around: .zero)
        XCTAssertGreaterThanOrEqual(small.contentFrame.width, PinGeometry.reach)
        XCTAssertGreaterThanOrEqual(small.contentFrame.height, 10)
        XCTAssertEqual(large.scale, 5)
        // Four times the memory of a 6K display at most.
        XCTAssertLessThanOrEqual(pin(NSSize(width: 3000, height: 500), scale: 0.4).scaled(to: 9, around: .zero).size.width, 6000)
        // A long scroll capture opens small, and can be had at its own size
        // as long as a window can be that large.
        let long = pin(NSSize(width: 800, height: 7000), scale: 0.09)
        XCTAssertEqual(long.scaled(to: 0.01, around: .zero).scale, 0.09)
        XCTAssertEqual(long.atActualSize(on: [display]).scale, 1)
        XCTAssertEqual(pin(NSSize(width: 800, height: 20_000), scale: 0.03).scaled(to: 1, around: .zero).size.height, 8000)
    }

    func testAPictureWithoutASizeIsNoTrap() {
        let empty = PinGeometry(imageSize: .zero, frame: .zero)
        XCTAssertEqual(empty.scale, 1)
        XCTAssertTrue(empty.scaled(to: 2, around: .zero).frame.width.isFinite)
        XCTAssertTrue(empty.resized([.right, .top], by: NSPoint(x: 9, y: 9)).frame.width.isFinite)
    }

    // MARK: - Actual size

    func testActualSizeIsExactlyTheSizeOfThePicture() {
        let start = pin(NSSize(width: 401.5, height: 233), at: NSPoint(x: 100, y: 400))
        let zoomed = start.scaled(to: 1.7231, around: NSPoint(x: 131, y: 407)).scaled(to: 0.7713, around: NSPoint(x: 400, y: 500))
        let actual = zoomed.atActualSize(on: [display])
        XCTAssertEqual(actual.scale, 1)
        XCTAssertEqual(actual.percent, 100)
        XCTAssertEqual(actual.size, NSSize(width: 401.5, height: 233))
        XCTAssertEqual(actual.origin, NSPoint(x: actual.origin.x.rounded(), y: actual.origin.y.rounded()), "on whole points, or it is blurred")
        XCTAssertEqual(actual.contentFrame.midX, zoomed.contentFrame.midX, accuracy: 0.5)
        XCTAssertEqual(actual.contentFrame.midY, zoomed.contentFrame.midY, accuracy: 0.5)
    }

    /// Zoomed out in a corner, it would stick out of the display at 100 %.
    func testActualSizeStaysOnTheDisplay() {
        let small = pin(at: NSPoint(x: 1395, y: 72), scale: 0.1)
        let actual = small.atActualSize(on: [display, second])
        XCTAssertTrue(display.contains(actual.frame), "\(actual.frame)")
    }

    // MARK: - Edges

    func testPullingAnEdgeKeepsTheShapeAndTheOppositeCorner() {
        let start = pin(content: NSRect(x: 20, y: 30, width: 360, height: 140)), box = start.contentFrame
        let pulls: [(PinEdges, NSPoint, NSPoint)] = [
            (.right, NSPoint(x: 90, y: 55), NSPoint(x: box.minX, y: box.maxY)),
            (.left, NSPoint(x: -90, y: 0), NSPoint(x: box.maxX, y: box.maxY)),
            (.top, NSPoint(x: 5, y: 35), NSPoint(x: box.minX, y: box.minY)),
            (.bottom, NSPoint(x: 5, y: -35), NSPoint(x: box.minX, y: box.maxY)),
            ([.right, .top], NSPoint(x: 90, y: 35), NSPoint(x: box.minX, y: box.minY)),
            ([.left, .bottom], NSPoint(x: -90, y: -35), NSPoint(x: box.maxX, y: box.maxY)),
            ([.left, .top], NSPoint(x: -90, y: 35), NSPoint(x: box.maxX, y: box.minY)),
            ([.right, .bottom], NSPoint(x: 90, y: -35), NSPoint(x: box.minX, y: box.maxY)),
        ]
        for (edges, offset, corner) in pulls {
            let pulled = start.resized(edges, by: offset), new = pulled.contentFrame
            XCTAssertEqual(pulled.scale, 1.25, accuracy: 0.0001, "\(edges) by a quarter")
            XCTAssertEqual(new.width / new.height, box.width / box.height, accuracy: 0.0001)
            let still = NSPoint(x: corner.x == box.minX ? new.minX : new.maxX, y: corner.y == box.minY ? new.minY : new.maxY)
            XCTAssertEqual(still.x, corner.x, accuracy: 0.0001, "\(edges)")
            XCTAssertEqual(still.y, corner.y, accuracy: 0.0001, "\(edges)")
        }
    }

    func testPullingStopsAtFullSize() {
        let start = pin(scale: 0.8)
        XCTAssertEqual(start.resized(.right, by: NSPoint(x: 79, y: 0)).scale, 1, "99.75 % reads 100 %")
        XCTAssertNotEqual(start.resized(.right, by: NSPoint(x: 72, y: 0)).scale, 1)
    }

    // MARK: - Reach

    func testAPinCanNotBeDraggedOutOfReach() {
        let displays = [display, second]
        for (size, scale) in [(NSSize(width: 400, height: 200), CGFloat(1)), (NSSize(width: 60, height: 30), 1),
                              (NSSize(width: 3000, height: 2000), 0.5)] {
            let start = pin(size, scale: scale)
            for x in stride(from: -4000, through: 4000, by: 333) as StrideThrough<CGFloat> {
                for y in stride(from: -3000, through: 3000, by: 251) as StrideThrough<CGFloat> {
                    for moved in [start.moved(by: NSPoint(x: x, y: y)), start.resized([.left, .bottom], by: NSPoint(x: x, y: y)),
                                  start.scaled(to: 0.3, around: NSPoint(x: x, y: y))] {
                        let box = moved.withinReach(on: displays).contentFrame
                        XCTAssertTrue(displays.contains {
                            let part = $0.intersection(box)
                            return part.width >= min(40, box.width) - 0.001 && part.height >= min(40, box.height) - 0.001
                        }, "\(box)")
                    }
                }
            }
        }
    }

    func testAPinWithinReachStaysWhereItIs() {
        let half = pin(at: NSPoint(x: 1300, y: 60)).scaled(to: 1.234, around: NSPoint(x: 1350, y: 100))
        XCTAssertEqual(half.withinReach(on: [display]), half)
        XCTAssertEqual(half.withinReach(on: []), half, "every display is asleep")
        XCTAssertEqual(half.inside([]), half)
    }

    func testAPinComesInsideTheDisplayItIsNearestTo() {
        let lost = pin(at: NSPoint(x: 5000, y: 600))
        assertEqual(lost.inside([second, display]).frame, NSRect(x: 1040, y: 600, width: 400, height: 200))
        let overhead = pin(at: NSPoint(x: -400, y: 4000))
        assertEqual(overhead.inside([display, second]).frame, NSRect(x: -400, y: 1150, width: 400, height: 200))
        // One larger than the display fills it, and moves no further than that.
        let large = pin(NSSize(width: 2000, height: 1000), at: NSPoint(x: 700, y: 400))
        assertEqual(large.inside([display]).frame, NSRect(x: 0, y: 70, width: 2000, height: 1000))
    }

    func testTheVisiblePartIsOnTheDisplayThatShowsMostOfIt() {
        let across = pin(at: NSPoint(x: -100, y: 500))
        assertEqual(across.visiblePart(on: [second, display]), NSRect(x: 0, y: 500, width: 300, height: 200))
        assertEqual(pin(at: NSPoint(x: 1200, y: 800)).visiblePart(on: [display]), NSRect(x: 1200, y: 800, width: 240, height: 75))
        assertEqual(across.visiblePart(on: []), across.frame)
    }

    // MARK: - The size it says

    func testAHintGoesOverThePinOrBelowASmallOne() {
        let hint = NSSize(width: 120, height: 22)
        assertEqual(FloatingHintPlacement.frame(size: hint, over: NSRect(x: 300, y: 300, width: 400, height: 200), visible: display),
                    NSRect(x: 440, y: 389, width: 120, height: 22))
        assertEqual(FloatingHintPlacement.frame(size: hint, over: NSRect(x: 300, y: 300, width: 80, height: 40), visible: display),
                    NSRect(x: 280, y: 272, width: 120, height: 22))
        assertEqual(FloatingHintPlacement.frame(size: hint, over: NSRect(x: 0, y: 70, width: 80, height: 40), visible: display),
                    NSRect(x: 0, y: 116, width: 120, height: 22), "above it at the lower edge, and never off the display")
    }
}
