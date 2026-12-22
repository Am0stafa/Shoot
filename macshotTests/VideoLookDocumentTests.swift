import AVFoundation
import XCTest

/// Saved looks in the editor's document: applied to an edit, taken from one,
/// and what a take opens with the first time.
@MainActor
final class VideoLookDocumentTests: XCTestCase {
    private var directory: URL!
    private var suite = ""
    private var usual: VideoLookPresets!
    private var presets: VideoLookPresets { .standard }
    /// Saves are written, and working copies removed, in the background.
    private var opened: [VideoEditorDocument] = []
    private let cleanup = DispatchQueue(label: "macshot.tests.looks-cleanup")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = try ScratchDefaults.make(prefix: "macshot-looks-tests")
        suite = scratch.name
        usual = VideoLookPresets.standard
        VideoLookPresets.standard = VideoLookPresets(defaults: scratch.defaults, folder: directory.appendingPathComponent("VideoLooks"))
        // The test process has preferences of its own (TestHygiene); no other test's look counts.
        UserDefaults.standard.removeObject(forKey: VideoLook.defaultsKey)
    }

    override func tearDownWithError() throws {
        opened.forEach { $0.saveNow(synchronously: true) }
        opened = []
        cleanup.sync {}
        VideoLookPresets.standard = usual
        ScratchDefaults.discard(suite)
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Takes

    /// A two second take as the recorder leaves it, with a click in it.
    private func take(_ name: String = "take", keystrokes: CursorTelemetry.KeystrokeMode? = nil) async throws -> URL {
        let folder = directory.appendingPathComponent("Recordings/\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let movie = folder.appendingPathComponent("Recording.mp4")
        try FileManager.default.moveItem(at: try await RecordingMediaFixture.mixedMovie(in: directory), to: movie)
        var data = try CursorTelemetry.encodeHeader(.init(sourcePointSize: CGSize(width: 64, height: 64), pixelSize: CGSize(width: 64, height: 64),
            frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true, keystrokeMode: keystrokes))
        for event: CursorTelemetry.Event in [.start(time: 100), .move(time: 100, x: 0.2, y: 0.2), .button(time: 101, button: .left, down: true, x: 0.5, y: 0.5),
                                             .button(time: 101.1, button: .left, down: false, x: 0.5, y: 0.5), .move(time: 101.8, x: 0.6, y: 0.5)] {
            CursorTelemetry.encode(event, into: &data)
        }
        try data.write(to: folder.appendingPathComponent(CursorTelemetry.filename))
        return movie
    }

    private func open(_ movie: URL) async throws -> VideoEditorDocument {
        let library = directory.appendingPathComponent("Recordings")
        let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library,
            cleanupQueue: cleanup)
        let prepared = try await PreparedVideoSource.load(snapshot)
        let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                           externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
        opened.append(document)
        return document
    }

    private func pictureLook() throws -> (look: VideoLook, picture: URL) {
        var look = VideoLookFixture.look
        look.frame.background.kind = .image
        look.frame.background.imageName = "background-1.png"
        return (look, try VideoLookFixture.picture(at: directory.appendingPathComponent("elsewhere/background-1.png")))
    }

    /// Parts of the project that differ between two of its states.
    private func differences(_ a: Data, _ b: Data) throws -> Set<String> {
        let a = try XCTUnwrap(JSONSerialization.jsonObject(with: a) as? [String: NSObject])
        let b = try XCTUnwrap(JSONSerialization.jsonObject(with: b) as? [String: NSObject])
        return Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    // MARK: Applying

    func testApplyingALookIsOneUndoStepAndLeavesTheEditAlone() async throws {
        let document = try await open(take())
        let brand = try presets.save(name: "Brand", look: VideoLookFixture.look)
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.2
            project.trimEnd = 1.8
            project.muted = true
            project.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.7)
            project.cuts = [VideoCutSegment(startTime: 0.5, endTime: 0.6)]
            project.zooms = [VideoZoomSegment(startTime: 0.7, endTime: 1.5, zoomLevel: 2, center: CGPoint(x: 0.5, y: 0.5), fadeIn: 0.1, fadeOut: 0.2)]
            project.texts = [VideoTextSegment(startTime: 0.3, endTime: 1)]
            project.audio.microphoneVolume = 0.4
            project.fadeIn = 1
            project.color.contrast = 0.5
        }
        let before = document.project.encoded()
        var changes: [VideoEditChange] = []
        document.observe { changes.append($0) }
        document.applyLook(brand)
        XCTAssertEqual(document.project.look, brand.look)
        XCTAssertEqual(try differences(before, document.project.encoded()), ["look", "lookPresetID"])
        XCTAssertTrue(changes.allSatisfy { $0.contains(.render) }, "the picture is drawn again")
        XCTAssertFalse(document.hasChangedLook(from: brand))

        document.undo()
        XCTAssertEqual(document.project.encoded(), before)
        document.redo()
        XCTAssertEqual(document.project.look, brand.look)
        document.undo()
        document.undo()
        XCTAssertFalse(document.canUndo, "two steps in all")
    }

    func testZoomsTakeThePaceOfALookThatHasAnother() async throws {
        let document = try await open(take())
        document.edit([.segments]) { project in
            project.zooms = [VideoZoomSegment(startTime: 0.2, endTime: 1.5, zoomLevel: 2, center: CGPoint(x: 0.5, y: 0.5), fadeIn: 0.1, fadeOut: 0.2)]
        }
        let same = try presets.save(name: "Same", look: document.project.look)
        document.applyLook(same)
        XCTAssertEqual(document.project.zooms[0].fadeIn, 0.1, "set by hand, and the look asks for nothing else")
        var look = VideoLook()
        look.zoom.transition = .snappy
        document.applyLook(try presets.save(name: "Snappy", look: look))
        XCTAssertEqual(document.project.zooms[0].fadeIn, VideoZoomStyle.Transition.snappy.duration)
        XCTAssertEqual(document.project.zooms[0].fadeOut, VideoZoomStyle.Transition.snappy.duration * 0.85, accuracy: 0.0001)
    }

    func testALookNeverShowsTypingThatIsHidden() async throws {
        var open = VideoLookFixture.look
        open.keystrokes.shortcutsOnly = false
        let brand = try presets.save(name: "Brand", look: open)
        // The take holds no typed text and says so.
        let document = try await self.open(take(keystrokes: .shortcutsOnly))
        document.applyLook(brand)
        XCTAssertTrue(document.project.look.keystrokes.shortcutsOnly)
        XCTAssertFalse(document.hasChangedLook(from: brand), "the take's doing, not the user's")
        try document.updateLook(brand)
        XCTAssertEqual(presets.preset(brand.id)?.look, open, "and not saved as theirs")

        document.edit([.render]) { $0.look.keystrokes.shortcutsOnly = true }
        document.choseShortcutsOnly = true
        XCTAssertTrue(document.hasChangedLook(from: brand))
        try document.updateLook(brand)
        XCTAssertEqual(presets.preset(brand.id)?.look.keystrokes.shortcutsOnly, true)
    }

    func testTheCameraFollowsTheRecordingOnlyWhenThatWasRecorded() async throws {
        var look = VideoLookFixture.look
        look.camera.followsRecording = true
        let brand = try presets.save(name: "Brand", look: look)
        for known in [true, false] {
            let used = VideoEditorDocument.look(of: brand, from: presets, over: VideoLook(), directory: directory, hasCameraPlacement: known)
            XCTAssertEqual(used.camera.followsRecording, known)
        }
        // A take without a webcam says nothing about it, so the look keeps it.
        let document = try await open(take())
        document.applyLook(brand)
        XCTAssertFalse(document.hasChangedLook(from: brand))
        try document.updateLook(brand)
        XCTAssertEqual(presets.preset(brand.id)?.look, look)
    }

    // MARK: Saving

    func testASavedLookFollowsTheEditUntilItChanges() async throws {
        let document = try await open(take())
        XCTAssertNil(document.appliedPreset(in: presets.all()))
        document.edit([.render]) { $0.look = VideoLookFixture.look }
        try document.saveLook(named: "Brand")
        let brand = try XCTUnwrap(document.appliedPreset(in: presets.all()))
        XCTAssertEqual(brand.name, "Brand")
        XCTAssertFalse(document.hasChangedLook(from: brand))
        document.edit([.render]) { $0.look.frame.shadow = 0.9 }
        XCTAssertTrue(document.hasChangedLook(from: brand))
        document.undo()
        XCTAssertFalse(document.hasChangedLook(from: brand))
        document.redo()
        try document.updateLook(brand)
        XCTAssertEqual(presets.preset(brand.id)?.look.frame.shadow, 0.9)
        try presets.delete(brand.id)
        XCTAssertNil(document.appliedPreset(in: presets.all()))
        XCTAssertThrowsError(try document.updateLook(brand)) { XCTAssertEqual($0 as? VideoLookError, .gone) }
        XCTAssertEqual(document.project.look.frame.shadow, 0.9, "the video keeps its look")
    }

    func testAPictureGoesFromOneRecordingToAnother() async throws {
        let first = try await take("first"), second = try await take("second")
        let document = try await open(first)
        let source = try VideoLookFixture.picture(at: directory.appendingPathComponent("wall.png"))
        let name = try XCTUnwrap(document.importBackgroundImage(from: source))
        document.edit([.render]) { project in
            project.look = VideoLookFixture.look
            project.look.frame.background.kind = .image
            project.look.frame.background.imageName = name
        }
        try document.saveLook(named: "Brand")
        let shown = try XCTUnwrap(document.backgroundPictureURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shown.path), "this video still has its picture")
        document.saveNow(synchronously: true)
        try FileManager.default.removeItem(at: first.deletingLastPathComponent())

        let other = try await open(second)
        let brand = try XCTUnwrap(presets.all().first)
        other.applyLook(brand)
        let copy = try XCTUnwrap(other.backgroundPictureURL)
        XCTAssertEqual(copy.deletingLastPathComponent().lastPathComponent, "second")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source))
        XCTAssertFalse(other.hasChangedLook(from: brand))
        try presets.delete(brand.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "videos that use it keep it")
    }

    // MARK: The first opening

    func testNewTakesOpenWithTheChosenLook() async throws {
        let brand = try pictureLook()
        presets.starting = try presets.save(name: "Brand", look: brand.look, picture: brand.picture)
        let movie = try await take()
        let document = try await open(movie)
        let applied = try XCTUnwrap(document.appliedPreset(in: presets.all()))
        XCTAssertEqual(document.project.look, applied.look)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(document.backgroundPictureURL).path))
        XCTAssertFalse(document.canUndo)

        // Once edited, a take keeps its own look whatever is chosen later.
        document.edit([.render]) { $0.look.frame.shadow = 0.9 }
        document.saveNow(synchronously: true)
        presets.starting = try presets.save(name: "Other", look: VideoLook())
        let look = try await open(movie).project.look
        XCTAssertEqual(look, document.project.look)
        // Videos that aren't takes start plain.
        let outside = try await open(RecordingMediaFixture.mixedMovie(in: directory))
        XCTAssertEqual(outside.project.look, VideoLook())
        XCTAssertNil(outside.project.lookPresetID)
    }

    func testTheLookUsedLastBringsItsPicture() throws {
        let last = try pictureLook(), folder = directory.appendingPathComponent("new take")
        presets.keepLast(last.picture)
        let start = VideoEditorDocument.startingLook(over: last.look, directory: folder, hasCameraPlacement: false)
        XCTAssertEqual(start.look, last.look)
        XCTAssertNil(start.preset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("background-1.png").path))
        presets.keepLast(nil)
        let without = VideoEditorDocument.startingLook(over: last.look, directory: directory.appendingPathComponent("newer take"), hasCameraPlacement: false)
        XCTAssertEqual(without.look.frame.background.kind, .gradient, "never a picture that isn't there")
    }

    func testZoomsArePlacedOnlyTheFirstTimeATakeOpens() async throws {
        let movie = try await take()
        var document = try await open(movie)
        XCTAssertFalse(document.takesFirstAutoZoom(wanted: false))
        XCTAssertTrue(document.takesFirstAutoZoom(wanted: true))
        XCTAssertFalse(document.takesFirstAutoZoom(wanted: true))
        document.edit([.segments]) { project in
            project.zooms = [VideoZoomSegment(startTime: 0.2, endTime: 1.5, zoomLevel: 2, center: CGPoint(x: 0.5, y: 0.5), isAutomatic: true)]
        }
        document.undo()
        document.saveNow(synchronously: true)
        document = try await open(movie)
        XCTAssertTrue(document.project.zooms.isEmpty)
        XCTAssertFalse(document.takesFirstAutoZoom(wanted: true), "undone zooms don't come back")

        // Nor when nothing was found to zoom into, and nothing was edited.
        let quiet = try await take("quiet")
        document = try await open(quiet)
        XCTAssertTrue(document.takesFirstAutoZoom(wanted: true))
        document.saveNow(synchronously: true)
        let again = try await open(quiet)
        XCTAssertFalse(again.takesFirstAutoZoom(wanted: true))
        // Without pointer data there is nothing to follow.
        let outside = try await open(RecordingMediaFixture.mixedMovie(in: directory))
        XCTAssertFalse(outside.takesFirstAutoZoom(wanted: true))
    }

    func testAutoZoomOfNewRecordingsIsOffUntilChosen() {
        UserDefaults.standard.removeObject(forKey: VideoEditorDocument.autoZoomKey)
        XCTAssertFalse(VideoEditorDocument.autoZoomsNewRecordings)
        VideoEditorDocument.autoZoomsNewRecordings = true
        XCTAssertTrue(VideoEditorDocument.autoZoomsNewRecordings)
        UserDefaults.standard.removeObject(forKey: VideoEditorDocument.autoZoomKey)
    }

    // MARK: The panel

    func testTheControlsOfTheirOwnGradientComeAndGoWithIt() async throws {
        let document = try await open(take())
        let panel = VideoInspectorView(document: document)
        defer { panel.tearDown() }
        panel.frame = NSRect(x: 0, y: 0, width: 360, height: 600)

        func shown<T: NSView>(_ type: T.Type) -> T? {
            panel.layoutSubtreeIfNeeded()
            var views: [NSView] = [panel]
            while let view = views.popLast() {
                if let found = view as? T { return found }
                views += view.subviews
            }
            return nil
        }
        /// Rows come and go after the click that asked for it.
        func settle() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        /// Clicks a built-in gradient of the first row.
        func pick(_ index: Int) async throws {
            let grid = try XCTUnwrap(shown(VideoSwatchGrid.self))
            let point = NSPoint(x: grid.bounds.width * (CGFloat(index) + 0.5) / 6, y: 12)
            grid.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: grid.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            await settle()
        }
        func turnOwnGradientOn() async throws {
            let swatch = try XCTUnwrap(shown(VideoGradientSwatch.self))
            XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(swatch.action), to: swatch.target, from: swatch))
            await settle()
        }
        var background: VideoBackgroundStyle { document.project.look.frame.background }

        XCTAssertNil(shown(VideoGradientBar.self))
        try await pick(2)
        XCTAssertEqual(background.gradientID, VideoGradientCatalog.id(forStyleIndex: 2))
        try await turnOwnGradientOn()
        XCTAssertNotNil(shown(VideoGradientBar.self))
        XCTAssertEqual(background.shownCustomGradient, VideoCustomGradient(like: BeautifyRenderer.styles[2]),
                       "starts as the gradient picked last, not the one the panel opened with")

        document.edit([.render]) { $0.look.frame.background.customGradient?.kind = .radial }
        try await pick(4)
        XCTAssertNil(background.shownCustomGradient)
        XCTAssertNil(shown(VideoGradientBar.self), "nothing to change while a built-in gradient shows")
        try await turnOwnGradientOn()
        XCTAssertEqual(background.shownCustomGradient?.kind, .radial, "their own gradient comes back as they left it")
    }
}
