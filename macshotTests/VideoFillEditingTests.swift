import AppKit
import XCTest

/// What an edit does while the recording fills the canvas or stops filling it:
/// where texts and added pictures go, what the panel offers, what a look
/// carries, and the sizes a file can have.
@MainActor
final class VideoFillEditingTests: XCTestCase {
    private var directory: URL!
    private var suite = ""
    private var usual: VideoLookPresets!
    private var opened: [VideoEditorDocument] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = try ScratchDefaults.make(prefix: "macshot-fill-tests")
        suite = scratch.name
        usual = VideoLookPresets.standard
        VideoLookPresets.standard = VideoLookPresets(defaults: scratch.defaults, folder: directory.appendingPathComponent("VideoLooks"))
        UserDefaults.standard.removeObject(forKey: VideoLook.defaultsKey)
    }

    override func tearDown() async throws {
        opened.forEach { $0.saveNow(synchronously: true) }
        opened = []
        VideoLookPresets.standard = usual
        ScratchDefaults.discard(suite)
        UserDefaults.standard.removeObject(forKey: VideoLook.defaultsKey)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A video from elsewhere: no pointer data.
    private func document(_ size: CGSize = CGSize(width: 640, height: 360), aspect: VideoAspectRatio = .auto) async throws -> VideoEditorDocument {
        let document = try await ExportFixture.document(ExportFixture.movie(in: directory, size: size, frames: 6), in: directory)
        opened.append(document)
        document.edit([.render]) { $0.look = VideoLook(); $0.look.frame.aspect = aspect }
        return document
    }

    private func take(aspect: VideoAspectRatio = .vertical9x16) async throws -> VideoEditorDocument {
        let take = try await FilledTakeFixture.make(in: directory, seconds: 1, stops: [.init(time: 0, x: 0.3)])
        opened.append(take.document)
        take.document.edit([.render]) { $0.look = VideoLook(); $0.look.frame.aspect = aspect }
        return take.document
    }

    /// A rectangle of the recording as shares of what shows of it at rest.
    private func share(_ rect: CGRect, in document: VideoEditorDocument) -> CGRect {
        let shown = document.fillWindow?.resting ?? document.project.crop
        return CGRect(x: (rect.minX - shown.minX) / shown.width, y: (rect.minY - shown.minY) / shown.height,
                      width: rect.width / shown.width, height: rect.height / shown.height)
    }

    private func assertEqual(_ a: CGRect, _ b: CGRect, _ message: String = "", line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.000_01, "\(message) \(a) against \(b)", line: line)
        }
    }

    // MARK: Texts and added pictures

    func testTextsAndPicturesComeInsideWithTheSameUndoStep() async throws {
        let document = try await document(aspect: .vertical9x16)
        let title = VideoTextSegment(startTime: 0, endTime: 1, rect: CGRect(x: 0.02, y: 0.05, width: 0.25, height: 0.1))
        let subtitle = VideoTextSegment(startTime: 0, endTime: 1)
        let logo = VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0, duration: 1, mediaDuration: 0,
                                       mediaSize: CGSize(width: 100, height: 100), rect: CGRect(x: 0.8875, y: 0.78, width: 0.1125, height: 0.2))
        logo.keyframes = [VideoKeyframe(time: 0, value: .init(offset: .zero, scale: 1, rotation: 0, opacity: 1)),
                          VideoKeyframe(time: 1, value: .init(offset: CGPoint(x: -0.5, y: -0.25), scale: 1, rotation: 0, opacity: 1))]
        document.edit([.render, .segments]) { $0.texts = [title, subtitle]; $0.overlays = [logo] }
        let before = [title.rect, subtitle.rect, logo.rect], ways = logo.keyframes

        document.setFillsCanvas(true)
        let window = try XCTUnwrap(document.fillWindow).resting
        func now() -> (texts: [VideoTextSegment], logo: VideoOverlaySegment) { (document.project.texts, document.project.overlays[0]) }
        for rect in now().texts.map(\.rect) + [now().logo.rect] {
            XCTAssertTrue(window.insetBy(dx: -0.000_001, dy: -0.000_001).contains(rect), "\(rect) in \(window)")
        }
        assertEqual(share(now().texts[0].rect, in: document), before[0], "a title in the corner is still there")
        assertEqual(share(now().texts[1].rect, in: document), before[1], "and one at the bottom")
        // The logo keeps its shape and its corner. It took a fifth of the picture's
        // height, and that is now a fifth of its width: the shorter side counts.
        let place = share(now().logo.rect, in: document)
        XCTAssertEqual(now().logo.rect.width * 640, now().logo.rect.height * 360, accuracy: 0.01)
        XCTAssertEqual(place.width, 0.2, accuracy: 0.000_01)
        XCTAssertEqual(place.minY / (1 - place.height), 0.78 / 0.8, accuracy: 0.000_01, "as much of what is left is above it")
        XCTAssertEqual(place.maxX, 1, accuracy: 0.000_01)
        // And goes as far as it did.
        XCTAssertEqual(now().logo.keyframes[1].value.offset.x / window.width, -0.5, accuracy: 0.000_01)
        XCTAssertEqual(now().logo.keyframes[1].value.offset.y / window.height, -0.25, accuracy: 0.000_01)

        document.undo()
        XCTAssertFalse(document.project.look.frame.fillsCanvas)
        XCTAssertEqual(now().texts.map(\.rect) + [now().logo.rect], before, "one step takes all of it back")
        XCTAssertEqual(now().logo.keyframes, ways)
        document.redo()
        assertEqual(share(now().texts[0].rect, in: document), before[0])

        // Turned off by hand, everything goes back as well.
        document.setFillsCanvas(false)
        for (rect, old) in zip(now().texts.map(\.rect) + [now().logo.rect], before) { assertEqual(rect, old) }
        XCTAssertEqual(now().logo.keyframes[1].value.offset.x, -0.5, accuracy: 0.000_01)
    }

    func testWhateverChangesTheWindowTheyKeepTheirPlace() async throws {
        let document = try await document(aspect: .vertical9x16)
        document.setFillsCanvas(true)
        let window = try XCTUnwrap(document.fillWindow).resting
        let text = VideoTextSegment(startTime: 0, endTime: 1,
                                    rect: CGRect(x: window.minX + 0.2 * window.width, y: 0.8, width: 0.6 * window.width, height: 0.12))
        document.edit([.render, .segments]) { $0.texts = [text] }
        let place = share(text.rect, in: document)
        func rect() -> CGRect { document.project.texts[0].rect }

        document.edit([.render]) { $0.look.frame.aspect = .square }
        assertEqual(share(rect(), in: document), place, "another canvas")
        document.edit([.render]) { $0.crop = CGRect(x: 0.3, y: 0.1, width: 0.6, height: 0.7) }
        assertEqual(share(rect(), in: document), place, "another crop")
        document.edit([.render]) { $0.look.frame.aspect = .auto }
        XCTAssertNil(document.fillWindow)
        assertEqual(share(rect(), in: document), place, "the recording's own shape")

        // Where it doesn't matter, nothing is touched.
        let old = rect()
        document.setFillsCanvas(false)
        XCTAssertEqual(rect(), old)
        document.edit([.render]) { $0.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5); $0.look.frame.aspect = .square; $0.look.frame.padding = 0.2 }
        XCTAssertEqual(rect(), old, "without filling, a text belongs to the recording")
        document.edit([.render]) { $0.look.frame.fillsCanvas = true; $0.look.frame.aspect = .auto; $0.crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
        XCTAssertEqual(rect(), old)
    }

    func testAPictureLargerThanTheWindowFitsIntoIt() async throws {
        let document = try await document(aspect: .vertical9x16)
        let wide = VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0, duration: 1, mediaDuration: 0,
                                       mediaSize: CGSize(width: 1600, height: 900), rect: CGRect(x: -0.1, y: 0.2, width: 0.9, height: 0.9))
        let small = VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0, duration: 1, mediaDuration: 0,
                                        mediaSize: CGSize(width: 1600, height: 900), rect: CGRect(x: 0.46, y: 0.46, width: 0.08, height: 0.08))
        document.edit([.render, .segments]) { $0.overlays = [wide, small] }
        document.setFillsCanvas(true)
        let place = share(document.project.overlays[0].rect, in: document)
        XCTAssertEqual(place.width, 0.9, accuracy: 0.000_1, "as much of the picture's width as before")
        XCTAssertGreaterThanOrEqual(place.minX, 0)
        XCTAssertGreaterThanOrEqual(place.minY, 0)
        XCTAssertLessThanOrEqual(place.maxY, 1.000_01)
        for overlay in document.project.overlays {
            XCTAssertEqual(overlay.rect.width, overlay.rect.height, accuracy: 0.000_01, "a wide picture stays wide")
        }
    }

    /// What is small on a recording is a very small part of it in a narrow window. A limit
    /// on how small an added picture may be made a logo larger there, and it stayed
    /// so after going back.
    func testSmallPicturesAndLabelsAreAsLargeAsBeforeAfterGoingBack() async throws {
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 1920, height: 1080), frames: 6)
        func open() async throws -> VideoEditorDocument {
            let document = try await StudioAudioFixture.document(for: movie, in: directory)
            opened.append(document)
            return document
        }
        var document = try await open()
        let logos = [(400.0, 80.0, 0.02), (200, 40, 0.4), (120, 24, 0.9)].map { width, height, x in
            VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0, duration: 0.2, mediaDuration: 0,
                                mediaSize: CGSize(width: width, height: height),
                                rect: CGRect(x: x, y: 0.1, width: width / 1920, height: height / 1080))
        }
        let labels = [0.05, 0.12].map { VideoTextSegment(startTime: 0, endTime: 0.2, rect: CGRect(x: 0.6, y: 0.3, width: $0, height: 0.04), text: "OK") }
        document.edit([.render, .segments]) { project in
            project.look = VideoLook()
            project.look.frame.aspect = .vertical9x16
            project.overlays = logos
            project.texts = labels
        }
        func rects() -> [CGRect] { document.project.overlays.map(\.rect) + document.project.texts.map(\.rect) }
        func check(_ rects: [CGRect], are wanted: [CGRect], _ message: String, line: UInt = #line) {
            XCTAssertEqual(rects.count, wanted.count, line: line)
            for (rect, other) in zip(rects, wanted) { assertEqual(rect, other, message, line: line) }
        }
        let before = rects()

        document.setFillsCanvas(true)
        let filled = rects()
        for (rect, old) in zip(filled, before) {
            XCTAssertEqual(share(rect, in: document).width, old.width, accuracy: 0.000_01, "as much of the picture's width as of the recording's")
        }
        for rect in filled.prefix(3) { XCTAssertEqual(rect.width * 1920 / (rect.height * 1080), 5, accuracy: 0.000_1, "a logo keeps its shape") }
        document.undo()
        check(rects(), are: before, "undone")
        document.redo()
        check(rects(), are: filled, "done again")

        // Saved like that, opened again, and back.
        document.saveNow(synchronously: true)
        document = try await open()
        XCTAssertNotNil(document.fillWindow)
        check(rects(), are: filled, "in the project's file")
        document.setFillsCanvas(false)
        check(rects(), are: before, "fitted again")
        document.undo()
        check(rects(), are: filled, "and filled again")
    }

    func testANewPictureStartsInTheMiddleOfWhatShows() async throws {
        let document = try await document(aspect: .vertical9x16)
        let size = CGSize(width: 1600, height: 900)
        XCTAssertEqual(document.usualRect(ofMedia: size), VideoOverlaySegment.defaultRect(mediaSize: size, contentSize: CGSize(width: 640, height: 360)))
        document.setFillsCanvas(true)
        let place = share(document.usualRect(ofMedia: size), in: document)
        XCTAssertEqual(place.midX, 0.5, accuracy: 0.001)
        XCTAssertEqual(place.midY, 0.5, accuracy: 0.001)
        XCTAssertEqual(place.width, 0.9, accuracy: 0.001)
        XCTAssertEqual(document.usualRect(ofMedia: size).width * 640 / (document.usualRect(ofMedia: size).height * 360), 16.0 / 9, accuracy: 0.001)
    }

    // MARK: Long takes

    /// The pointer of a long take is worked out in the background, and only who asks
    /// first hears when it is ready. That has to be the player: the handles on the
    /// stage, which are drawn before it, only look.
    func testLookingAtALongTakesWindowDoesntKeepThePlayerWaiting() async throws {
        let take = try await FilledTakeFixture.make(in: directory, seconds: 2, stops: [.init(time: 0, x: 0.2)], pointerRate: 100_500)
        opened.append(take.document)
        take.fill()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(take.document.recording).times.count, 200_000)
        // Another smoothing needs another track.
        take.document.edit([.render]) { $0.look.cursor.smoothing = 0.6 }
        let planner = VideoRenderPlanner(document: take.document)
        XCTAssertNotNil(planner.shownPath(options: .init()))
        let ready = expectation(description: "the player hears of it")
        _ = take.document.cursorTrack(onReady: { ready.fulfill() })
        await fulfillment(of: [ready], timeout: 60)
        XCTAssertNotNil(take.document.readyCursorTrack)
    }

    // MARK: Zooms

    func testAutomaticZoomsLeaveThePointersSurroundings() async throws {
        let document = try await take()
        XCTAssertEqual(document.defaultZoomLevel, 1.8)
        document.setFillsCanvas(true)
        let window = try XCTUnwrap(document.fillWindow)
        XCTAssertEqual(window.magnification, 640.0 / 202, accuracy: 0.001)
        XCTAssertEqual(document.defaultZoomLevel, 1 + 0.8 / window.magnification, accuracy: 0.000_1)
        let zoom = VideoZoomSegment(startTime: 0, endTime: 1, zoomLevel: 2, isAutomatic: true)
        XCTAssertEqual(zoom.shownLevel(in: nil), 2)
        XCTAssertEqual(zoom.shownLevel(in: window), 1 + 1 / window.magnification, accuracy: 0.000_1)
        XCTAssertGreaterThan(zoom.shownLevel(in: window), 1.3, "it is still a zoom")

        // Taken over by hand it stays as close as it is, whatever it stands in.
        let shown = zoom.shownLevel(in: window)
        zoom.takeOver(in: window)
        XCTAssertEqual(zoom.shownLevel(in: window), shown, accuracy: 0.000_1)
        XCTAssertFalse(zoom.isAutomatic)
        zoom.set(level: 3, in: window)
        XCTAssertEqual(zoom.shownLevel(in: window), 3)
        // Without a window, what an edit by hand does hasn't changed.
        let other = VideoZoomSegment(startTime: 0, endTime: 1, zoomLevel: 2, isAutomatic: true)
        other.set(level: 3, in: nil)
        XCTAssertTrue(other.isAutomatic)
        other.takeOver(in: nil)
        XCTAssertEqual(other.zoomLevel, 3)
        XCTAssertFalse(other.isAutomatic)
    }

    // MARK: Looks

    func testItIsPartOfALookAndOfTheNextRecording() async throws {
        let document = try await take()
        document.edit([.render]) { $0.look.frame.padding = 0.13; $0.look.frame.cornerRadius = 21 }
        document.setFillsCanvas(true)
        document.edit([.render]) { $0.look.frame.windowPosition = CGPoint(x: 0.2, y: 0.5) }
        // What `rememberLook` keeps of a take in the user's library.
        VideoEditorDocument.lookToRemember(document.project.look, keepsRememberedShortcutsOnly: false, remembered: nil).remember()
        let look = document.project.look
        XCTAssertEqual(look.frame.padding, 0.13, "kept for going back")
        XCTAssertEqual(look.frame.cornerRadius, 21)

        // In a file to pass on.
        let file = try VideoLookFile.read(VideoLookFile(name: "Vertical", look: look, picture: nil).encoded())
        XCTAssertEqual(file.look.frame, look.frame)

        // The next recording starts with it.
        let next = VideoEditorDocument.initialLook(sessionOwned: true, remembered: VideoLook.remembered(), keystrokeMode: nil,
                                                   hasCameraPlacement: false)
        XCTAssertEqual(next.frame, look.frame)

        // A saved look takes the texts with it, in one step.
        let preset = try VideoLookPresets.standard.save(name: "Vertical", look: look)
        let other = try await self.document()
        let text = VideoTextSegment(startTime: 0, endTime: 1)
        other.edit([.render, .segments]) { $0.texts = [text] }
        let before = text.rect
        other.applyLook(preset)
        XCTAssertEqual(other.project.look.frame.windowPosition.x, 0.2)
        assertEqual(share(other.project.texts[0].rect, in: other), before)
        other.undo()
        XCTAssertNil(other.fillWindow)
        XCTAssertEqual(other.project.texts[0].rect, before)
    }

    // MARK: The panel

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.layoutSubtreeIfNeeded()
        var result: [T] = [], open: [NSView] = [root]
        while let view = open.popLast() {
            if let found = view as? T { result.append(found) }
            open += view.subviews
        }
        return result
    }

    private func texts(in panel: NSView) -> [String] { views(NSTextField.self, in: panel).map(\.stringValue) }

    private func choice(in panel: NSView) -> NSPopUpButton? {
        views(NSPopUpButton.self, in: panel).first { $0.itemTitles.first == L("Fit on background") }
    }

    /// Rows come and go after the click that asked for it.
    private func settle() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }

    func testThePanelOffersItWhereItMakesADifference() async throws {
        let document = try await take(aspect: .auto)
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        panel.frame = NSRect(x: 0, y: 0, width: 360, height: 900)
        panel.show(section: .background)
        XCTAssertNil(choice(in: panel), "a canvas of the recording's shape is full already")
        XCTAssertTrue(texts(in: panel).contains(L("Corner radius")))

        document.edit([.render]) { $0.look.frame.aspect = .vertical9x16 }
        await settle()
        let popup = try XCTUnwrap(choice(in: panel))
        XCTAssertEqual(popup.itemTitles, [L("Fit on background"), L("Fill and follow pointer")])
        XCTAssertEqual(popup.indexOfSelectedItem, 0)
        popup.selectItem(at: 1)
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        await settle()
        XCTAssertTrue(document.fillState.moves)
        XCTAssertEqual(try XCTUnwrap(choice(in: panel)).indexOfSelectedItem, 1)
        var shown = texts(in: panel)
        XCTAssertTrue(shown.contains(L("Follow pointer")))
        XCTAssertFalse(shown.contains(L("Position")), "the pointer decides where it is")
        for row in ["Corner radius", "Shadow", "Edge highlight", "Frame the recording"] { XCTAssertFalse(shown.contains(L(row)), row) }

        document.edit([.render]) { $0.look.frame.followsPointer = false }
        await settle()
        shown = texts(in: panel)
        XCTAssertTrue(shown.contains(L("Position")))
        XCTAssertTrue(shown.contains(L("Follow pointer")))
        XCTAssertEqual(choice(in: panel)?.itemTitles.last, L("Fill the canvas"))

        document.undo()
        document.undo()
        await settle()
        XCTAssertEqual(choice(in: panel)?.indexOfSelectedItem, 0, "undo shows in the panel")
        XCTAssertTrue(texts(in: panel).contains(L("Corner radius")))
    }

    func testAVideoWithoutAPointerIsPutByHand() async throws {
        let document = try await document(aspect: .square)
        document.setFillsCanvas(true)
        XCTAssertFalse(document.fillState.moves)
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        panel.frame = NSRect(x: 0, y: 0, width: 360, height: 900)
        panel.show(section: .background)
        let shown = texts(in: panel)
        XCTAssertFalse(shown.contains(L("Follow pointer")))
        XCTAssertTrue(shown.contains(L("Position")))
        XCTAssertEqual(choice(in: panel)?.itemTitles, [L("Fit on background"), L("Fill the canvas")])
        // A wide recording has room to the sides only.
        XCTAssertEqual(shown.filter { $0 == L("Position") }.count, 1)
    }

    func testTheChoiceBesideTheCanvasShape() async throws {
        let popup = VideoFillPopup(), document = try await take(aspect: .wide16x9)
        popup.show(document.fillState)
        XCTAssertTrue(popup.isHidden)
        document.edit([.render]) { $0.look.frame.aspect = .portrait4x5 }
        popup.show(document.fillState)
        XCTAssertFalse(popup.isHidden)
        XCTAssertEqual(popup.indexOfSelectedItem, 0)
        document.setFillsCanvas(true)
        popup.show(document.fillState)
        XCTAssertEqual(popup.titleOfSelectedItem, L("Fill and follow pointer"))
        // A crop of the canvas's shape has nothing left over.
        document.edit([.render]) { $0.crop = CGRect(x: 0.1, y: 0, width: 0.45, height: 1) }
        popup.show(document.fillState)
        XCTAssertTrue(popup.isHidden)
    }

    // MARK: Sizes

    func testAFilledCanvasCanBeAsLargeAsSocialClipsAre() async throws {
        let document = try await document(CGSize(width: 1920, height: 1080), aspect: .vertical9x16)
        let exporter = VideoEditorExporter(document: document)
        func sizes(_ format: VideoExportSettings.Format = .mp4) -> [String] {
            exporter.resolutionChoices(for: format).map { "\(Int($0.size.width))x\(Int($0.size.height))" }
        }
        let fitted = sizes()
        document.setFillsCanvas(true)
        XCTAssertEqual(sizes(), ["1080x1920", "720x1280", "608x1080", "540x960", "360x640"])
        XCTAssertEqual(exporter.resolutionChoices(for: .mp4).map(\.choice.resolution),
                       [.longEdge(1920), .longEdge(1280), .original, .longEdge(960), .longEdge(640)])
        XCTAssertEqual(sizes(.hevc), sizes(.mp4))

        func size(_ resolution: VideoExportResolution, _ format: VideoExportSettings.Format = .mp4) throws -> CGSize {
            var settings = VideoExportSettings()
            settings.format = format
            settings.resolution = resolution
            return try XCTUnwrap(exporter.outputSize(settings))
        }
        XCTAssertEqual(try size(.original), CGSize(width: 608, height: 1080), "the window's own pixels")
        XCTAssertEqual(try size(.exact(width: 1080, height: 1920)), CGSize(width: 1080, height: 1920))
        var social = VideoExportSettings()
        social = try XCTUnwrap(VideoExportPresetStore.builtIns.first { $0.id == "social-vertical" }).applied(to: social)
        XCTAssertEqual(exporter.outputSize(social), CGSize(width: 1080, height: 1920))
        // More than there is any use for becomes the largest there is.
        XCTAssertEqual(try size(.longEdge(3840)), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(exporter.resolution(afterPicking: .longEdge(1920), in: {
            var settings = VideoExportSettings(); settings.resolution = .longEdge(3840); return settings
        }()), .longEdge(3840), "and still means 4K in another video")
        // A GIF isn't enlarged.
        let gif = exporter.resolutionChoices(for: .gif).map(\.size.height)
        XCTAssertLessThanOrEqual(try XCTUnwrap(gif.max()), 1080)

        // A square as large as 1080p is what a square clip has.
        document.edit([.render]) { $0.look.frame.aspect = .square }
        XCTAssertEqual(sizes(), ["1080x1080", "960x960", "640x640"])
        document.edit([.render]) { $0.look.frame.aspect = .vertical9x16 }
        document.setFillsCanvas(false)
        XCTAssertEqual(sizes(), fitted, "a recording on a background isn't enlarged")
    }

    func testEnlargedSizesStopWhereNothingIsGained() {
        func choices(_ canvas: CGSize) -> [VideoExportResolutionMenu.Choice] {
            VideoExportResolutionMenu.choices(canvas: canvas, pixelsPerPoint: 2, offersPointSize: false, enlarges: true)
        }
        // From a 4K recording the window is larger than what is asked for.
        XCTAssertEqual(choices(CGSize(width: 1215, height: 2160)).map(\.resolution), [.original, .longEdge(1920), .longEdge(1280), .longEdge(960), .longEdge(640)])
        // Two percent more would only blur it.
        XCTAssertEqual(choices(CGSize(width: 1075.5, height: 1912)).first?.resolution, .original)
        for canvas in [CGSize(width: 607.5, height: 1080), CGSize(width: 810, height: 1080), CGSize(width: 300, height: 300), CGSize(width: 1080, height: 607.5)] {
            let all = choices(canvas)
            XCTAssertEqual(all.map(\.scale), all.map(\.scale).sorted(by: >), "from large to small")
            XCTAssertTrue(all.allSatisfy { min(canvas.width, canvas.height) * $0.scale <= 1081 })
            XCTAssertTrue(all.contains { $0.resolution == .original })
        }
    }

    func testAMovingWindowNeedsEveryFrameAndMoreBits() {
        func moves(_ window: Bool) -> Bool {
            var look = VideoLook()
            look.cursor.show = false
            look.cursor.clickEffect = .none
            let project = VideoProject(sourceDuration: 10, look: look)
            return VideoEditorExporter.movesBetweenFrames(project, drawsPointer: false, drawsKeystrokes: false, hasCamera: false, movesWindow: window)
        }
        XCTAssertFalse(moves(false))
        XCTAssertTrue(moves(true))
        XCTAssertFalse(VideoEditorExporter.addsMovement(VideoProject(sourceDuration: 10, look: VideoLook()), hasCamera: false))
        XCTAssertTrue(VideoEditorExporter.addsMovement(VideoProject(sourceDuration: 10, look: VideoLook()), hasCamera: false, movesWindow: true))
    }
}
