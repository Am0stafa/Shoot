import Cocoa
import XCTest

/// Whatever a censor covers must not reach an output: not at its edges, not
/// after it was copied or switched to another mode, not when it has no
/// finished cover yet.
@MainActor
final class CensorCoverageTests: XCTestCase {

    private let canvas = NSSize(width: 120, height: 90)

    private func makeCensor(_ mode: CensorMode, _ rect: NSRect, source: NSImage? = nil,
                            tool: AnnotationTool = .pixelate) -> Annotation {
        let censor = Annotation(tool: tool, startPoint: rect.origin,
                                endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 2)
        censor.censorMode = mode
        censor.randomSeed = 1  // Scramble's tiles, the same in every run
        censor.sourceImage = source
        censor.sourceImageBounds = NSRect(origin: .zero, size: canvas)
        return censor
    }

    /// What an output shows when `censor` is drawn over a canvas of one color.
    private func pixels(of censor: Annotation, over color: CGColor, scale: Int) throws -> PixelGrid {
        try PixelGrid(ImageProbe.makeImage(width: Int(canvas.width) * scale, height: Int(canvas.height) * scale) { context in
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: canvas.width * CGFloat(scale), height: canvas.height * CGFloat(scale)))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            censor.draw(in: graphics)
            NSGraphicsContext.restoreGraphicsState()
        })
    }

    /// The columns and rows (from the top) of the pixels that `rect` touches.
    private func touched(_ rect: NSRect, scale: Int) -> (x: Range<Int>, y: Range<Int>) {
        let area = rect.intersection(NSRect(origin: .zero, size: canvas))
        let s = CGFloat(scale), h = Int(canvas.height) * scale
        return (Int((area.minX * s).rounded(.down))..<Int((area.maxX * s).rounded(.up)),
                (h - Int((area.maxY * s).rounded(.up)))..<(h - Int((area.minY * s).rounded(.down))))
    }

    /// The columns and rows (from the top) of the pixels that lie completely
    /// inside `rect`.
    private func covered(_ rect: NSRect, scale: Int) -> (x: Range<Int>, y: Range<Int>) {
        let area = rect.intersection(NSRect(origin: .zero, size: canvas))
        let s = CGFloat(scale), h = Int(canvas.height) * scale
        let minX = Int((area.minX * s).rounded(.up)), maxX = Int((area.maxX * s).rounded(.down))
        let minY = Int((area.minY * s).rounded(.up)), maxY = Int((area.maxY * s).rounded(.down))
        return (minX..<max(minX, maxX), (h - maxY)..<max(h - maxY, h - minY))
    }

    /// Fine vertical bars, like the strokes of small text.
    private func bars(scale: Int) -> NSImage {
        let image = ImageProbe.makeImage(width: Int(canvas.width) * scale, height: Int(canvas.height) * scale) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: canvas.width * CGFloat(scale), height: canvas.height * CGFloat(scale)))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in stride(from: 0, to: Int(canvas.width) * scale, by: 3) {
                context.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: canvas.height * CGFloat(scale)))
            }
        }
        image.size = canvas
        return image
    }

    /// The same finished censor over a black and over a white original. Any
    /// difference is the original showing through the cover. A censor dragged
    /// past the image's edge took in transparent pixels there, which left its
    /// last blocks see-through, and one under 4 points covered nothing at all.
    func testNothingUnderAFinishedCensorShowsThrough() throws {
        let rects: [(String, NSRect)] = [
            ("whole points", NSRect(x: 20, y: 20, width: 40, height: 30)),
            ("a fractional size", NSRect(x: 20, y: 20, width: 40.3, height: 30.4)),
            ("a fractional place and size", NSRect(x: 20.3, y: 20.7, width: 40.45, height: 30.6)),
            ("a thin column", NSRect(x: 20, y: 20, width: 3, height: 40)),
            ("a thin row", NSRect(x: 20, y: 20, width: 40, height: 2.5)),
            ("past the image's corner", NSRect(x: 95.5, y: 70.2, width: 40, height: 40)),
        ]
        for scale in [1, 2] {
            let source = bars(scale: scale)
            for mode in CensorMode.allCases {
                for (name, rect) in rects {
                    let censor = makeCensor(mode, rect, source: source)
                    censor.bakePixelate()
                    let overBlack = try pixels(of: censor, over: CGColor(gray: 0, alpha: 1), scale: scale)
                    let overWhite = try pixels(of: censor, over: CGColor(gray: 1, alpha: 1), scale: scale)
                    let area = touched(rect, scale: scale)
                    XCTAssertFalse(area.x.isEmpty || area.y.isEmpty)
                    var leaks = 0, worst = 0, seeThrough = 0
                    for y in area.y {
                        for x in area.x {
                            let difference = zip(overBlack.rgba(x, y), overWhite.rgba(x, y))
                                .map { abs(Int($0) - Int($1)) }.max() ?? 0
                            if difference > 0 { leaks += 1; worst = max(worst, difference) }
                            if overBlack.rgba(x, y)[3] < 255 { seeThrough += 1 }
                        }
                    }
                    XCTAssertEqual(leaks, 0, "\(mode.label) at \(scale)x, \(name): \(leaks) covered pixels "
                        + "still depend on the original (by up to \(worst) of 255)")
                    XCTAssertEqual(seeThrough, 0, "\(mode.label) at \(scale)x, \(name): the output has holes")
                }
            }
        }
    }

    // MARK: - On the canvas

    private func makeOverlay(scale: Int = 1) -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: canvas)
        view.screenshotImage = bars(scale: scale)
        view.applySelection(view.bounds)
        return view
    }

    /// The strongest step between two neighbouring pixels in a row. The bars
    /// step by 255 and by 166 or more through the tint of an unfinished censor.
    private func contrast(in rect: NSRect, of image: NSImage) throws -> Int {
        let grid = try PixelGrid(image)
        let area = covered(rect.insetBy(dx: 1, dy: 1), scale: grid.width / Int(canvas.width))
        var strongest = 0
        for y in area.y {
            for x in area.x.dropLast() {
                strongest = max(strongest, abs(Int(grid.rgba(x, y)[0]) - Int(grid.rgba(x + 1, y)[0])))
            }
        }
        return strongest
    }

    /// Erase carries the colors at its edges inwards, so of these bars, which
    /// run through the whole image, it leaves steps of 127.
    private let covers = 150

    private let settings: [String: Any?] = ["captureSnapMode": OverlayView.SnapMode.off.rawValue, "censorMode": nil]

    func testTheBarsAreVisibleWithoutACensor() throws {
        try withDefaults(settings) {
            let image = try XCTUnwrap(makeOverlay().captureSelectedRegion())
            XCTAssertGreaterThan(try contrast(in: NSRect(x: 20, y: 20, width: 40, height: 30), of: image), 200)
        }
    }

    /// ⌘D copied the censor without the image it is made from, so the copy
    /// had no cover: a faint tint over readable text, in the output too.
    func testADuplicatedCensorCoversItsNewPlace() throws {
        try withDefaults(settings) {
            for mode in CensorMode.allCases {
                let view = makeOverlay()
                let censor = makeCensor(mode, NSRect(x: 20, y: 40, width: 40, height: 30), source: view.screenshotImage)
                censor.bakePixelate()
                view.annotations = [censor]
                view.selectAnnotations([censor])
                view.duplicateSelectedAnnotations()

                let copy = try XCTUnwrap(view.annotations.last)
                XCTAssertFalse(copy === censor)
                XCTAssertNotNil(copy.bakedBlurNSImage, "\(mode.label): the copy has a cover at once, not only in outputs")
                let image = try XCTUnwrap(view.captureSelectedRegion())
                XCTAssertLessThan(try contrast(in: copy.boundingRect, of: image), covers, mode.label)
            }
        }
    }

    /// A solid censor needs no image, so it was drawn without one. Switching
    /// it to another mode then had nothing to pixelate or blur.
    func testSwitchingASolidCensorToAnotherModeStillCovers() throws {
        try withDefaults(settings) {
            for mode in CensorMode.allCases {
                let view = makeOverlay()
                view.currentTool = .pixelate
                let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
                let censor = makeCensor(.solid, rect)
                censor.bakePixelate()
                view.annotations = [censor]

                let row = ToolOptionsRowView()
                row.overlayView = view
                row.rebuild(forAnnotation: censor)
                let modes = try XCTUnwrap(row.subviews.compactMap { $0 as? NSSegmentedControl }
                    .first { $0.segmentCount == CensorMode.allCases.count })
                modes.selectedSegment = mode.rawValue
                modes.sendAction(modes.action, to: modes.target)

                XCTAssertEqual(censor.censorMode, mode)
                XCTAssertNotNil(censor.bakedBlurNSImage, mode.label)
                let image = try XCTUnwrap(view.captureSelectedRegion())
                XCTAssertLessThan(try contrast(in: rect, of: image), covers, mode.label)
            }
        }
    }

    /// Mid-drag, or restored without its cover, a censor shows only a tint so
    /// the user can see what they are aiming at. An output must not.
    func testAnOutputNeverShowsAnUnfinishedCensor() throws {
        try withDefaults(settings) {
            for (tool, modes) in [(AnnotationTool.pixelate, CensorMode.allCases), (.blur, [.blur])] {
                for mode in modes {
                    let view = makeOverlay()
                    let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
                    let censor = makeCensor(mode, rect, tool: tool)
                    view.annotations = [censor]
                    XCTAssertNil(censor.bakedBlurNSImage)
                    let image = try XCTUnwrap(view.captureSelectedRegion())
                    XCTAssertLessThan(try contrast(in: rect, of: image), covers, "\(tool) \(mode.label)")
                }
            }
        }
    }

    /// With no image to work from at all, the cover is a plain fill.
    func testACensorWithoutAnyImageIsStillOpaqueInAnOutput() throws {
        for mode in CensorMode.allCases {
            let rect = NSRect(x: 20, y: 20, width: 40, height: 30)
            let censor = makeCensor(mode, rect)
            censor.sealCensor(from: nil, bounds: .zero)
            let overBlack = try pixels(of: censor, over: CGColor(gray: 0, alpha: 1), scale: 1)
            let overWhite = try pixels(of: censor, over: CGColor(gray: 1, alpha: 1), scale: 1)
            XCTAssertEqual(overBlack.rgba(40, 55), overWhite.rgba(40, 55), mode.label)
        }
    }
}
