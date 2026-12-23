import CoreGraphics
import XCTest

/// A window of 80 × 60 points on a display of 200 × 150, from the bottom left.
private let display = CGRect(x: 0, y: 0, width: 200, height: 150)
private let frame = CGRect(x: 60, y: 45, width: 80, height: 60)

/// The window on the frozen screen, and its own capture from after the click.
/// ScreenCaptureKit needs Screen Recording, so both are drawn here.
private struct Scene {
    var scale: CGFloat = 1
    var insets = WindowShadowInsets(top: 6, left: 8, bottom: 14, right: 8)
    var radius: CGFloat = 9
    var opacity: CGFloat = 1
    /// Where the window shows something else after the click.
    var changed = frame
    /// Where the window has nothing, not even something see-through.
    var gap = CGRect.zero
    /// What was on it, front to back: its own sheets and menus, and other windows.
    var attached: [CGRect] = []
    var others: [CGRect] = []

    func pixels(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    private func image(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage {
        ImageProbe.makeImage(width: Int(size.width * scale), height: Int(size.height * scale)) {
            $0.interpolationQuality = .none
            draw($0)
        }.backingCGImage!
    }

    /// Every pixel has a color of its own, so a shift or any resampling shows.
    /// In a see-through one some are opaque, like letters.
    private func noise(_ size: CGSize, seed: UInt64, opacity: CGFloat = 1) -> CGImage {
        var random = SeededGenerator(seed: seed)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let letters = CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: 12 * scale, dy: 12 * scale)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = random.next(), start = (y * width + x) * 4
                let alpha = value % 5 == 0 && letters.contains(CGPoint(x: x, y: y)) ? 1 : opacity
                for channel in 0..<3 {
                    bytes[start + channel] = UInt8(CGFloat((value >> UInt64(8 + 8 * channel)) & 0xff) * alpha)
                }
                bytes[start + 3] = UInt8(255 * alpha)
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    /// The window over its shadow, with its frame at `origin`.
    private func drawWindow(in context: CGContext, at origin: CGPoint, afterTheClick: Bool) {
        let content = image(frame.size) { context in
            let whole = pixels(CGRect(origin: .zero, size: frame.size))
            context.setBlendMode(.copy)
            context.draw(noise(frame.size, seed: 1, opacity: opacity), in: whole)
            context.saveGState()
            context.clip(to: pixels(changed.offsetBy(dx: -frame.minX, dy: -frame.minY)))
            context.draw(noise(frame.size, seed: afterTheClick ? 3 : 2, opacity: opacity), in: whole)
            context.restoreGState()
            if !gap.isEmpty { context.clear(pixels(gap.offsetBy(dx: -frame.minX, dy: -frame.minY))) }
        }
        let rect = pixels(CGRect(origin: origin, size: frame.size))
        if !insets.isZero {
            context.setFillColor(CGColor(gray: 0, alpha: 0.4))
            context.fill(insets.scaled(by: scale).outset(rect))
        }
        context.saveGState()
        context.addPath(outline(at: rect.origin))
        context.clip()
        context.draw(content, in: rect)
        context.restoreGState()
    }

    private func outline(at origin: CGPoint) -> CGPath {
        CGPath(roundedRect: CGRect(origin: origin, size: pixels(frame).size),
               cornerWidth: radius * scale, cornerHeight: radius * scale, transform: nil)
    }

    func screen() -> CGImage {
        image(display.size) { context in
            context.draw(noise(display.size, seed: 90), in: pixels(display))
            drawWindow(in: context, at: frame.origin, afterTheClick: false)
            for (seed, rect) in (attached + others).enumerated().reversed() {
                context.setFillColor(CGColor(gray: 0, alpha: 0.3))
                context.fill(pixels(rect.insetBy(dx: -10, dy: -10)))
                context.draw(noise(rect.size, seed: 50 + UInt64(seed)), in: pixels(rect))
            }
        }
    }

    func capture() -> ScreenCaptureManager.WindowCapture {
        let image = image(insets.outset(frame).size) {
            drawWindow(in: $0, at: CGPoint(x: insets.left, y: insets.bottom), afterTheClick: true)
        }
        return ScreenCaptureManager.WindowCapture(image: image, frame: global(frame), shadowInsets: insets, scale: scale)
    }

    /// `left` is where the display begins: a window can hang off it.
    func overlay(from left: CGFloat = 0) -> SnappedWindowCompositor.Overlay {
        let bounds = CGRect(x: 0, y: 0, width: display.width - left, height: display.height)
        return SnappedWindowCompositor.Overlay(
            origin: CGPoint(x: left, y: 0), primaryHeight: display.height, bounds: bounds,
            selection: frame.offsetBy(dx: -left, dy: 0).intersection(bounds),
            frozenScreen: screen().cropping(to: pixels(bounds.offsetBy(dx: left, dy: 0))))
    }

    var list: FrozenWindow {
        FrozenWindow(frame: global(frame), inFront: attached.map { neighbor($0, isAttached: true) }
            + others.map { neighbor($0) })
    }

    func window() -> SnappedWindowCompositor.Window {
        SnappedWindowCompositor.window(from: capture(), as: list, in: overlay())
    }

    /// One pixel of a picture of the window.
    struct Pixel {
        /// Its place on the display.
        let place: CGPoint
        /// How much of it the window covers: 255 inside, 0 in its shadow.
        let coverage: UInt8
        let isFrozenScreen: Bool
        let isOwnCapture: Bool
    }

    /// Where every pixel of a picture comes from.
    func pixels(of picture: CGImage) throws -> [Pixel] {
        let picture = try PixelGrid(picture), screen = try PixelGrid(screen()), capture = try PixelGrid(capture().image)
        let coverage = try PixelGrid(image(insets.outset(frame).size) {
            $0.addPath(outline(at: CGPoint(x: insets.left * scale, y: insets.bottom * scale)))
            $0.fillPath()
        })
        XCTAssertEqual([picture.width, picture.height], [capture.width, capture.height])
        let corner = pixels(insets.outset(frame)).origin
        return (0..<capture.height).flatMap { row in
            (0..<capture.width).map { column in
                let x = Int(corner.x) + column, y = Int(corner.y) + capture.height - 1 - row
                let color = picture.rgba(column, row)
                return Pixel(place: CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale),
                             coverage: coverage.rgba(column, row)[3],
                             isFrozenScreen: color == screen.rgba(x, screen.height - 1 - y),
                             isOwnCapture: color == capture.rgba(column, row))
            }
        }
    }
}

private func neighbor(_ rect: CGRect, isAttached: Bool = false, castsShadow: Bool = true) -> FrozenWindow.Neighbor {
    FrozenWindow.Neighbor(frame: global(rect), isAttached: isAttached, castsShadow: castsShadow)
}

/// CG counts from the top left.
private func global(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: display.height - rect.maxY, width: rect.width, height: rect.height)
}

/// A click on a window gives what the frozen screen showed: its own capture is
/// taken after the click, when popovers have closed and the content has moved on.
final class FrozenWindowTests: XCTestCase {

    private func assertIsWhatTheScreenShowed(_ window: SnappedWindowCompositor.Window, _ scene: Scene,
                                             _ message: String = "", line: UInt = #line) throws {
        let pixels = try scene.pixels(of: window.image)
        XCTAssertEqual(pixels.filter { $0.coverage == 255 && !$0.isFrozenScreen }.count, 0,
                       "inside the window, \(message)", line: line)
        // A menu that lies on a corner continues in its smooth edge.
        let edge = scene.attached.isEmpty ? 240 : 1
        XCTAssertEqual(pixels.filter { $0.coverage < edge && !$0.isOwnCapture }.count, 0,
                       "at its corners and in its shadow, \(message)", line: line)
        XCTAssertNil(window.screen, "the overlay shows it already, \(message)", line: line)
    }

    /// Nothing of the frozen screen is in it.
    private func assertIsItsOwnCapture(_ window: SnappedWindowCompositor.Window, _ scene: Scene,
                                       _ message: String = "", line: UInt = #line) throws {
        XCTAssertEqual(try PixelGrid(window.image).differences(from: try PixelGrid(scene.capture().image)), 0,
                       message, line: line)
        XCTAssertNotNil(window.screen, "the overlay has to show it as well, \(message)", line: line)
    }

    func testThePictureIsWhatTheFrozenScreenShowed() throws {
        for scale in [1, 2] as [CGFloat] {
            var scene = Scene(scale: scale)
            try assertIsWhatTheScreenShowed(scene.window(), scene, "with its shadow, scale \(scale)")
            scene.insets = .zero
            try assertIsWhatTheScreenShowed(scene.window(), scene, "without, scale \(scale)")
            // With what shines through it, as in the overlay.
            scene.opacity = 0.85
            try assertIsWhatTheScreenShowed(scene.window(), scene, "see-through, scale \(scale)")
        }
        let scene = Scene(), window = scene.window()
        XCTAssertEqual(window.frame, frame)
        XCTAssertEqual(window.shadowInsets, scene.insets)
        XCTAssertEqual(window.scale, 1)
    }

    /// They close when the overlay takes the keyboard, or at the click.
    func testAPopoverAndAMenuThatHaveClosedAreInThePicture() throws {
        var scene = Scene(attached: [CGRect(x: 70, y: 60, width: 30, height: 60), CGRect(x: 95, y: 30, width: 75, height: 40)])
        try assertIsWhatTheScreenShowed(scene.window(), scene, "with its shadow")
        scene.insets = .zero
        try assertIsWhatTheScreenShowed(scene.window(), scene, "without")
    }

    /// A display has a color space of its own, the capture needn't have the same.
    func testTheSmoothEdgeHasTheColorOfTheContent() throws {
        let orange = CGColor(srgbRed: 0.9, green: 0.5, blue: 0.2, alpha: 1)
        func bitmap(_ size: CGSize, _ space: CFString, windowAt origin: CGPoint) -> CGImage {
            let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpace(name: space)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.addPath(CGPath(roundedRect: CGRect(origin: origin, size: frame.size), cornerWidth: 20,
                                   cornerHeight: 20, transform: nil))
            context.setFillColor(orange)
            context.fillPath()
            return context.makeImage()!
        }
        let window = SnappedWindowCompositor.window(
            from: .init(image: bitmap(frame.size, CGColorSpace.sRGB, windowAt: .zero), frame: global(frame),
                        shadowInsets: .zero, scale: 1),
            as: FrozenWindow(frame: global(frame), inFront: []),
            in: .init(origin: .zero, primaryHeight: display.height, bounds: display, selection: frame,
                      frozenScreen: bitmap(display.size, CGColorSpace.displayP3, windowAt: frame.origin)))
        XCTAssertNil(window.screen, "it comes from the frozen screen")
        let picture = try PixelGrid(window.image)
        var edge = 0
        for y in 0..<picture.height {
            for x in 0..<picture.width where picture.rgba(x, y)[3] > 100 {
                let pixel = picture.rgba(x, y).map(Double.init)
                edge += pixel[3] < 255 ? 1 : 0
                for (channel, value) in [230.0, 128, 51].enumerated() {
                    XCTAssertEqual(pixel[channel] * 255 / pixel[3], value, accuracy: 4, "channel \(channel) at \(x), \(y)")
                }
            }
        }
        XCTAssertGreaterThan(edge, 40)
    }

    // MARK: - When its own capture is the whole picture

    func testAWindowThatWasCoveredIsWholeInItsOwnCapture() throws {
        let scene = Scene(others: [CGRect(x: 110, y: 40, width: 80, height: 50)])
        try assertIsItsOwnCapture(scene.window(), scene)
    }

    /// It would be a dark edge in the picture.
    func testNorDoesTheShadowOfAWindowBesideItGetIn() throws {
        var scene = Scene(others: [CGRect(x: 145, y: 40, width: 40, height: 60)])
        try assertIsItsOwnCapture(scene.window(), scene, "its shadow ends 5 points inside")
        scene.others = [CGRect(x: 152, y: 40, width: 40, height: 60)]
        // The window itself hasn't changed where that shadow might have been.
        scene.changed = CGRect(x: 62, y: 50, width: 10, height: 50)
        try assertIsWhatTheScreenShowed(scene.window(), scene, "its shadow ends before the window")
    }

    /// Apps keep clear windows on top of everything: a strip at the side of the
    /// display, a line along its edge, a guard over all of it.
    func testAClearWindowInFrontDoesNotCoverIt() throws {
        let scene = Scene(changed: CGRect(x: 80, y: 60, width: 20, height: 20))
        func window(inFront clear: CGRect, castsShadow: Bool = true) -> SnappedWindowCompositor.Window {
            SnappedWindowCompositor.window(
                from: scene.capture(),
                as: FrozenWindow(frame: global(frame), inFront: [neighbor(clear, castsShadow: castsShadow)]),
                in: scene.overlay())
        }
        try assertIsWhatTheScreenShowed(window(inFront: CGRect(x: 120, y: 30, width: 60, height: 90)), scene, "a strip")
        try assertIsWhatTheScreenShowed(
            window(inFront: CGRect(x: 0, y: 45, width: 200, height: 1), castsShadow: false), scene, "a line")
        // What has changed under it could as well be something on the window.
        try assertIsItsOwnCapture(window(inFront: display), scene, "a guard, with something moving on the window")
        let still = Scene(changed: .zero, others: [])
        try assertIsWhatTheScreenShowed(SnappedWindowCompositor.window(
            from: still.capture(), as: FrozenWindow(frame: global(frame), inFront: [neighbor(display)]),
            in: still.overlay()), still, "a guard, and nothing moves")
    }

    /// What shines through a see-through window isn't something on it.
    func testAClearWindowInFrontOfASeeThroughOne() throws {
        var scene = Scene(insets: .zero, opacity: 0.85, changed: .zero)
        let frozen = FrozenWindow(frame: global(frame), inFront: [neighbor(CGRect(x: 120, y: 30, width: 60, height: 90))])
        try assertIsWhatTheScreenShowed(
            SnappedWindowCompositor.window(from: scene.capture(), as: frozen, in: scene.overlay()), scene)
        scene.others = [CGRect(x: 120, y: 30, width: 60, height: 90)]
        try assertIsItsOwnCapture(scene.window(), scene, "and this is")
    }

    func testAWindowThatIsNotWhereItWasKeepsItsOwnCapture() throws {
        let scene = Scene(attached: [CGRect(x: 70, y: 60, width: 30, height: 60)])
        let sheet = scene.list.inFront
        for (what, frozen) in [
            ("it has moved", FrozenWindow(frame: global(frame.offsetBy(dx: 6, dy: 0)), inFront: sheet)),
            ("it has another size", FrozenWindow(frame: global(frame.insetBy(dx: 0, dy: 2)), inFront: sheet)),
            ("it is new", nil),
        ] {
            try assertIsItsOwnCapture(
                SnappedWindowCompositor.window(from: scene.capture(), as: frozen, in: scene.overlay()), scene, what)
        }
    }

    /// Never a mix that doesn't fit: pixels between pixels, or of another size.
    func testAFrozenScreenThatDoesNotFitIsNotUsed() throws {
        let scene = Scene(), screen = scene.screen()
        let part = screen.cropping(to: CGRect(x: 80, y: 0, width: 120, height: 150))
        try assertIsItsOwnCapture(SnappedWindowCompositor.window(from: scene.capture(), as: scene.list, in: .init(
            origin: CGPoint(x: 80, y: 0), primaryHeight: 150, bounds: CGRect(x: 0, y: 0, width: 120, height: 150),
            selection: CGRect(x: 0, y: 45, width: 60, height: 60), frozenScreen: part)), scene, "it hangs off the display")

        let fine = Scene(scale: 2)
        try assertIsItsOwnCapture(SnappedWindowCompositor.window(
            from: fine.capture(), as: fine.list, in: scene.overlay()), fine, "captured at another scale")

        let capture = scene.capture(), between = global(frame).offsetBy(dx: 0.5, dy: 0)
        try assertIsItsOwnCapture(SnappedWindowCompositor.window(
            from: .init(image: capture.image, frame: between, shadowInsets: capture.shadowInsets, scale: 1),
            as: FrozenWindow(frame: between, inFront: []), in: scene.overlay()), scene, "between two pixels")

        let measured = WindowShadowInsets(top: 6, left: 8, bottom: 15, right: 8)
        try assertIsItsOwnCapture(SnappedWindowCompositor.window(
            from: .init(image: capture.image, frame: capture.frame, shadowInsets: measured, scale: 1),
            as: scene.list, in: scene.overlay()), scene, "its size is off by a pixel")
    }

    /// Like the one between a simulated phone and its title bar: the desktop
    /// showed in it.
    func testAGapInAWindowStaysClear() throws {
        for insets in [Scene().insets, .zero] {
            let scene = Scene(insets: insets, gap: CGRect(x: 60, y: 82, width: 80, height: 2))
            try assertIsItsOwnCapture(scene.window(), scene, "shadow \(!insets.isZero)")
        }
    }

    /// It is a window of its own, and the page can be clear under it.
    func testTheToolbarOfAFullScreenAppIsInThePicture() throws {
        let toolbar = CGRect(x: 60, y: 77, width: 80, height: 28)
        var scene = Scene(insets: .zero, radius: 0, gap: toolbar, attached: [toolbar])
        try assertIsWhatTheScreenShowed(scene.window(), scene)
        // When something covers the window, the page comes from its own capture.
        for height in [30, 50] as [CGFloat] {  // up to the toolbar, and on it
            let other = CGRect(x: 110, y: 40, width: 80, height: height)
            scene.others = [other]
            let pixels = try scene.pixels(of: scene.window().image)
            func isToolbar(_ pixel: Scene.Pixel) -> Bool {
                toolbar.contains(pixel.place) && !other.contains(pixel.place)
            }
            XCTAssertEqual(pixels.filter { isToolbar($0) && !$0.isFrozenScreen }.count, 0, "a hole for the toolbar, \(height)")
            XCTAssertEqual(pixels.filter { !isToolbar($0) && !$0.isOwnCapture }.count, 0, "the page, \(height)")
        }
    }

    // MARK: - Other apps' windows

    /// A sheet is cut out of the frozen screen with the shadow around it, and
    /// another app's window can lie in both.
    func testAnotherAppsWindowNeverGetsInWithASheet() throws {
        let sheet = CGRect(x: 78, y: 62, width: 36, height: 36), other = CGRect(x: 100, y: 52, width: 70, height: 26)
        // All of the window on the display, and only its part right of x = 70.
        for left in [0, 70] as [CGFloat] {
            let scene = Scene(attached: [sheet], others: [other])
            let window = SnappedWindowCompositor.window(from: scene.capture(), as: scene.list, in: scene.overlay(from: left))
            let pixels = try scene.pixels(of: window.image).filter { $0.coverage == 255 && $0.place.x > left }
            XCTAssertEqual(pixels.filter { other.contains($0.place) && !$0.isOwnCapture }.count, 0,
                           "pieces of it, the display from \(left)")
            XCTAssertEqual(pixels.filter { !other.contains($0.place) && sheet.contains($0.place) && !$0.isFrozenScreen }.count, 0,
                           "holes in the sheet, the display from \(left)")
            XCTAssertEqual(pixels.filter { !$0.isFrozenScreen && !$0.isOwnCapture }.count, 0, "a mix, the display from \(left)")
        }
    }

    /// Some apps show such things in a window as large as the display.
    func testANotificationIsNotTakenForACoverOfASheet() throws {
        let sheet = CGRect(x: 78, y: 62, width: 36, height: 30), notification = CGRect(x: 118, y: 88, width: 70, height: 40)
        // The button of a popover looks different once that has closed.
        var scene = Scene(changed: CGRect(x: 118, y: 66, width: 12, height: 12), attached: [sheet])
        let list = FrozenWindow(frame: global(frame), inFront: [neighbor(display), neighbor(sheet, isAttached: true)])
        func window(from left: CGFloat = 0) -> SnappedWindowCompositor.Window {
            SnappedWindowCompositor.window(from: scene.capture(), as: list, in: scene.overlay(from: left))
        }
        try assertIsWhatTheScreenShowed(window(), scene, "none on the window")
        // What hangs off the display comes from its own capture, the sheet doesn't.
        let pixels = try scene.pixels(of: window(from: 70).image).filter { $0.coverage == 255 && $0.place.x > 70 }
        XCTAssertEqual(pixels.filter { sheet.contains($0.place) && !$0.isFrozenScreen }.count, 0)
        scene.others = [notification]
        try assertIsItsOwnCapture(window(), scene, "one on it, next to the sheet")
    }

    // MARK: - The window list

    private func listed(_ id: CGWindowID, pid: pid_t = 1, name: String? = nil, layer: Int = 0,
                        _ bounds: CGRect) -> WindowSelectionCandidate {
        WindowSelectionCandidate(id: id, ownerPID: pid, layer: layer, bounds: bounds, title: name)
    }

    func testAWindowsSheetsPopoversAndMenusBelongToIt() throws {
        let window = CGRect(x: 100, y: 100, width: 400, height: 300)
        let sheet = CGRect(x: 200, y: 130, width: 200, height: 100)
        let popover = CGRect(x: 420, y: 300, width: 120, height: 90)
        let menu = CGRect(x: 110, y: 120, width: 90, height: 160)
        let list = [
            listed(1, name: "", layer: 101, menu),
            listed(2, name: "Save", sheet),
            listed(3, popover),
            listed(4, name: "Second document", CGRect(x: 150, y: 150, width: 400, height: 300)),
            listed(5, pid: 2, CGRect(x: 200, y: 200, width: 100, height: 100)),
            listed(8, name: "", CGRect(x: 90, y: 90, width: 420, height: 320)),
            listed(9, CGRect(x: 700, y: 100, width: 50, height: 50)),
            listed(7, name: "Document", window),
            listed(10, CGRect(x: 120, y: 120, width: 50, height: 50)),
        ]
        let frozen = try XCTUnwrap(FrozenWindow(7, in: list))
        XCTAssertEqual(frozen.frame, window)
        XCTAssertEqual(frozen.attached, [menu, sheet, popover],
                       "not a second document, another app, a full-size helper, one elsewhere or behind")
        XCTAssertNil(FrozenWindow(99, in: list))
    }

    /// Since macOS 26 the window of an alert has a clear margin of 75 points, so it is
    /// larger than a small window it belongs to.
    func testAnAlertLargerThanItsWindowDoesNotCoverIt() throws {
        let window = CGRect(x: 100, y: 100, width: 300, height: 200), alert = window.insetBy(dx: -55, dy: -33)
        let larger = alert.offsetBy(dx: 9, dy: 9)
        let frozen = try XCTUnwrap(FrozenWindow(7, in: [
            listed(1, pid: 2, alert), listed(2, name: "", alert), listed(3, name: "Larger document", larger),
            listed(7, name: "Document", window),
        ]))
        XCTAssertEqual(frozen.covers { _, _ in false }.map(\.frame), [alert, larger],
                       "another app's window and another document do, its own alert doesn't")
    }

    /// Capturing a display takes a third of a second. A notification that comes
    /// meanwhile can be on it, and so can a popover that goes.
    func testWindowsThatCameOrWentDuringTheCaptureCount() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let before = [listed(3, bounds), listed(7, name: "Document", bounds)]
        let now = [listed(20, pid: getpid(), bounds), listed(11, pid: 2, bounds), listed(7, name: "Document", bounds)]
        XCTAssertEqual(FrozenWindow.adding(now, to: before).map(\.id), [11, 3, 7], "not the overlay of another display")
    }

    /// Its window is as large as the display and lies on top of every other.
    func testTheDockCoversOnlyWhereItIs() {
        let display = CGRect(x: 1500, y: 0, width: 1500, height: 970), other = CGRect(x: 0, y: 0, width: 1500, height: 970)
        let window = listed(3, name: "Document", display)
        func dock(visible: CGRect) -> [CGRect] {
            let list = FrozenWindow.withoutClearDock(
                [listed(1, layer: 20, display), window], displays: [(other, other), (display, visible)])
            XCTAssertEqual(list.last, window)
            return list.dropLast().map(\.bounds)
        }
        let atTheBottom = CGRect(x: 1500, y: 28, width: 1500, height: 870)
        XCTAssertEqual(dock(visible: atTheBottom), [CGRect(x: 1500, y: 898, width: 1500, height: 72)])
        let onTheLeft = CGRect(x: 1553, y: 28, width: 1447, height: 942)
        XCTAssertEqual(dock(visible: onTheLeft), [CGRect(x: 1500, y: 0, width: 53, height: 970)])
        // One that hides leaves the edge a few points, and may be out at any of them.
        let hidden = CGRect(x: 1500, y: 28, width: 1500, height: 938)
        XCTAssertEqual(dock(visible: hidden), [
            CGRect(x: 1500, y: 0, width: 128, height: 970), CGRect(x: 2872, y: 0, width: 128, height: 970),
            CGRect(x: 1500, y: 842, width: 1500, height: 128)])
    }

    /// What lies on top of a large window on a Mac with a few helper apps: the
    /// menu bar and the Dock beside it, a line along its lower edge, a strip.
    func testWhereACoverIsLookedFor() throws {
        let window = CGRect(x: 56, y: 30, width: 1436, height: 937)
        let list = [
            listed(1, pid: 2, layer: 24, CGRect(x: 0, y: 0, width: 1496, height: 28)),
            listed(2, pid: 3, layer: 20, CGRect(x: 0, y: 0, width: 53, height: 967)),
            listed(3, pid: 4, layer: 8, CGRect(x: 0, y: 28, width: 1496, height: 1)),
            listed(4, pid: 4, layer: 8, CGRect(x: -119, y: 966, width: 1920, height: 1)),
            listed(5, pid: 5, layer: 5, CGRect(x: 1464, y: 50, width: 35, height: 873)),
            listed(6, layer: 101, CGRect(x: 1300, y: 100, width: 150, height: 300)),
            listed(7, name: "Document", window),
        ]
        let frozen = try XCTUnwrap(FrozenWindow(7, in: list))
        var places: [CGRect] = []
        XCTAssertEqual(frozen.covers { place, _ in places.append(place); return true }, [])
        XCTAssertEqual(places, [
            CGRect(x: 56, y: 966, width: 1436, height: 1),
            // Up to 80 points around the menu there is its shadow.
            CGRect(x: 1464, y: 480, width: 28, height: 443),
        ])
        XCTAssertEqual(frozen.covers { place, _ in place.height == 1 }, [frozen.inFront[4]])
        // Nothing can be said about a window that lies entirely under the menu.
        let under = FrozenWindow(frame: window, inFront: [
            neighborOnTop(CGRect(x: 1300, y: 100, width: 150, height: 300), isAttached: true),
            neighborOnTop(CGRect(x: 1310, y: 120, width: 60, height: 60)),
        ])
        XCTAssertEqual(under.covers { _, _ in true }, [under.inFront[1]])
    }

    func testASheetComesWithItsShadowAndWithoutOtherWindows() {
        let window = CGRect(x: 0, y: 0, width: 900, height: 700), sheet = CGRect(x: 300, y: 200, width: 300, height: 200)
        func areas(_ other: CGRect, _ shown: CGRect? = nil) -> [CGRect] {
            let frozen = FrozenWindow(frame: window, inFront: [neighborOnTop(other), neighborOnTop(sheet, isAttached: true)])
            return frozen.attachedAreas(without: [frozen.inFront[0]]) { place, _ in !place.intersects(shown ?? other) }
        }
        func whole(_ areas: [CGRect]) -> CGRect { areas.reduce(CGRect.null) { $0.union($1) } }
        let withShadow = CGRect(x: 220, y: 120, width: 460, height: 360)
        XCTAssertEqual(whole(areas(CGRect(x: 800, y: 600, width: 300, height: 300))), withShadow)
        // The shadow of a window at x = 660 begins 2 points beside the sheet.
        XCTAssertEqual(whole(areas(CGRect(x: 660, y: 0, width: 300, height: 700))), CGRect(x: 220, y: 120, width: 382, height: 360))
        // One on a corner of the sheet takes that corner, and nothing else of it.
        let corner = CGRect(x: 550, y: 350, width: 300, height: 300), left = areas(corner)
        XCTAssertFalse(left.contains { $0.intersects(corner) })
        for point in [CGPoint(x: 301, y: 201), CGPoint(x: 549, y: 399), CGPoint(x: 599, y: 349)] {
            XCTAssertTrue(left.contains { $0.contains(point) }, "\(point)")
        }
        // A window as large as the display is where something of it shows.
        let all = CGRect(x: -100, y: -100, width: 2000, height: 1500)
        XCTAssertEqual(whole(areas(all, CGRect(x: 600, y: 10, width: 280, height: 70))), withShadow)
        XCTAssertEqual(areas(all, CGRect(x: 500, y: 60, width: 280, height: 70)), [])
    }

    private func neighborOnTop(_ frame: CGRect, isAttached: Bool = false) -> FrozenWindow.Neighbor {
        FrozenWindow.Neighbor(frame: frame, isAttached: isAttached, castsShadow: true)
    }

    func testARectWithoutAnother() {
        let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(rect.subtracting(CGRect(x: 20, y: 0, width: 5, height: 5)), [rect])
        XCTAssertEqual(rect.subtracting(rect.insetBy(dx: -1, dy: -1)), [])
        let around = rect.subtracting(CGRect(x: 2, y: 3, width: 4, height: 5))
        XCTAssertEqual(around.reduce(0) { $0 + $1.width * $1.height }, 80)
        XCTAssertEqual(around.reduce(CGRect.null) { $0.union($1) }, rect)
    }
}
