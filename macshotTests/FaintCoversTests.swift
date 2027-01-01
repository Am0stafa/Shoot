import Cocoa
import XCTest

/// Large letters can still be made out under Pixelate and Blur. Whoever reads the text of a finished
/// picture has to know where that is, also when it moved, is magnified or became part of the picture.
@MainActor
final class FaintCoversTests: XCTestCase {

    private let settings: [String: Any?] = CensorSecrecyTests.settings.merging([
        "snapGuidesEnabled": false, "historySize": 20, "historyUnlimited": false, "beautifyStyleIndex": 0,
        RedactedCapturePolicy.keepsEditableKey: nil,
    ]) { $1 }

    private func shape(_ tool: AnnotationTool, _ rect: NSRect, alpha: CGFloat = 1, censor: CensorMode = .pixelate) -> Annotation {
        let shape = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                               color: .black.withAlphaComponent(alpha), strokeWidth: 0)
        shape.rectFillStyle = .fill
        shape.censorMode = censor
        return shape
    }

    private func canvas(_ annotations: [Annotation] = []) -> OverlayView {
        let view = CensorSecrecyTests.canvas(EditorView(), CensorSecrecyTests.capture(scale: 2, seed: 7, underAnyOf: []))
        view.showToolbars = false
        for annotation in annotations { PixelateToolHandler().commitAnnotation(annotation, canvas: view) }
        return view
    }

    // MARK: - Among annotations

    private let place = NSRect(x: 20, y: 15, width: 24, height: 18)

    func testOnlyWhatStillShowsSomethingCounts() {
        for mode in CensorMode.allCases {
            let expected = mode == .pixelate || mode == .blur ? [place] : []
            XCTAssertEqual([shape(.pixelate, place, censor: mode)].faintCovers, expected, "\(mode)")
        }
        XCTAssertEqual([shape(.blur, place)].faintCovers, [place], "from an older version")
        for tool in [AnnotationTool.filledRectangle, .rectangle, .ellipse] {
            for (alpha, expected) in [(1, []), (0.95, []), (0.85, [place]), (0.3, [])] as [(CGFloat, [NSRect])] {
                XCTAssertEqual([shape(tool, place, alpha: alpha)].faintCovers, expected, "\(tool), opacity \(alpha)")
            }
        }
        XCTAssertEqual([shape(.arrow, place), shape(.highlight, place)].faintCovers, [], "these hide nothing")
    }

    func testALensThatMagnifiesOneIsOneToo() {
        let lens = NSRect(x: 60, y: 30, width: 30, height: 30)
        let loupe = shape(.loupe, lens)
        for (source, expected) in [(NSRect(x: 30, y: 20, width: 15, height: 15), [place, lens]), (NSRect(x: 60, y: 1, width: 15, height: 15), [place])] {
            loupe.loupeSourceRect = source
            XCTAssertEqual([shape(.pixelate, place), loupe].faintCovers, expected)
            XCTAssertEqual([shape(.pixelate, place, censor: .solid), loupe].faintCovers, [])
        }
    }

    func testMovedPixelsTakeTheirCoverAlong() throws {
        try withDefaults(settings) {
            let censor = shape(.pixelate, place)
            let view = canvas([censor])
            let area = shape(.moveArea, place.insetBy(dx: -4, dy: -4))
            view.selectFramedArea(area)
            view.selectAnnotations([area])
            view.nudgeSelectedAnnotations(by: NSPoint(x: 40, y: 20))
            XCTAssertEqual(area.movedPixelsRect.origin, NSPoint(x: 56, y: 31))
            let copy = view.detachedCopy(of: area)
            copy.moveWithImage(dx: -50, dy: 0)
            view.annotations.append(copy)
            view.deleteAnnotations([censor])
            XCTAssertEqual(view.annotations.faintCovers, [area.movedPixelsRect, copy.movedPixelsRect],
                           "the blocks are in these pixels, and the censor is gone")

            let clean = canvas()
            let other = shape(.moveArea, place)
            clean.selectFramedArea(other)
            clean.selectAnnotations([other])
            clean.nudgeSelectedAnnotations(by: NSPoint(x: 40, y: 20))
            XCTAssertTrue(other.isMovedArea)
            XCTAssertEqual(clean.annotations.faintCovers, [], "nothing was covered")
        }
    }

    // MARK: - On the finished picture

    /// Red on white, exactly under the censor, shows where that is in the output.
    func testTheyAreFoundOnEveryOutput() throws {
        try withDefaults(settings) {
            let secret = NSRect(x: 60, y: 40, width: 40, height: 24), selection = NSRect(x: 20, y: 16, width: 180, height: 124)
            for (name, isBeautiful) in ["area", "window", "editor"].flatMap({ [($0, false), ($0, true)] }) {
                let view = name == "editor" ? EditorView() : OverlayView()
                view.frame = NSRect(x: 0, y: 0, width: 240, height: 160)
                let image = ImageProbe.makeImage(width: 480, height: 320) { context in
                    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
                    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                    context.fill(secret.applying(CGAffineTransform(scaleX: 2, y: 2)))
                }
                image.size = view.frame.size
                view.screenshotImage = image
                view.applySelection(name == "editor" ? view.frame : selection)
                if name == "window" {
                    // Its picture reaches past the selection, by its shadow.
                    let insets = WindowShadowCaptureTests.insets, region = insets.outset(selection)
                    let window = try XCTUnwrap(image.backingCGImage?.cropping(to: CGRect(
                        x: region.minX * 2, y: (160 - region.maxY) * 2, width: region.width * 2, height: region.height * 2)))
                    view.selectionIsWindowSnap = true
                    view.adoptSnappedWindow(SnappedWindowCompositor.Window(
                        image: window, frame: selection, shadowInsets: insets, scale: 2, screen: nil))
                    XCTAssertEqual(view.capturedRegionRect, region)
                }
                view.annotations = [shape(.pixelate, secret), shape(.pixelate, NSRect(x: 120, y: 100, width: 20, height: 20), censor: .solid)]
                view.sealCensors()
                view.beautifyEnabled = isBeautiful
                var picture = try XCTUnwrap(view.captureSelectedRegion())
                if isBeautiful { picture = BeautifyRenderer.render(image: picture, config: view.beautifyConfig) }

                let places = view.faintCovers(on: picture)
                XCTAssertEqual(places.count, 1)
                let grid = try PixelGrid(picture)
                var red = CGRect.null
                for y in 0..<grid.height {
                    for x in 0..<grid.width where grid.rgba(x, y)[0] > 200 && grid.rgba(x, y)[1] < 60 && grid.rgba(x, y)[2] < 60 {
                        red = red.union(CGRect(x: x, y: grid.height - 1 - y, width: 1, height: 1))
                    }
                }
                let place = try XCTUnwrap(places.first).applying(CGAffineTransform(scaleX: CGFloat(grid.width), y: CGFloat(grid.height)))
                for (one, other) in [(red.minX, place.minX), (red.maxX, place.maxX), (red.minY, place.minY), (red.maxY, place.maxY)] {
                    XCTAssertEqual(one, other, accuracy: 1, "\(name), Beautify: \(isBeautiful), \(red) and \(place)")
                }
            }
        }
    }

    // MARK: - Handed over without annotations

    /// Remove Background gives only its picture away, and so does a selection whose original can't be cut out.
    func testAnOverlayKnowsWhatItPaintedInto() throws {
        let screen = try XCTUnwrap(NSScreen.main, "no main screen in this environment")
        try withDefaults(settings) {
            let controller = OverlayWindowController(screen: screen), delegate = OverlayRequestRecorder()
            defer { controller.tearDown() }
            controller.setScreenshot(Checkerboard.cgImage(width: Int(screen.frame.width), height: Int(screen.frame.height)))
            controller.applySelection(NSRect(x: 0, y: 0, width: 200, height: 120))
            controller.overlayDelegate = delegate
            let view = try XCTUnwrap(OverlayProbe.view(of: controller))
            XCTAssertFalse(controller.pictureIsFaintlyCovered)
            for (annotations, isCovered) in [([shape(.pixelate, place)], true), ([shape(.pixelate, place, censor: .solid)], false),
                                             ([shape(.filledRectangle, place, alpha: 0.8), shape(.arrow, place)], true), ([], false)] {
                view.annotations = annotations
                controller.overlayViewDidRequestPin()
                XCTAssertNotNil(delegate.pinned)
                XCTAssertEqual(controller.pictureIsFaintlyCovered, isCovered)
            }
        }
    }

    func testTheHistoryKeepsWhatIsKnownAboutAPictureAlone() async throws {
        let raw = ImageProbe.solidImage(width: 100, height: 70), history = ScreenshotHistory(directory: folder())
        var ids: [String?] = []
        withDefaults(settings) {
            for isCovered in [false, true] { ids.append(history.add(image: raw, annotationData: nil, isFaintlyCovered: isCovered)) }
            // With annotations, theirs and the picture below them count.
            var data = CaptureAnnotationData(rawImage: raw, annotations: [shape(.arrow, place)])
            ids.append(history.add(image: raw, annotationData: data, isFaintlyCovered: true))
            data.isFaintlyCovered = true
            ids.append(history.add(image: raw, annotationData: data, isFaintlyCovered: false))
            data = CaptureAnnotationData(rawImage: raw, annotations: [shape(.pixelate, place)])
            ids.append(history.add(image: raw, annotationData: data, isFaintlyCovered: false))
            // A preview whose capture isn't in the history: after Remove Background in the editor it may be anything.
            ids.append(history.previewEntryID(existing: nil, image: raw, annotationData: nil))
            ids.append(history.previewEntryID(existing: nil, image: raw, annotationData: CaptureAnnotationData(rawImage: raw, annotations: [shape(.arrow, place)])))
        }
        await history.waitUntilIdle()
        XCTAssertEqual(ids.map { history.isFaintlyCovered(id: $0) }, [false, true, false, true, true, true, false])
    }

    func testAFrameOfAVideoCanHaveThem() throws {
        func project(_ change: (VideoProject) -> Void) -> Bool {
            let project = VideoProject(sourceDuration: 10, look: VideoLook())
            change(project)
            return project.hasFaintCovers
        }
        func drawing(_ annotations: [Annotation]) throws -> VideoAnnotationSegment {
            VideoAnnotationSegment(startTime: 1, endTime: 2, canvasSize: CGSize(width: 100, height: 70),
                                   annotationData: try XCTUnwrap(VideoAnnotationSegment.data(for: annotations)))
        }
        XCTAssertFalse(project { _ in })
        for (style, isCovered) in [(VideoCensorSegment.Style.solid, false), (.pixelate, true), (.blur, true)] {
            XCTAssertEqual(project { $0.censors = [VideoCensorSegment(startTime: 0, endTime: 1, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), style: style)] },
                           isCovered, "\(style)")
        }
        let solid = try drawing([shape(.arrow, place), shape(.pixelate, place, censor: .solid)]), pixelated = try drawing([shape(.pixelate, place)])
        XCTAssertFalse(project { $0.annotations = [solid] })
        XCTAssertTrue(project { $0.annotations = [solid, pixelated] })
    }

    // MARK: - Painted into a picture

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macshot-covers-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testTheHistoryKnowsThem() async throws {
        let raw = ImageProbe.solidImage(width: 100, height: 70)
        let arrow = shape(.arrow, place)
        for keepsEditable in [false, true] {
            let defaults = settings.merging([RedactedCapturePolicy.keepsEditableKey: keepsEditable]) { $1 }
            let folder = folder(), history = ScreenshotHistory(directory: folder)
            var ids: [String: String] = [:]
            withDefaults(defaults) {
                for (name, annotations) in [("plain", nil), ("arrow", [arrow]), ("pixelated", [shape(.pixelate, place)]),
                                            ("blurred", [shape(.pixelate, place, censor: .blur)]),
                                            ("solid", [shape(.pixelate, place, censor: .solid)])] as [(String, [Annotation]?)] {
                    ids[name] = history.add(image: raw, rawImage: raw, annotations: annotations)
                }
                // From an editor whose picture has one painted in.
                ids["combined"] = history.add(image: raw, rawImage: raw, annotations: [arrow], isFaintlyCovered: true)
                XCTAssertTrue(history.isFaintlyCovered(id: ids["pixelated"]), "before it is written")
            }
            await history.waitUntilIdle()

            let reopened = ScreenshotHistory(directory: folder)
            for (name, isCovered) in [("plain", false), ("arrow", false), ("pixelated", true), ("blurred", true), ("solid", false), ("combined", true)] {
                XCTAssertEqual(reopened.isFaintlyCovered(id: ids[name]), isCovered, "\(name), \(keepsEditable)")
            }
            XCTAssertTrue(reopened.isFaintlyCovered(id: nil), "nobody knows")
            func opened(_ name: String) -> Bool? {
                reopened.entries.first { $0.id == ids[name] }.flatMap(reopened.loadEditableCapture)?.isFaintlyCovered
            }
            XCTAssertEqual(opened("combined"), true, "it is under the arrow")
            XCTAssertEqual(opened("pixelated"), keepsEditable ? false : nil, "the original is as it was")

            withDefaults(defaults) {
                // Turned in the panel, and an editor that replaced its censor.
                reopened.updateEntry(id: ids["pixelated"]!, compositedImage: raw, rawImage: nil, annotations: nil)
                reopened.updateEntry(id: ids["blurred"]!, compositedImage: raw, rawImage: raw, annotations: [shape(.pixelate, place, censor: .solid)],
                                     isFaintlyCovered: false)
                reopened.updateEntry(id: ids["combined"]!, compositedImage: raw, rawImage: raw, annotations: nil, isFaintlyCovered: true)
            }
            await reopened.waitUntilIdle()
            XCTAssertEqual(["pixelated", "blurred", "combined"].map { reopened.isFaintlyCovered(id: ids[$0]) }, [true, false, true])
        }
    }

    /// They didn't note it. What was turned there may have something painted in.
    func testTheHistoryOfAnOlderVersion() async throws {
        let raw = ImageProbe.solidImage(width: 100, height: 70), folder = folder()
        let history = ScreenshotHistory(directory: folder)
        var ids: [String] = []
        withDefaults(settings.merging([RedactedCapturePolicy.keepsEditableKey: true]) { $1 }) {
            for annotations in [nil, [shape(.arrow, place)], [shape(.pixelate, place)]] as [[Annotation]?] {
                ids.append(history.add(image: raw, rawImage: raw, annotations: annotations) ?? "")
            }
            ids.append(history.add(image: raw) ?? "")
            history.updateEntry(id: ids[3], compositedImage: raw, rawImage: nil, annotations: nil)
        }
        await history.waitUntilIdle()
        let index = folder.appendingPathComponent("index.json")
        var records = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        XCTAssertEqual(records.count, 4)
        for place in records.indices { XCTAssertNotNil(records[place].removeValue(forKey: "faintCovers")) }
        try JSONSerialization.data(withJSONObject: records).write(to: index)
        let reopened = ScreenshotHistory(directory: folder)
        XCTAssertEqual(ids.map { reopened.isFaintlyCovered(id: $0) }, [false, false, true, true])
    }

    func testAnEditorPassesThemOn() throws {
        try withDefaults(settings) {
            for (isPaintedIn, mode, flattened, kept) in [(false, CensorMode.pixelate, true, false), (false, .solid, false, false),
                                                         (true, .solid, true, true)] {
                let view = canvas([shape(.pixelate, place, censor: mode)])
                let controller = DetachedEditorWindowController(windowlessFor: view, isFaintlyCovered: isPaintedIn)
                XCTAssertEqual(controller.captureHistorySave()?.annotationData?.isFaintlyCovered, isPaintedIn)
                for (choice, expected) in [(ProjectRedactions.Choice.flatten, flattened), (.keepEditable, kept)] {
                    controller.askAboutRedactions = { _, answer in answer(choice) }
                    var saved: MacshotProjectFile.Snapshot?
                    controller.captureProjectSave(askAgain: true) { saved = $0?.0 }
                    let file = try MacshotProjectFile.decode(try XCTUnwrap(saved).encoded())
                    XCTAssertEqual(file.isFaintlyCovered, expected, "\(isPaintedIn), \(mode), \(choice)")
                }
            }
        }
    }
}
