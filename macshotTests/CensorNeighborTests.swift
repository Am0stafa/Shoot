import Cocoa
import XCTest

/// Erase and Scramble take their colors from around the censor. With another
/// redaction next to it, as on the lines of a private key, that is where the
/// other one's secret is. Pixelate and Blur spread what they cover, also what
/// a solid censor in the same place hides.
@MainActor
final class CensorNeighborTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests

    // MARK: - Fixtures

    /// Places of redactions that touch, overlap or surround each other.
    private static let layouts: [(String, [NSRect])] = [
        ("touching", [NSRect(x: 20, y: 34, width: 50, height: 12), NSRect(x: 20, y: 22, width: 50, height: 12)]),
        ("overlapping", [NSRect(x: 20, y: 34, width: 50, height: 12), NSRect(x: 30, y: 26, width: 50, height: 12)]),
        ("a pixel apart", [NSRect(x: 20, y: 34, width: 50, height: 12), NSRect(x: 20, y: 21.5, width: 50, height: 12)]),
        ("side by side", [NSRect(x: 20.3, y: 20.6, width: 22, height: 30), NSRect(x: 43.1, y: 14, width: 30, height: 40)]),
        ("lines", lines),
        ("one in the other", [NSRect(x: 40, y: 30, width: 12, height: 8), NSRect(x: 10, y: 10, width: 80, height: 50)]),
        ("one in two others", [NSRect(x: 40, y: 30, width: 12, height: 8), NSRect(x: 20, y: 20, width: 24, height: 30),
                               NSRect(x: 40, y: 20, width: 40, height: 30)]),
        ("in one that is surrounded", [NSRect(x: 45, y: 30, width: 10, height: 8)] + surrounded),
    ]
    /// One in the middle, too far from the four around it to touch them.
    private static let surrounded = [NSRect(x: 35, y: 20, width: 30, height: 28), NSRect(x: 25, y: 48, width: 50, height: 8),
                                     NSRect(x: 25, y: 12, width: 50, height: 8), NSRect(x: 25, y: 20, width: 10, height: 28),
                                     NSRect(x: 65, y: 20, width: 10, height: 28)]
    /// Of a key or a page, each with its own censor.
    private static let lines = (0..<5).map { NSRect(x: 12, y: 8 + 11 * CGFloat($0), width: 60 + 5 * CGFloat($0 % 3), height: 11) }

    private func shape(_ tool: AnnotationTool, _ rect: NSRect) -> Annotation {
        let shape = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                               color: .black, strokeWidth: 0)
        shape.rectFillStyle = .fill
        return shape
    }

    private func canvas(_ view: OverlayView, _ image: NSImage, _ redactions: [Annotation]) -> OverlayView {
        let view = Secrecy.canvas(view, image)
        view.showToolbars = false  // they would cover most of a canvas this small
        for redaction in redactions { PixelateToolHandler().commitAnnotation(redaction, canvas: view) }
        return view
    }

    private func output(_ view: OverlayView) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    private func displayed(_ view: OverlayView) throws -> PixelGrid {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try PixelGrid(try XCTUnwrap(rep.cgImage))
    }

    private func cover(_ censor: Annotation) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(censor.bakedBlurNSImage?.backingCGImage))
    }

    /// How many pixels tell two captures apart that differ only where `rects` are.
    private func differences(under rects: [NSRect], scale: Int = 2, _ picture: (NSImage) throws -> PixelGrid) throws -> Int {
        let pictures = try [UInt64(7), 8].map { try picture(Secrecy.capture(scale: scale, seed: $0, underAnyOf: rects)) }
        return pictures[0].differences(from: pictures[1])
    }

    // MARK: - Secrets of neighbours

    func testACoverShowsNothingOfItsNeighbours() throws {
        let pairs: [(String, CensorMode, (NSRect) -> Annotation)] = [
            ("Erase, Solid", .erase, { Secrecy.censor(.solid, $0) }), ("Erase, Erase", .erase, { Secrecy.censor(.erase, $0) }),
            ("Scramble, Solid", .scramble, { Secrecy.censor(.solid, $0) }), ("Erase, Scramble", .erase, { Secrecy.censor(.scramble, $0) }),
            ("Erase, filled rectangle", .erase, { self.shape(.filledRectangle, $0) }),
            ("Scramble, rectangle", .scramble, { self.shape(.rectangle, $0) }),
        ]
        try withDefaults(Secrecy.settings) {
            for (layout, rects) in Self.layouts {
                for (pair, mode, other) in pairs {
                    // Where a shape ends between two pixels, its smooth edge lets some of the original through.
                    if pair.contains("rectangle"), !rects.allSatisfy({ $0 == $0.integral }) { continue }
                    for scale in layout == "touching" || layout == "lines" ? [1, 2] : [2] {
                        for isOnTop in [true, false] {
                            let told = try differences(under: rects, scale: scale) { image in
                                let redactions = rects.dropFirst().map(other)
                                let first = Secrecy.censor(mode, rects[0])
                                return try output(canvas(OverlayView(), image, isOnTop ? redactions + [first] : [first] + redactions))
                            }
                            XCTAssertEqual(told, 0, "\(pair), \(layout) at \(scale)x, the first on top: \(isOnTop)")
                        }
                    }
                }
            }
        }
    }

    /// Pixelate and Blur show a coarse version of what they cover, but not of
    /// what something else covers completely in the same place.
    func testACoarseCensorBringsNothingBack() throws {
        let secret = NSRect(x: 40, y: 30, width: 20, height: 12)
        let covers: [(String, () -> Annotation)] = Secrecy.secretive.map { mode in (mode.label, { Secrecy.censor(mode, secret) }) }
            + [("filled rectangle", { self.shape(.filledRectangle, secret) }), ("rectangle", { self.shape(.rectangle, secret) })]
        let areas = [("around it", NSRect(x: 20, y: 15, width: 60, height: 40)), ("over a corner", NSRect(x: 20.3, y: 10.4, width: 30.6, height: 30)),
                     ("beside it", NSRect(x: 60.2, y: 20, width: 25, height: 30)), ("over the edge", NSRect(x: -5, y: 20, width: 60, height: 60))]
        try withDefaults(Secrecy.settings) {
            for (name, cover) in covers {
                for mode in [CensorMode.pixelate, .blur] {
                    for (place, area) in areas {
                        for isOnTop in [true, false] {
                            let told = try differences(under: [secret]) { image in
                                let pair = [cover(), Secrecy.censor(mode, area)]
                                return try output(canvas(OverlayView(), image, isOnTop ? pair : pair.reversed()))
                            }
                            XCTAssertEqual(told, 0, "\(mode.label) \(place), a \(name), on top: \(isOnTop)")
                        }
                    }
                }
            }
        }
    }

    /// Every way out makes sure of it by itself: nothing drew the canvas before.
    func testNoWayOutTellsWhatTheLinesSay() throws {
        let ways: [(String, (NSImage, [Annotation]) throws -> PixelGrid)] = [
            ("overlay", { try self.output(self.canvas(OverlayView(), $0, $1)) }),
            ("editor", { try self.output(self.canvas(EditorView(), $0, $1)) }),
            ("shown in the overlay", { try self.displayed(self.canvas(OverlayView(), $0, $1)) }),
            ("shown in the editor", { try self.displayed(self.canvas(EditorView(), $0, $1)) }),
            ("over two displays", { image, lines in
                let view = self.canvas(OverlayView(), image, lines)
                return try PixelGrid(try XCTUnwrap(OverlayWindowController.annotated(image, from: view)))
            }),
            ("a flattened project", { image, lines in
                let view = self.canvas(EditorView(), image, lines)
                let flat = try XCTUnwrap(ProjectRedactions.flatten(view.annotations.map { $0.clone() }, into: image))
                XCTAssertTrue(flat.annotations.isEmpty)
                return try PixelGrid(flat.image)
            }),
        ]
        try withDefaults(Secrecy.settings) {
            for (way, picture) in ways {
                for mode in [CensorMode.erase, .scramble] {
                    let told = try differences(under: Self.lines) { try picture($0, Self.lines.map { Secrecy.censor(mode, $0) }) }
                    XCTAssertEqual(told, 0, "\(mode.label), \(way)")
                }
                XCTAssertGreaterThan(try differences(under: Self.lines) { try picture($0, []) }, 1000, "\(way) shows the canvas")
            }
        }
    }

    /// A pixelated neighbour shows some of its secret itself. The cover next to
    /// it still doesn't: its colors would be a sharper picture of the same.
    func testACoverShowsNothingOfAPixelatedNeighbourEither() throws {
        try withDefaults(Secrecy.settings) {
            for (layout, rects) in Self.layouts.prefix(4) {
                for mode in [CensorMode.erase, .scramble] {
                    for coarse in [CensorMode.pixelate, .blur] {
                        let told = try differences(under: rects) { image in
                            let censor = Secrecy.censor(mode, rects[0])
                            let view = canvas(OverlayView(), image, [censor, Secrecy.censor(coarse, rects[1])])
                            _ = try output(view)
                            return try cover(censor)
                        }
                        XCTAssertEqual(told, 0, "\(mode.label) beside \(coarse.label), \(layout)")
                    }
                }
            }
        }
    }

    // MARK: - The covers

    private let page = CGColor(srgbRed: 1, green: 0.8, blue: 0.6, alpha: 1)

    /// Black text on a colored page, only in the `lines`.
    private func pageImage(_ lines: [NSRect]) -> NSImage {
        let image = ImageProbe.makeImage(width: Int(Secrecy.size.width) * 2, height: Int(Secrecy.size.height) * 2) { context in
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(self.page)
            context.fill(CGRect(origin: .zero, size: Secrecy.size))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            for line in lines {
                for x in stride(from: line.minX + 1, to: line.maxX - 2, by: 5) {
                    context.fill(CGRect(x: x, y: line.minY, width: 2, height: line.height))
                }
            }
        }
        image.size = Secrecy.size
        return image
    }

    private func assertIsPageColor(_ censor: Annotation, _ message: String, line: UInt = #line) throws {
        let grid = try cover(censor)
        for (x, y) in [(0, 0), (grid.width / 2, 0), (grid.width / 2, grid.height / 2), (grid.width - 1, grid.height - 1)] {
            for (channel, expected) in zip(grid.rgba(x, y), [255, 204, 153]) {
                XCTAssertEqual(Double(channel), Double(expected), accuracy: 2, "\(message) at \(x), \(y)", line: line)
            }
        }
    }

    /// The text of the next line would leave a dark band, too.
    func testErasedLinesLeaveAnEmptyPage() throws {
        try withDefaults(Secrecy.settings) {
            let lines = Self.lines.map { Secrecy.censor(.erase, $0) }
            _ = try output(canvas(OverlayView(), pageImage(Self.lines), lines))
            for (index, line) in lines.enumerated() { try assertIsPageColor(line, "line \(index)") }
        }
    }

    /// With redactions on every side, the closest color of the page is beyond them.
    func testACensorAmongOthersTakesItsColorFromBeyondThem() throws {
        let middle = NSRect(x: 45, y: 30, width: 10, height: 8)
        let arrangements = [
            ("in another", [NSRect(x: 20, y: 15, width: 60, height: 40)]),
            ("surrounded", [NSRect(x: 30, y: 38, width: 40, height: 10), NSRect(x: 30, y: 20, width: 40, height: 10),
                            NSRect(x: 30, y: 30, width: 15, height: 8), NSRect(x: 55, y: 30, width: 15, height: 8)]),
            ("in one that is in another", [NSRect(x: 40, y: 25, width: 20, height: 18), NSRect(x: 41, y: 20, width: 40, height: 40)]),
            ("in one that is surrounded", Self.surrounded),
        ]
        try withDefaults(Secrecy.settings) {
            for (name, others) in arrangements {
                let censor = Secrecy.censor(.erase, middle)
                let redactions = others.map { Secrecy.censor(.solid, $0) } + [censor]
                _ = try output(canvas(OverlayView(), pageImage(others + [middle]), redactions))
                try assertIsPageColor(censor, name)
            }
        }
    }

    /// Once a neighbour is gone, what it hid is there for everyone to see again.
    func testACoverChangesWithItsNeighbours() throws {
        let rects = Self.layouts[0].1
        try withDefaults(Secrecy.settings) {
            for mode in [CensorMode.erase, .scramble] {
                let image = Secrecy.capture(scale: 2, seed: 7, underAnyOf: rects)
                let alone = Secrecy.censor(mode, rects[0]), censor = Secrecy.censor(mode, rects[0])
                let neighbour = Secrecy.censor(.solid, rects[1])
                _ = try output(canvas(OverlayView(), image, [alone]))
                let changes = { try self.cover(censor).differences(from: try self.cover(alone)) }

                let view = canvas(OverlayView(), image, [censor])
                _ = try displayed(view)
                XCTAssertEqual(try changes(), 0)
                PixelateToolHandler().commitAnnotation(neighbour, canvas: view)
                let both = canvas(OverlayView(), image, [Secrecy.censor(mode, rects[0]), Secrecy.censor(.solid, rects[1])])
                XCTAssertEqual(try displayed(view).differences(from: try displayed(both)), 0, "not what was drawn before")
                XCTAssertGreaterThan(try changes(), 100, "one comes")

                neighbour.move(dx: 0, dy: -14)
                _ = try displayed(view)
                XCTAssertEqual(try changes(), 0, "it moves away")
                neighbour.move(dx: 0, dy: 14)
                _ = try output(view)
                XCTAssertGreaterThan(try changes(), 100, "it comes back")
                view.annotations.removeLast()
                _ = try output(view)
                XCTAssertEqual(try changes(), 0, "it is deleted")
            }
        }
    }

    /// Undo brings back a cover from another moment, maybe one without the neighbour.
    func testACoverThatUndoBringsBackKnowsItsNeighbours() throws {
        let rects = Self.layouts[0].1
        try withDefaults(Secrecy.settings) {
            for mode in [CensorMode.erase, .scramble] {
                let told = try differences(under: rects) { image in
                    let censor = Secrecy.censor(mode, rects[0])
                    let view = canvas(OverlayView(), image, [censor])
                    _ = try output(view)
                    let before = censor.clone()
                    PixelateToolHandler().commitAnnotation(Secrecy.censor(.solid, rects[1]), canvas: view)
                    _ = try output(view)
                    censor.copyProperties(from: before)
                    return try output(view)
                }
                XCTAssertEqual(told, 0, mode.label)
            }
        }
    }

    /// A finished cover is made only once: a new one for every redraw would make drawing slow.
    func testACoverIsKeptWhileNothingAroundItChanges() throws {
        try withDefaults(Secrecy.settings) {
            for mode in CensorMode.allCases {
                let lines = Self.lines.map { Secrecy.censor(mode, $0) }
                let view = canvas(EditorView(), Secrecy.capture(scale: 2, seed: 7, underAnyOf: Self.lines), lines)
                _ = try displayed(view)
                let covers = try lines.map { try XCTUnwrap($0.bakedBlurNSImage) }
                view.annotations.append(Secrecy.censor(.solid, NSRect(x: 96, y: 1, width: 3, height: 2)))
                _ = try displayed(view)
                _ = try output(view)
                for (line, cover) in zip(lines, covers) { XCTAssertTrue(line.bakedBlurNSImage === cover, mode.label) }
            }
        }
    }

    /// What a neighbour leaves out has to be all that the redaction covers.
    func testTheHiddenAreaHoldsEverythingAShapeDraws() throws {
        for tool in [AnnotationTool.filledRectangle, .rectangle, .ellipse] {
            for rotation in [CGFloat(0), 0.4, 0.785, 2] {
                for outline in [nil, NSColor.white] {
                    let shape = shape(tool, NSRect(x: 60, y: 70, width: 70, height: 30))
                    shape.strokeWidth = 6
                    shape.rotation = rotation
                    shape.outlineColor = outline
                    let grid = try PixelGrid(ImageProbe.makeImage(width: 200, height: 200) { context in
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                        shape.draw(in: NSGraphicsContext.current!)
                        NSGraphicsContext.restoreGraphicsState()
                    })
                    let area = shape.hiddenArea.integral
                    var drawn = NSRect.null
                    for y in 0..<200 {
                        for x in 0..<200 where grid.rgba(x, y)[3] > 0 {
                            drawn = drawn.union(NSRect(x: x, y: 199 - y, width: 1, height: 1))
                        }
                    }
                    XCTAssertGreaterThan(drawn.width, 30)
                    XCTAssertTrue(area.contains(drawn), "\(tool) at \(rotation), outline: \(outline != nil): \(drawn) in \(area)")
                    // An ellipse doesn't fill the box that is turned with it.
                    XCTAssertTrue(drawn.insetBy(dx: tool == .ellipse ? -12 : -4, dy: tool == .ellipse ? -12 : -4).contains(area),
                                  "not much more than that: \(drawn) in \(area)")
                }
            }
        }
    }
}
