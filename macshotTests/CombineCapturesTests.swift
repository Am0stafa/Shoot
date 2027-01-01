import Cocoa
import XCTest

/// Marking captures in the history panel, and the window that arranges them.
@MainActor
final class CombineCapturesTests: XCTestCase {

    private let settings: [String: Any?] = [
        "combineArrangement": nil, "combineSpacing": nil, "combineMatchesSizes": nil, "combineBackground": nil, "combineColor": nil,
        "beautifyMode": nil, "beautifyStyleIndex": 0, "beautifyPadding": nil, "beautifyCornerRadius": nil, "beautifyShadowRadius": nil,
        "beautifyBgBlur": nil, "beautifyBackgroundEnabled": nil, "beautifyCustomBgImageData": nil,
    ]

    // MARK: - Marks

    func testCapturesAreNumberedInTheOrderTheyWereMarked() {
        var marks = HistoryMarks()
        XCTAssertFalse(marks.isActive)
        for id in ["c", "a", "b"] { marks.toggle(id) }
        XCTAssertEqual(["a", "b", "c", "d"].map(marks.number), [2, 3, 1, nil])
        marks.toggle("a")
        XCTAssertEqual(["a", "b", "c"].map(marks.number), [nil, 2, 1])
        XCTAssertTrue(marks.isEnough)
        marks.toggle("b")
        XCTAssertFalse(marks.isEnough, "one is no combination")
        marks.toggle("c")
        XCTAssertFalse(marks.isActive, "a click copies again")
    }

    func testARangeGoesFromTheLastMarkedOne() {
        let shown = ["a", "b", "c", "d", "e", "f"]
        var marks = HistoryMarks()
        marks.extend(to: "b", in: shown)
        XCTAssertEqual(marks.ids, ["b"], "nothing was marked, so it is only this one")
        marks.extend(to: "d", in: shown)
        XCTAssertEqual(marks.ids, ["b", "c", "d"])
        marks.clear()
        marks.toggle("e")
        marks.extend(to: "c", in: shown)
        XCTAssertEqual(marks.ids, ["e", "d", "c"], "in the direction of the range")
        marks.extend(to: "f", in: shown)
        XCTAssertEqual(marks.ids, ["e", "d", "c", "f"], "none is marked twice")
        marks.extend(to: "f", in: ["a", "f"])
        XCTAssertEqual(marks.ids, ["e", "d", "c", "f"], "nor unmarked")
    }

    func testMarksOfDeletedCapturesAreForgotten() {
        var marks = HistoryMarks()
        for id in ["a", "b", "c"] { marks.toggle(id) }
        marks.keep(["a", "c"])
        XCTAssertEqual(marks.ids, ["a", "c"])
        marks.keep(["a"])
        marks.extend(to: "d", in: ["a", "b", "c", "d"])
        XCTAssertEqual(marks.ids, ["a", "d"], "the range has lost its beginning")
    }

    func testTheEditorsOwnPictureComesFirst() {
        var marks = HistoryMarks()
        marks.isForEditor = true
        XCTAssertTrue(marks.isActive, "from the beginning")
        XCTAssertFalse(marks.isEnough)
        marks.toggle("a")
        XCTAssertEqual(marks.number(of: "a"), 2)
        XCTAssertTrue(marks.isEnough)
        marks.clear()
        XCTAssertTrue(marks.isActive)
    }

    func testAnAnimationCanNotBeMarked() {
        func entry(_ type: String) -> HistoryEntry {
            HistoryEntry(id: type, fileExtension: type, timestamp: Date(), pixelWidth: 1, pixelHeight: 1)
        }
        XCTAssertEqual(["png", "jpg", "gif"].map { HistoryMarks.canMark(entry($0)) }, [true, true, false])
    }

    // MARK: - Choices

    func testChoicesAreRemembered() {
        withDefaults(settings) {
            XCTAssertEqual(CombineChoices.saved, CombineChoices())
            var choices = CombineChoices()
            choices.arrangement = .grid
            choices.spacing = 42
            choices.matchesSizes = true
            choices.background = .none
            choices.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            choices.save()
            XCTAssertEqual(CombineChoices.saved, choices)
        }
        withDefaults(settings.merging(["combineArrangement": 9, "combineSpacing": -5.0, "combineBackground": 7, "combineColor": "x"]) { $1 }) {
            XCTAssertEqual(CombineChoices.saved, { var choices = CombineChoices(); choices.spacing = 0; return choices }(), "from another version")
        }
    }

    /// The window has no capture overlay to ask for them.
    func testBeautifyLooksAsItWouldInACapture() throws {
        let image = try XCTUnwrap(ImageProbe.solidImage(width: 8, height: 8).tiffRepresentation)
        for style in [["beautifyStyleIndex": 0], ["beautifyStyleIndex": 3, "beautifyMode": 1, "beautifyPadding": 20.4, "beautifyCornerRadius": 3.0,
                                                   "beautifyShadowRadius": 7.0, "beautifyBackgroundEnabled": false],
                      ["beautifyStyleIndex": -1, "beautifyCustomBgImageData": image, "beautifyBgBlur": 4.0]] as [[String: Any?]] {
            withDefaults(settings.merging(style) { $1 }) {
                let view = OverlayView()
                view.reloadSavedSettings()
                view.ensureCustomBeautifyBackgroundLoaded()
                var (expected, saved) = (view.beautifyConfig, BeautifyConfig.saved)
                // Two copies of one picture are described by where they are in memory.
                let blurred = [expected, saved].map { $0.cachedBackgroundCGImage.map { NSImage(cgImage: $0, size: .zero) } }
                XCTAssertEqual(blurred[0].map(FieldDescriber.describe), blurred[1].map(FieldDescriber.describe))
                expected.cachedBackgroundCGImage = nil
                saved.cachedBackgroundCGImage = nil
                XCTAssertEqual(Reflect.describedProperties(of: saved), Reflect.describedProperties(of: expected))
            }
        }
    }

    // MARK: - The window

    /// For the whole test, also while it waits for a picture.
    private func use(_ values: [String: Any?]) {
        let defaults = UserDefaults.standard
        let before = values.keys.map { ($0, defaults.object(forKey: $0)) }
        addTeardownBlock { @MainActor in before.forEach { defaults.set($0.1, forKey: $0.0) } }
        for (key, value) in values { defaults.set(value, forKey: key) }
    }

    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    private func capture(_ width: Int, _ height: Int, _ color: CGColor, density: CGFloat = 1) throws -> CombinableCapture {
        let image = ImageProbe.solidImage(width: width, height: height, color: color)
        image.size = NSSize(width: CGFloat(width) / density, height: CGFloat(height) / density)
        return try XCTUnwrap(CombinableCapture(image: image))
    }

    private func finish(_ view: CombineView) async throws -> NSImage {
        var finished: NSImage?
        view.onFinish = { finished = $0 }
        view.openButton.performClick(nil)
        await view.rendering?.value
        return try XCTUnwrap(finished)
    }

    func testThePictureThatOpensHasTheFullSize() async throws {
        use(settings)
        let view = CombineView([try capture(80, 60, red, density: 2), try capture(30, 30, blue)])
        XCTAssertEqual(view.result.stringValue, "236 × 124", "16 pt between and around, at 2x")
        let picture = try await finish(view)
        XCTAssertEqual(picture.size, NSSize(width: 118, height: 62))
        let grid = try PixelGrid(picture)
        XCTAssertEqual([grid.width, grid.height], [236, 124])
        XCTAssertEqual(grid.rgba(32, 32), [255, 0, 0, 255])
        XCTAssertEqual(grid.rgba(144, 32), [0, 0, 255, 255])
        XCTAssertEqual(grid.rgba(120, 40), [255, 255, 255, 255])
    }

    func testTheControlsChangeThePictureAndAreRemembered() async throws {
        use(settings)
        let view = CombineView([try capture(40, 30, red), try capture(20, 20, blue)])
        XCTAssertEqual(view.sameSize.title, L("Same height"))
        view.arrangement.selectedSegment = 1
        view.arrangement.sendAction(view.arrangement.action, to: view.arrangement.target)
        XCTAssertEqual(view.sameSize.title, L("Same width"))
        view.sameSize.performClick(nil)
        view.spacing.doubleValue = 4.4
        view.spacing.sendAction(view.spacing.action, to: view.spacing.target)
        view.background.selectItem(at: CombineChoices.Background.none.rawValue)
        view.background.sendAction(view.background.action, to: view.background.target)
        XCTAssertEqual(view.result.stringValue, "20 × 39")
        XCTAssertTrue(view.color.isHidden)

        let grid = try PixelGrid(try await finish(view))
        XCTAssertEqual([grid.rgba(10, 5), grid.rgba(10, 17), grid.rgba(10, 25)], [[255, 0, 0, 255], [0, 0, 0, 0], [0, 0, 255, 255]])
        XCTAssertEqual(CombineView([try capture(40, 30, red), try capture(20, 20, blue)]).result.stringValue, "20 × 39")
    }

    func testDraggingSwapsTwoCaptures() async throws {
        use(settings)
        let view = CombineView([try capture(40, 30, red), try capture(20, 20, blue)])
        view.layoutSubtreeIfNeeded()
        func drag(from start: Int, to end: Int?) {
            func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.preview.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func middle(_ index: Int) -> NSPoint {
                let frame = view.preview.frame(ofCapture: index)
                return NSPoint(x: frame.midX, y: frame.midY)
            }
            view.preview.mouseDown(with: event(.leftMouseDown, middle(start)))
            let target = end.map(middle) ?? NSPoint(x: 1, y: 1)
            view.preview.mouseDragged(with: event(.leftMouseDragged, target))
            view.preview.mouseUp(with: event(.leftMouseUp, target))
        }
        drag(from: 0, to: nil)
        drag(from: 1, to: 1)
        XCTAssertEqual(view.arranged?.places.map(\.width), [40, 20])
        drag(from: 0, to: 1)
        XCTAssertEqual(view.arranged?.places.map(\.width), [20, 40])
        let grid = try PixelGrid(try await finish(view))
        XCTAssertEqual(grid.rgba(20, 20), [0, 0, 255, 255])
    }

    /// Its padding goes around, its corners and its shadow to every capture.
    func testBeautifyIsAroundEveryCapture() async throws {
        use(settings.merging(["combineBackground": 2, "combineSpacing": 30.0, "beautifyPadding": 20.0,
                              "beautifyCornerRadius": 8.0, "beautifyShadowRadius": 12.0]) { $1 })
        let captures = [try capture(60, 40, red), try capture(60, 40, blue)]
        let view = CombineView(captures)
        XCTAssertEqual(view.result.stringValue, "190 × 80")
        let grid = try PixelGrid(try await finish(view))
        XCTAssertEqual([grid.width, grid.height], [190, 80])
        XCTAssertEqual(grid.rgba(50, 40), [255, 0, 0, 255])
        XCTAssertEqual(grid.rgba(140, 40), [0, 0, 255, 255])

        let alone = CGContext(data: nil, width: 190, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var config = BeautifyConfig.saved
        config.bgRadius = 0
        BeautifyRenderer.drawGradientBackground(
            in: NSRect(x: 0, y: 0, width: 190, height: 80), config: config, context: alone,
            prerenderedMesh: BeautifyRenderer.prerenderBackground(config: config, width: 190, height: 80))
        let background = try PixelGrid(try XCTUnwrap(alone.makeImage()))
        func light(_ grid: PixelGrid, _ x: Int, _ y: Int) -> Int { grid.rgba(x, y)[...2].reduce(0) { $0 + Int($1) } }
        // Beside a capture and in its cut off corner is the background, with the shadow on it.
        XCTAssertLessThan(light(grid, 82, 45), light(background, 82, 45), "beside")
        XCTAssertLessThan(light(grid, 20, 59), light(background, 20, 59), "corner")
        XCTAssertEqual(light(grid, 2, 2), light(background, 2, 2), accuracy: 30, "far from both")
    }

    func testWhatCanNotBeSavedCanNotBeOpened() throws {
        try withDefaults(settings) {
            XCTAssertFalse(CombineView([try capture(10, 10, red)]).openButton.isEnabled, "one is no combination")
            let view = CombineView([try capture(10, 10, red), try capture(20, 10, blue)])
            XCTAssertTrue(view.openButton.isEnabled)
            let huge = CombinableCapture(size: PictureSize(width: 20_000, height: 10_000))
            let tooLarge = CombineView([huge, huge])
            XCTAssertFalse(tooLarge.openButton.isEnabled)
            XCTAssertEqual(tooLarge.result.stringValue, L("That is too large."))
        }
    }

    func testAFailureIsReported() async throws {
        use(settings)
        let damaged = CombinableCapture(size: PictureSize(width: 10, height: 10))
        let view = CombineView([damaged, try capture(10, 10, red)])
        var hasFailed = false
        view.onFailure = { hasFailed = true }
        view.onFinish = { _ in XCTFail("a capture is missing in it") }
        view.openButton.performClick(nil)
        await view.rendering?.value
        XCTAssertTrue(hasFailed)
        XCTAssertTrue(view.openButton.isEnabled, "to try again")
    }
}

private extension CombinableCapture {
    /// A damaged one: its size is known, but there are no pixels.
    nonisolated init(size: PictureSize) {
        self.init(size: size, density: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, pixels: { nil }, preview: { _ in nil })
    }
}
