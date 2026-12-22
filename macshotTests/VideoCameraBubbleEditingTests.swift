import CoreGraphics
import XCTest

/// Placing the camera bubble by hand.
@MainActor
final class VideoCameraBubbleEditingTests: XCTestCase {
    private typealias Editing = VideoCameraBubbleEditing
    private let canvas = CGSize(width: 1920, height: 1080)
    private let canvases = [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 1000, height: 1000),
                            CGSize(width: 1080, height: 1350)]

    private func layout(_ canvas: CGSize) -> VideoSceneLayout {
        VideoSceneGeometry.layout(contentSize: canvas, crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: VideoFrameStyle(), scale: 1)!
    }

    /// Where the renderer draws it, from the top left.
    private func drawn(_ style: VideoCameraStyle, _ canvas: CGSize, placement: CameraPlacementTrack? = nil, stands: Bool = true) -> CGRect {
        VideoSceneRenderer.flipped(VideoSceneRenderer.webcamRect(style: style, placement: placement, layout: layout(canvas), zoom: 1,
                                                                 time: 0, stands: stands), height: canvas.height)
    }

    private func assertSame(_ a: CGRect, _ b: CGRect, _ message: String = "", line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.01, "\(message): \(a) against \(b)", line: line)
        }
    }

    func testTheBubbleIsDrawnWhereItWasDropped() {
        for canvas in canvases {
            for shape in VideoCameraStyle.Shape.allCases {
                var style = VideoCameraStyle()
                style.shape = shape
                style.followsRecording = true
                let size = drawn(style, canvas).size
                for spot in [CGPoint(x: 0.13, y: 0.71), CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.9, y: 0.6)] {
                    let origin = CGPoint(x: (canvas.width - size.width) * spot.x, y: (canvas.height - size.height) * spot.y)
                    let dropped = Editing.moved(CGRect(origin: .zero, size: size), to: origin, canvas: canvas, catching: 0).rect
                    assertSame(dropped, CGRect(origin: origin, size: size))
                    Editing.place(dropped, canvas: canvas, in: &style)
                    XCTAssertFalse(style.followsRecording, "the user's placement wins")
                    XCTAssertNotNil(style.spot)
                    assertSame(drawn(style, canvas), dropped, "\(shape) at \(spot)")
                }
            }
        }
    }

    func testTheNinePositionsStayPositions() {
        for canvas in canvases {
            for position in VideoOverlayPosition.allCases {
                var style = VideoCameraStyle()
                style.position = position
                let rect = drawn(style, canvas)
                // Dropped a little beside it, it catches on both lines.
                let dropped = Editing.moved(rect, to: CGPoint(x: rect.minX + 5, y: rect.minY - 6), canvas: canvas, catching: 12)
                assertSame(dropped.rect, rect, "\(position)")
                XCTAssertNotNil(dropped.guides.x)
                XCTAssertNotNil(dropped.guides.y)
                var placed = VideoCameraStyle()
                placed.spot = CGPoint(x: 0.3, y: 0.3)
                Editing.place(dropped.rect, canvas: canvas, in: &placed)
                XCTAssertNil(placed.spot)
                XCTAssertEqual(placed.position, position)
            }
        }
    }

    func testItCatchesOnEdgesMarginsAndTheCentre() {
        let rect = CGRect(x: 0, y: 0, width: 260, height: 260)
        let margin = Editing.margin(canvas)
        func x(_ value: CGFloat, catching: CGFloat = 10) -> (CGFloat, CGFloat?) {
            let moved = Editing.moved(rect, to: CGPoint(x: value, y: 300), canvas: canvas, catching: catching)
            return (moved.rect.minX, moved.guides.x)
        }
        XCTAssertEqual(x(4).0, 0)
        XCTAssertEqual(x(4).1, 0)
        XCTAssertEqual(x(margin + 8).0, margin)
        XCTAssertEqual(x(830 - 9).0, 830)
        XCTAssertEqual(x(830 - 9).1, 960, "the line goes through the middle")
        XCTAssertEqual(x(1920 - 260 - margin + 3).1, 1920 - margin)
        XCTAssertEqual(x(1920 - 260 - 3).0, 1660)
        // Between lines, and with the Command key, it stays where it is.
        XCTAssertEqual(x(500).0, 500)
        XCTAssertNil(x(500).1)
        XCTAssertEqual(x(4, catching: 0).0, 4)
        XCTAssertNil(x(4, catching: 0).1)
        // Never off the canvas.
        XCTAssertEqual(x(-400, catching: 0).0, 0)
        XCTAssertEqual(x(4000, catching: 0).0, 1660)
        // A cut-out person can be wider than a tall canvas: it stays across it.
        let wide = CGRect(x: 0, y: 0, width: 1152, height: 648), tall = CGSize(width: 1080, height: 1920)
        XCTAssertEqual(Editing.moved(wide, to: CGPoint(x: 50, y: 900), canvas: tall, catching: 0).rect.minX, 0)
        XCTAssertEqual(Editing.moved(wide, to: CGPoint(x: -500, y: 900), canvas: tall, catching: 0).rect.minX, -72)
        XCTAssertEqual(Editing.moved(wide, to: CGPoint(x: -33, y: 900), canvas: tall, catching: 10).guides.x, 540)
    }

    func testACornerResizesAboutTheOppositeOne() {
        let heights: ClosedRange<CGFloat> = 86.4...648
        for aspect in [1, 16.0 / 9, 0.75] as [CGFloat] {
            let rect = CGRect(x: 800, y: 400, width: 200 * aspect, height: 200)
            for corner in Editing.Corner.allCases {
                let anchor = corner.opposite.point(of: rect), start = corner.point(of: rect)
                assertSame(Editing.resized(rect, corner: corner, to: start, heights: heights, canvas: canvas, catching: 0).rect, rect)
                for factor in [0.6, 1.3, 1.8] as [CGFloat] {
                    let point = CGPoint(x: anchor.x + (start.x - anchor.x) * factor, y: anchor.y + (start.y - anchor.y) * factor)
                    let resized = Editing.resized(rect, corner: corner, to: point, heights: heights, canvas: canvas, catching: 0).rect
                    XCTAssertEqual(resized.width / resized.height, aspect, accuracy: 0.001)
                    XCTAssertEqual(resized.height, 200 * factor, accuracy: 0.01)
                    let still = corner.opposite.point(of: resized)
                    XCTAssertEqual(still.x, anchor.x, accuracy: 0.01)
                    XCTAssertEqual(still.y, anchor.y, accuracy: 0.01)
                }
                // As small and as large as the slider goes, never over the edge.
                let tiny = Editing.resized(rect, corner: corner, to: anchor, heights: heights, canvas: canvas, catching: 0).rect
                XCTAssertEqual(tiny.height, heights.lowerBound, accuracy: 0.01)
                let far = CGPoint(x: anchor.x + (start.x - anchor.x) * 50, y: anchor.y + (start.y - anchor.y) * 50)
                let huge = Editing.resized(rect, corner: corner, to: far, heights: heights, canvas: canvas, catching: 0).rect
                XCTAssertLessThanOrEqual(huge.height, heights.upperBound + 0.01)
                XCTAssertTrue(CGRect(origin: .zero, size: canvas).insetBy(dx: -0.01, dy: -0.01).contains(huge), "\(huge)")
            }
        }
        // The dragged side catches on the margin.
        let margin = Editing.margin(canvas)
        let near = Editing.resized(CGRect(x: 1500, y: 500, width: 200, height: 200), corner: .topRight,
                                   to: CGPoint(x: 1920 - margin - 6, y: 700 - (420 - margin - 6)), heights: heights, canvas: canvas, catching: 30)
        XCTAssertEqual(near.rect.maxX, 1920 - margin, accuracy: 0.01)
        XCTAssertEqual(near.guides.x, 1920 - margin)
    }

    func testResetGoesBackToTheRecordedMovesOrTheDefault() {
        var style = VideoCameraStyle()
        style.shape = .vertical
        style.zoom = 2
        style.size = 0.5
        style.spot = CGPoint(x: 0.2, y: 0.2)
        style.position = .topLeft
        Editing.reset(&style, hasRecordedMoves: false)
        XCTAssertNil(style.spot)
        XCTAssertEqual(style.position, .bottomRight)
        XCTAssertEqual(style.size, VideoCameraStyle().size)
        XCTAssertFalse(style.followsRecording)
        XCTAssertEqual(style.shape, .vertical, "only the placement")
        XCTAssertEqual(style.zoom, 2)
        Editing.reset(&style, hasRecordedMoves: true)
        XCTAssertTrue(style.followsRecording)
    }

    /// The picture follows the pointer, mirrored or not.
    func testDraggingThePictureMovesItWithThePointer() {
        for mirrored in [false, true] {
            var style = VideoCameraStyle()
            style.mirror = mirrored
            style.zoom = 2
            let bubble = CGRect(x: 100, y: 100, width: 200, height: 200)
            func picture(_ style: VideoCameraStyle) -> CGRect {
                VideoSceneRenderer.pictureRect(of: CGSize(width: 1280, height: 720), in: bubble, style: style)
            }
            let before = picture(style)
            // Straight up and to the right on screen; Core Image counts upwards.
            style.focus = Editing.panned(style.focus, by: CGSize(width: 24, height: -18), picture: before.size, bubble: bubble.size,
                                         mirrored: mirrored)
            let after = picture(style)
            XCTAssertEqual(after.minX - before.minX, 24, accuracy: 3)
            XCTAssertEqual(after.minY - before.minY, 18, accuracy: 3)
            // Up to the picture's edge.
            style.focus = Editing.panned(style.focus, by: CGSize(width: 4000, height: 0), picture: before.size, bubble: bubble.size,
                                         mirrored: mirrored)
            XCTAssertEqual(picture(style).minX, bubble.minX, accuracy: 0.01)
        }
        // Nothing to move when the picture just fits.
        let still = Editing.panned(CGPoint(x: 0.5, y: 0.5), by: CGSize(width: 40, height: 40), picture: CGSize(width: 320, height: 180),
                                   bubble: CGSize(width: 320, height: 180), mirrored: false)
        XCTAssertEqual(still, CGPoint(x: 0.5, y: 0.5))
    }
}
