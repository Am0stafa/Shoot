import Cocoa
import XCTest

/// The censor that leaves a hole. What was there is in no output, neither in the colors nor in
/// the transparency. On the canvas gray and white squares stand for the hole.
@MainActor
final class TransparentCoverTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests

    private let settings: [String: Any?] = Secrecy.settings.merging([
        "censorMode": CensorMode.transparent.rawValue, "censorTextOnly": false, "censorCornerRadius": nil,
        "imageFormat": "png", "highlightBorderDashed": nil, "snapGuidesEnabled": false, "downscaleRetina": false,
    ]) { $1 }
    /// Columns 40 to 119 and rows 40 to 99 of the picture at 2x.
    private let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
    private let hole: [UInt8] = [0, 0, 0, 0]

    private func annotation(_ tool: AnnotationTool, _ rect: NSRect, color: NSColor = .black) -> Annotation {
        let annotation = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                    color: color, strokeWidth: 0)
        annotation.dimOpacity = 0.5
        return annotation
    }

    private func canvas(_ annotations: [Annotation], isEditor: Bool = true, image: NSImage? = nil) -> OverlayView {
        let view = Secrecy.canvas(isEditor ? EditorView() : OverlayView(), image ?? Secrecy.capture(scale: 2, seed: 7, under: rect))
        view.showToolbars = false  // they would cover most of a canvas this small
        view.annotations = annotations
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

    /// How many pixels of the 100 x 70 points are not as `isRight` wants them. It gets whether `rect` touches them.
    private func wrongPixels(_ grid: PixelGrid, around rect: NSRect, isRight: (_ isTouched: Bool, _ x: Int, _ y: Int) -> Bool) -> Int {
        let scale = CGFloat(grid.width) / Secrecy.size.width
        let columns = Int((rect.minX * scale).rounded(.down))..<Int((rect.maxX * scale).rounded(.up))
        let rows = Int(((Secrecy.size.height - rect.maxY) * scale).rounded(.down))
            ..< Int(((Secrecy.size.height - rect.minY) * scale).rounded(.up))
        return (0..<grid.height).reduce(0) { count, y in
            count + (0..<grid.width).filter { !isRight(columns.contains($0) && rows.contains(y), $0, y) }.count
        }
    }

    // MARK: - Outputs

    func testTheAreaIsEmptyAndTheRestIsAsItWas() throws {
        try withDefaults(settings) {
            for (name, rect) in Secrecy.places {
                for scale in [1, 2] {
                    for isEditor in [true, false] {
                        let image = Secrecy.capture(scale: scale, seed: 7, under: rect), before = try PixelGrid(image)
                        let after = try output(canvas([Secrecy.censor(.transparent, rect)], isEditor: isEditor, image: image))
                        XCTAssertEqual(wrongPixels(after, around: rect) { after.rgba($1, $2) == ($0 ? hole : before.rgba($1, $2)) }, 0,
                                       "\(name) at \(scale)x, editor: \(isEditor)")
                    }
                }
            }
        }
    }

    /// No other censor fills the hole, whichever was there first. What is drawn on top stays.
    func testItGoesOverTheOtherCensorsAndUnderEverythingElse() throws {
        let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        try withDefaults(settings) {
            for mode in CensorMode.allCases where mode != .transparent {
                for isLast in [true, false] {
                    let shape = annotation(.filledRectangle, NSRect(x: 30, y: 30, width: 5, height: 5), color: red)
                    let other = Secrecy.censor(mode, rect.offsetBy(dx: 15, dy: 10)), own = Secrecy.censor(.transparent, rect)
                    let grid = try output(canvas(isLast ? [shape, other, own] : [own, other, shape]))
                    let emptyOrShape = wrongPixels(grid, around: rect) { isTouched, x, y in
                        let isShape = (60..<70).contains(x) && (70..<80).contains(y)
                        return isTouched ? grid.rgba(x, y) == (isShape ? [255, 0, 0, 255] : hole) : grid.rgba(x, y)[3] == 255
                    }
                    XCTAssertEqual(emptyOrShape, 0, "\(mode.label), \(isLast ? "before" : "after") it")
                }
            }
        }
    }

    /// The spotlight's dim darkens the picture. In the hole there is none, and black would be left there.
    func testTheDimLeavesTheHoleEmpty() throws {
        let spotlight = { self.annotation(.highlight, NSRect(x: 70, y: 5, width: 20, height: 12)) }
        let white = ImageProbe.solidImage(width: 200, height: 140, color: .white)
        white.size = Secrecy.size
        try withDefaults(settings) {
            for isEditor in [true, false] {
                let view = canvas([spotlight(), Secrecy.censor(.transparent, rect)], isEditor: isEditor, image: white)
                let grid = try output(view)
                XCTAssertEqual(wrongPixels(grid, around: rect) { (grid.rgba($1, $2) == hole) == $0 }, 0, "editor: \(isEditor)")
                XCTAssertEqual(grid.rgba(5, 5)[0], 128, accuracy: 1, "the rest is dimmed")
                // A selection over several displays, and what a project or the history keeps.
                let copy = try XCTUnwrap(AnnotationCompositor.render(view.annotations, over: white))
                XCTAssertEqual(try PixelGrid(copy).differences(from: grid), 0, "editor: \(isEditor)")
            }
        }
    }

    /// A window's own picture is see-through past its corners already, and has its shadow there.
    func testAWindowAndItsShadowAreEmptyThereToo() throws {
        typealias Fixture = WindowShadowCaptureTests
        let frame = NSRect(x: 40, y: 30, width: 38, height: 26)
        try withDefaults(settings) {
            for hasSpotlight in [false, true] {
                let view = OverlayView()
                view.frame = NSRect(x: 0, y: 0, width: 200, height: 160)
                view.screenshotImage = ImageProbe.solidImage(width: 200, height: 160, color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                view.applySelection(frame)
                view.selectionIsWindowSnap = true
                view.adoptSnappedWindow(SnappedWindowCompositor.Window(
                    image: try Fixture.isolatedCapture(), frame: frame, shadowInsets: Fixture.insets, scale: 1, screen: nil))
                // Over the window's lower left corner. Its picture begins at (34, 18) and ends at (84, 62).
                view.annotations = [Secrecy.censor(.transparent, NSRect(x: 30, y: 20, width: 20, height: 20))]
                    + (hasSpotlight ? [annotation(.highlight, NSRect(x: 60, y: 40, width: 10, height: 10))] : [])
                let grid = try output(view)
                XCTAssertEqual([grid.width, grid.height], [50, 44])
                for y in 0..<44 {
                    for x in 0..<50 {
                        let isTouched = x < 16 && (22..<42).contains(y)
                        XCTAssertEqual(grid.rgba(x, y) == hole, isTouched, "(\(x), \(y)), spotlight: \(hasSpotlight)")
                    }
                }
            }
        }
    }

    func testEveryFormatWithTransparencyKeepsTheHole() throws {
        try withDefaults(settings) {
            let picture = try XCTUnwrap(canvas([Secrecy.censor(.transparent, rect)]).captureSelectedRegion())
            for format in ImageEncoder.availableFormats {
                try withDefaults(["imageFormat": format.rawValue]) {
                    let data = try XCTUnwrap(ImageEncoder.encode(picture), "\(format)")
                    let grid = try PixelGrid(try XCTUnwrap(NSImage(data: data)))
                    XCTAssertEqual(grid.rgba(80, 70), format == .jpeg ? [255, 255, 255, 255] : hole, "\(format)")
                    XCTAssertEqual(grid.rgba(10, 10)[3], 255, "\(format)")
                }
            }
        }
    }

    // MARK: - Together with the other tools

    /// Moved pixels are see-through where the hole was, and don't bring back what was in it.
    func testAMovedAreaTakesTheHoleAlong() throws {
        try withDefaults(settings) {
            let moved = try [UInt64(7), 8].map { seed -> PixelGrid in
                let secret = NSRect(x: 26, y: 20, width: 12, height: 8)
                let view = canvas([Secrecy.censor(.transparent, secret)], image: Secrecy.capture(scale: 2, seed: seed, under: secret))
                let before = try output(view), area = annotation(.moveArea, NSRect(x: 20, y: 15, width: 24, height: 18))
                view.selectFramedArea(area)
                view.nudgeSelectedAnnotations(by: NSPoint(x: 37, y: 23))
                let after = try output(view)
                XCTAssertEqual(after.rgba(56, 92), hole, "where it was")
                XCTAssertEqual(after.rgba(130, 46), before.rgba(130, 46), "the picture there shows through")
                XCTAssertEqual(after.rgba(116, 30), before.rgba(42, 76), "and beside it what was moved")
                return after
            }
            XCTAssertEqual(moved[0].differences(from: moved[1]), 0)
        }
    }

    /// Smaller pixels are mixed from several, and nothing may be mixed into those beside the hole.
    func testResizingKeepsTheEdgeOfTheHoleSharp() throws {
        try withDefaults(settings) {
            for size in [PictureSize(width: 100, height: 70), PictureSize(width: 137, height: 96), PictureSize(width: 400, height: 280)] {
                let resized = try [UInt64(7), 8].map { seed -> PixelGrid in
                    let view = canvas([Secrecy.censor(.transparent, rect)], image: Secrecy.capture(scale: 2, seed: seed, under: rect))
                    XCTAssertTrue(view.resizePicture(to: size))
                    return try output(view)
                }
                XCTAssertEqual(resized[0].differences(from: resized[1]), 0, "\(size)")
                XCTAssertEqual(resized[0].width, size.width)
                let half = (0..<size.height).reduce(0) { count, y in
                    count + (0..<size.width).filter { ![0, 255].contains(resized[0].rgba($0, y)[3]) }.count
                }
                XCTAssertEqual(half, 0, "\(size)")
                XCTAssertEqual(resized[0].rgba(size.width * 2 / 5, size.height / 2), hole)
            }
        }
    }

    // MARK: - On the canvas

    /// Also while it moves: the original never shows.
    func testTheCanvasShowsSquares() throws {
        try withDefaults(settings) {
            for isEditor in [true, false] {
                for isMoving in [false, true] {
                    let view = canvas([Secrecy.censor(.transparent, rect)], isEditor: isEditor)
                    if isMoving { view.annotations[0].move(dx: 0, dy: 0) }
                    let grid = try displayed(view), scale = grid.width / 100
                    var grays: [UInt8: Int] = [:]
                    for y in 26 * scale..<44 * scale {
                        for x in 26 * scale..<54 * scale {
                            let pixel = grid.rgba(x, y)
                            XCTAssertEqual(pixel[3], 255)
                            XCTAssertLessThanOrEqual(Int(pixel[...2].max()!) - Int(pixel[...2].min()!), 1, "no color in them")
                            grays[pixel[0], default: 0] += 1
                        }
                    }
                    XCTAssertEqual(grays.count, 2, "editor: \(isEditor), moving: \(isMoving)")
                    XCTAssertEqual(grays.keys.max(), 255)
                    XCTAssertEqual(grays.keys.min() ?? 0, 204, accuracy: 4)
                }
            }
        }
    }

    /// With a background there is something behind the picture, and the preview shows it as it will be.
    /// The rest of the picture casts its shadow there too, which is a bit softer on a display at 2x.
    func testBeautifyShowsItsBackgroundInTheHole() throws {
        let styles: [(String, [String: Any?], tolerance: Int)] = [
            ("rounded", ["beautifyMode": BeautifyMode.rounded.rawValue, "beautifyShadowRadius": 0.0], 6),
            ("rounded, with a shadow", ["beautifyMode": BeautifyMode.rounded.rawValue, "beautifyShadowRadius": 20.0], 20),
            ("window", ["beautifyMode": BeautifyMode.window.rawValue, "beautifyShadowRadius": 20.0], 6),
        ]
        for (name, style, tolerance) in styles {
            try withDefaults(settings.merging(["beautifyEnabled": true, "beautifyStyleIndex": 0, "beautifyPadding": 24.0,
                                               "beautifyBackgroundEnabled": true]) { $1 }.merging(style) { $1 }) {
                let view = OverlayView()
                view.frame = NSRect(x: 0, y: 0, width: 300, height: 220)
                view.screenshotImage = ImageProbe.solidImage(width: 300, height: 220, color: .white)
                view.applySelection(NSRect(x: 60, y: 50, width: 160, height: 100))
                view.showToolbars = false
                let area = NSRect(x: 90, y: 70, width: 90, height: 60)
                view.annotations = [Secrecy.censor(.transparent, area)]
                let saved = try PixelGrid(BeautifyRenderer.render(
                    image: try XCTUnwrap(view.captureSelectedRegion()), config: view.beautifyConfig))
                let preview = try displayed(view), scale = preview.width / 300
                for point in [NSPoint(x: 95, y: 75), NSPoint(x: 135, y: 100), NSPoint(x: 135, y: 126), NSPoint(x: 174, y: 124)] {
                    let shown = preview.rgba(Int(point.x) * scale, preview.height - 1 - Int(point.y) * scale)
                    let written = saved.rgba(Int(point.x) - 60 + 24, saved.height - 1 - (Int(point.y) - 50 + 24))
                    XCTAssertEqual(written[3], 255)
                    for (one, other) in zip(shown, written) {
                        XCTAssertEqual(Int(one), Int(other), accuracy: tolerance, "\(name) at \(point): \(shown), saved as \(written)")
                    }
                }
            }
        }
    }

    // MARK: - Other covers on see-through pictures

    /// Letters are opaque where the page behind them may not be: a cover that kept the
    /// transparency would show them on any other background.
    func testEveryOtherCoverIsOpaqueOnASeeThroughPicture() throws {
        let page = ImageProbe.makeImage(width: 200, height: 140) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in stride(from: 0, to: 200, by: 6) { context.fill(CGRect(x: x, y: 0, width: 3, height: 140)) }
        }
        page.size = Secrecy.size
        try withDefaults(settings) {
            for mode in CensorMode.allCases where mode != .transparent {
                let grid = try output(canvas([Secrecy.censor(mode, rect)], image: page))
                XCTAssertEqual(wrongPixels(grid, around: rect) { !$0 || grid.rgba($1, $2)[3] == 255 }, 0, mode.label)
            }
        }
    }

    // MARK: - JPEG, older versions and videos

    func testJPEGIsWhiteThereAndSaysSo() throws {
        for (format, warns) in [("jpeg", true), ("png", false)] {
            try withDefaults(settings.merging(["imageFormat": format]) { $1 }) {
                let view = canvas([Secrecy.censor(.solid, rect)])
                XCTAssertNil(view.overlayErrorMessage)
                view.annotations.append(Secrecy.censor(.transparent, rect))
                XCTAssertEqual(view.overlayErrorMessage, warns ? ImageEncoder.jpegTransparencyWarning : nil)

                let picture = try XCTUnwrap(view.captureSelectedRegion())
                for (image, isSeeThrough) in [(picture, true), (Secrecy.capture(scale: 2, seed: 7, under: rect), false)] {
                    let options = SaveOptionsView(try ImageEncoder.PreparedImage(image))
                    XCTAssertEqual(options.notice.stringValue, warns && isSeeThrough ? ImageEncoder.jpegTransparencyWarning : "")
                    XCTAssertEqual(options.notice.isHidden, !isSeeThrough, "its line stays, another format may need it")
                }
            }
        }
    }

    /// A version without it takes it for Pixelate and draws the cover stored with it.
    func testTheCoverForOlderVersionsHidesEverything() throws {
        let covers = try [UInt64(7), 8].map { seed -> PixelGrid in
            let censor = Secrecy.censor(.transparent, rect)
            censor.sourceImage = Secrecy.capture(scale: 2, seed: seed, under: rect)
            censor.sourceImageBounds = NSRect(origin: .zero, size: Secrecy.size)
            censor.bakePixelate()
            let decoded = try XCTUnwrap(AnnotationSerializer.decode(try XCTUnwrap(AnnotationSerializer.encode([censor])))?.first)
            return try PixelGrid(try XCTUnwrap(decoded.bakedBlurNSImage))
        }
        XCTAssertEqual(covers[0].differences(from: covers[1]), 0)
        XCTAssertTrue((0..<covers[0].height).allSatisfy { y in (0..<covers[0].width).allSatisfy { covers[0].rgba($0, y)[3] == 255 } })
    }

    /// There is nothing behind a video.
    func testAVideoFrameDoesNotOfferIt() throws {
        try withDefaults(settings) {
            func styles(_ view: OverlayView) throws -> [String] {
                view.currentTool = .pixelate
                view.rebuildToolbarLayout()
                let row = try XCTUnwrap(view.subviews.compactMap { $0 as? ToolOptionsRowView }.first)
                let segments = try XCTUnwrap(row.subviews.compactMap { $0 as? NSSegmentedControl }
                    .first { $0.label(forSegment: 0) == CensorMode.pixelate.label })
                XCTAssertTrue(segments.isSelected(forSegment: view is VideoFrameCanvas ? 2 : 5))
                return (0..<segments.segmentCount).compactMap(segments.label)
            }
            let labels = CensorMode.allCases.map(\.label)
            XCTAssertEqual(try styles(EditorRotationTests.makeEditor(width: 300, height: 200)), labels)

            let view = VideoFrameCanvas(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
            view.screenshotImage = ImageProbe.solidImage(width: 320, height: 200)
            view.applySelection(NSRect(x: 0, y: 0, width: 320, height: 200))
            XCTAssertEqual(try styles(view), labels.dropLast())
            let drawn = try XCTUnwrap(PixelateToolHandler().start(at: NSPoint(x: 20, y: 20), canvas: view))
            XCTAssertEqual(drawn.censorMode, .solid)
        }
    }
}
