import Cocoa
import XCTest

/// Redactions on pictures with see-through parts. Letters are opaque even where
/// the page behind them isn't, so covered text can also be read from the alpha
/// channel: on a white page it comes back as dark letters on a lighter cover.
@MainActor
final class SeeThroughRedactionTests: XCTestCase {

    private static let settings: [String: Any?] = CensorSecrecyTests.settings

    /// A terminal of 90 × 60 pixels on a display of 140 × 110 at 1x.
    private static let display = NSRect(x: 0, y: 0, width: 140, height: 110)
    private static let frame = NSRect(x: 20, y: 30, width: 90, height: 60)
    private static let shadow = WindowShadowInsets(top: 6, left: 6, bottom: 12, right: 6)
    private static let outline = CGPath(
        roundedRect: CGRect(origin: .zero, size: frame.size), cornerWidth: 9, cornerHeight: 9, transform: nil)

    /// In the coordinates of the window, from its bottom-left corner.
    private static let places: [(String, NSRect)] = [
        ("in the middle", NSRect(x: 20.4, y: 14.3, width: 44.5, height: 27.3)),
        ("over a corner", NSRect(x: -4, y: 40, width: 50, height: 30)),
        ("over a whole side", NSRect(x: -10, y: -14, width: 110, height: 30)),
        ("over everything", NSRect(x: -12, y: -14, width: 120, height: 90)),
    ]

    /// Where letters can be, from the bottom left: three pixels from the edge.
    private static let letters: [(x: Int, y: Int)] = {
        var pixels: [(x: Int, y: Int)] = []
        for y in 3..<57 {
            for x in 3..<87 {
                let outwards = CGPoint(x: x < 45 ? x - 2 : x + 3, y: y < 30 ? y - 2 : y + 3)
                if outline.contains(outwards) { pixels.append((x, y)) }
            }
        }
        return pixels
    }()

    /// The seed decides which of the pixels `cover` touches have ink, and in
    /// which color. Nothing else depends on it, and no letter lies right next to them.
    private func terminal(opacity: CGFloat, shadow insets: WindowShadowInsets, seed: UInt64, under cover: NSRect) -> CGImage {
        let window = CGRect(origin: .zero, size: Self.frame.size), size = insets.outset(window).size
        return ImageProbe.makeImage(width: Int(size.width), height: Int(size.height)) { context in
            context.setFillColor(CGColor(gray: 0, alpha: insets.isZero ? 0 : 0.4))
            context.fill(CGRect(origin: .zero, size: size))
            context.translateBy(x: insets.left, y: insets.bottom)
            context.addPath(Self.outline)
            context.clip()
            context.setBlendMode(.copy)
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.25, alpha: opacity))
            context.fill(window)
            context.setBlendMode(.normal)
            if !insets.isZero {
                // Only a window with opaque edges is captured with its shadow:
                // here a title bar and a status bar.
                context.setFillColor(CGColor(gray: 0.3, alpha: 1))
                context.fill([CGRect(x: 0, y: 46, width: 90, height: 14), CGRect(x: 0, y: 0, width: 90, height: 10)])
            }
            var hidden = SeededGenerator(seed: seed), open = SeededGenerator(seed: 1)
            for (x, y) in Self.letters {
                let pixel = CGRect(x: x, y: y, width: 1, height: 1), inks = (hidden.next(), open.next())
                let isCovered = cover.intersects(pixel), ink = isCovered ? inks.0 : inks.1
                guard ink % 5 == 0, isCovered || !cover.insetBy(dx: -1, dy: -1).intersects(pixel) else { continue }
                context.setFillColor(CGColor(gray: ink % 2 == 0 ? 1 : 0.6, alpha: 1))
                context.fill(pixel)
            }
        }.backingCGImage!
    }

    /// The terminal snapped on a white screen, prepared like the app does it.
    private func overlay(with capture: CGImage, shadow insets: WindowShadowInsets) throws -> OverlayView {
        let view = OverlayView()
        view.frame = Self.display
        view.screenshotImage = ImageProbe.solidImage(width: 140, height: 110, color: .white)
        view.applySelection(Self.frame)
        view.selectionIsWindowSnap = true
        view.adoptSnappedWindow(SnappedWindowCompositor.window(
            from: .init(image: capture, frame: CGRect(x: 20, y: 20, width: 90, height: 60), shadowInsets: insets, scale: 1),
            attached: [], in: .init(origin: .zero, primaryHeight: 110, bounds: Self.display,
                                    selection: view.pixelSnappedSelectionRect,
                                    frozenScreen: view.screenshotImage?.backingCGImage)))
        XCTAssertTrue(view.exportsSnappedWindow)
        return view
    }

    private func censor(_ mode: CensorMode, _ place: NSRect) -> Annotation {
        CensorSecrecyTests.censor(mode, place.offsetBy(dx: Self.frame.minX, dy: Self.frame.minY))
    }

    // MARK: - A snapped window

    /// A censor that leaves a hole is see-through on purpose (`TransparentCoverTests`).
    func testACoveredPartOfASeeThroughWindowIsOpaque() throws {
        let coverage = try PixelGrid(ImageProbe.makeImage(width: 90, height: 60) {
            $0.addPath(Self.outline)
            $0.fillPath()
        })
        try withDefaults(Self.settings) {
            for insets in [WindowShadowInsets.zero, Self.shadow] {
                for opacity in [0.85, 0.05] {
                    for (name, place) in Self.places {
                        let capture = terminal(opacity: opacity, shadow: insets, seed: 7, under: place)
                        let window = try PixelGrid(capture)
                        for mode in CensorMode.allCases where mode != .transparent {
                            let view = try overlay(with: capture, shadow: insets)
                            view.annotations = [censor(mode, place)]
                            let output = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
                            var seeThrough = 0, changedCorners = 0
                            for y in 0..<60 {
                                for x in 0..<90 where place.intersects(CGRect(x: x, y: 59 - y, width: 1, height: 1)) {
                                    let position = (x + Int(insets.left), y + Int(insets.top))
                                    let alpha = output.rgba(position.0, position.1)[3]
                                    if coverage.rgba(x, y)[3] == 255 {
                                        seeThrough += alpha < 255 ? 1 : 0
                                    } else if alpha != window.rgba(position.0, position.1)[3] {
                                        changedCorners += 1
                                    }
                                }
                            }
                            let what = "\(mode.label) \(name), window at \(opacity), shadow: \(!insets.isZero)"
                            XCTAssertEqual(seeThrough, 0, what)
                            XCTAssertEqual(changedCorners, 0, "as clear and as smooth as before, \(what)")
                        }
                    }
                }
            }
        }
    }

    /// Two terminals that differ only in what is covered give the same picture,
    /// whatever becomes of it, down to the last bit.
    func testNoOutputOfASeeThroughWindowTellsWhatWasCovered() throws {
        try withDefaults(Self.settings) {
            for insets in [WindowShadowInsets.zero, Self.shadow] {
                for opacity in [0.85, 0] {
                    for (name, place) in Self.places {
                        let captures = [7, 8].map { terminal(opacity: opacity, shadow: insets, seed: $0, under: place) }
                        XCTAssertGreaterThan(try PixelGrid(captures[0]).differences(from: try PixelGrid(captures[1])), 0)
                        for mode in CensorSecrecyTests.secretive {
                            let outputs = try captures.map { capture -> [PixelGrid] in
                                let view = try overlay(with: capture, shadow: insets)
                                view.annotations = [censor(mode, place)]
                                return try beautified(try XCTUnwrap(view.captureSelectedRegion()), view.beautifyConfig)
                            }
                            for (index, output) in ["copied", "beautified", "beautified with a shadow"].enumerated() {
                                XCTAssertEqual(outputs[0][index].differences(from: outputs[1][index]), 0,
                                               "\(output), \(mode.label) \(name), window at \(opacity), shadow: \(!insets.isZero)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// The picture, and the same on a clear canvas without and with Beautify's shadow.
    private func beautified(_ picture: NSImage, _ config: BeautifyConfig) throws -> [PixelGrid] {
        var config = config
        config.padding = 20
        config.backgroundEnabled = false
        return try [0, 40].reduce(into: [try PixelGrid(picture)]) { grids, radius in
            config.shadowRadius = radius
            grids.append(try PixelGrid(BeautifyRenderer.render(image: picture, config: config)))
        }
    }

    /// The old text would show through a translated line in the same way.
    func testATranslatedLineIsOpaqueToo() throws {
        try withDefaults(Self.settings) {
            let place = NSRect(x: 30, y: 20, width: 40, height: 20)
            let view = try overlay(with: terminal(opacity: 0.85, shadow: .zero, seed: 7, under: place), shadow: .zero)
            let line = Annotation(tool: .translateOverlay, startPoint: NSPoint(x: 50, y: 50), endPoint: NSPoint(x: 90, y: 70),
                                  color: .darkGray, strokeWidth: 1)
            line.text = "Text"
            view.annotations = [line]
            let output = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
            // Its own corners are round.
            let seeThrough = (24..<36).reduce(0) { count, y in count + (34..<66).filter { output.rgba($0, y)[3] < 255 }.count }
            XCTAssertEqual(seeThrough, 0)
        }
    }

    // MARK: - A picture with an alpha channel in the editor

    /// A removed background, a window's picture that is opened again, a PNG with
    /// clear parts from Finder: there the covers replace the pixels, alpha and all.
    func testAnEditorsOutputsCannotTellWhatWasCovered() throws {
        try withDefaults(Self.settings) {
            for opacity in [0.85, 0] {
                for (name, place) in Self.places {
                    let images = [7, 8].map {
                        NSImage(cgImage: terminal(opacity: opacity, shadow: .zero, seed: $0, under: place), size: Self.frame.size)
                    }
                    for mode in CensorSecrecyTests.secretive {
                        let outputs = try images.map { image -> [PixelGrid] in
                            let view = EditorView()
                            view.frame = NSRect(origin: .zero, size: Self.frame.size)
                            view.screenshotImage = image
                            view.applySelection(view.frame)
                            view.annotations = [CensorSecrecyTests.censor(mode, place)]
                            // What a project keeps of the original once its redactions are final.
                            let flat = try XCTUnwrap(ProjectRedactions.flatten(
                                [CensorSecrecyTests.censor(mode, place)], into: image))
                            return try beautified(try XCTUnwrap(view.captureSelectedRegion()), view.beautifyConfig)
                                + [try PixelGrid(flat.image)]
                        }
                        for (index, output) in ["exported", "beautified", "beautified with a shadow", "in a project"].enumerated() {
                            XCTAssertEqual(outputs[0][index].differences(from: outputs[1][index]), 0,
                                           "\(output), \(mode.label) \(name), picture at \(opacity)")
                        }
                    }
                }
            }
        }
    }
}
