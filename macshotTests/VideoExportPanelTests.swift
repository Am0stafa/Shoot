import AppKit
import XCTest

/// The export panel shows what an export would do, and changes only what its
/// controls say.
@MainActor
final class VideoExportPanelTests: XCTestCase {
    private final class Owner: VideoExportPanelOwner {
        var exporter: VideoEditorExporter!
        var activeExportJob: MediaExportCoordinator.Job?
        var savedURL: URL?
        var exportPresetID: String?
        /// Every set of settings the panel handed over.
        var changes: [VideoExportSettings] = []
        var actions: [String] = []

        func exportSettingsChanged(_ settings: VideoExportSettings) { changes.append(settings) }
        func makeCanvasVertical() {
            actions.append("vertical")
            exporter.document.edit([.render]) { $0.look.frame.aspect = .vertical9x16 }
        }
        func saveAction() { actions.append("save") }
        func saveAsAction() { actions.append("save as") }
        func copyAction() { actions.append("copy") }
        func revealAction() { actions.append("reveal") }
        #if !OFFLINE
        func uploadAction() { actions.append("upload") }
        #endif
    }

    private var directory: URL!
    private var owner: Owner!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        owner = Owner()
        let movie = try await ExportFixture.movie(in: directory, size: CGSize(width: 2560, height: 1440), frames: 3, tones: [440])
        owner.exporter = VideoEditorExporter(document: try await ExportFixture.document(movie, in: directory))
        UserDefaults.standard.removeObject(forKey: VideoExportPresetStore.customPresetsKey)
    }
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: VideoExportPresetStore.customPresetsKey)
        owner = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func panel(_ format: VideoExportFormat = .mp4, _ change: (inout VideoExportSettings) -> Void = { _ in }) -> VideoExportPanel {
        var settings = VideoExportSettings()
        settings.format = format
        change(&settings)
        return VideoExportPanel(settings: settings, owner: owner)
    }

    /// Picks a row the way a click does.
    private func pick(_ title: String, in menu: NSPopUpButton, line: UInt = #line) {
        guard let index = menu.itemArray.firstIndex(where: { $0.title == title }) else {
            return XCTFail("no “\(title)” in \(menu.itemTitles)", line: line)
        }
        menu.selectItem(at: index)
        XCTAssertTrue(menu.sendAction(menu.action, to: menu.target), line: line)
    }
    private func type(_ text: String, into field: NSTextField, of panel: VideoExportPanel) {
        field.stringValue = text
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }
    private func descendants(of view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    private func shownButton(_ title: String, in panel: VideoExportPanel) -> NSButton? {
        descendants(of: panel).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }
    private func button(_ title: String, in panel: VideoExportPanel, line: UInt = #line) throws -> NSButton {
        try XCTUnwrap(shownButton(title, in: panel), "no button “\(title)”", line: line)
    }

    // MARK: Rows

    func testAFormatShowsOnlyWhatItUses() {
        func rows(_ format: VideoExportFormat, _ change: (inout VideoExportSettings) -> Void = { _ in }) -> Set<VideoExportPanel.Row> {
            var settings = VideoExportSettings()
            settings.format = format
            change(&settings)
            return VideoExportPanel.visibleRows(for: settings)
        }
        let always: Set<VideoExportPanel.Row> = [.preset, .format, .formatHint]
        for format in [VideoExportFormat.mp4, .hevc] {
            XCTAssertEqual(rows(format), always.union([.resolution, .frameRate, .fileSize, .quality]))
            XCTAssertEqual(rows(format) { $0.sizeLimit = 25 }, always.union([.resolution, .frameRate, .fileSize, .limitHint]),
                           "a limit decides the quality")
        }
        XCTAssertEqual(rows(.prores422) { $0.sizeLimit = 25 }, always.union([.resolution, .frameRate]))
        XCTAssertEqual(rows(.prores4444), always.union([.resolution, .frameRate, .transparency]))
        XCTAssertEqual(rows(.gif), always.union([.resolution, .gifRate, .loop]))
        XCTAssertEqual(rows(.gif) { $0.gifResolution = .exact(width: 300, height: 200) },
                       always.union([.resolution, .canvas, .gifRate, .loop]))
        XCTAssertEqual(rows(.audio) { $0.mp4Resolution = .exact(width: 300, height: 200) }, always)
    }

    func testThePanelFollowsItsRows() {
        let panel = panel()
        XCTAssertEqual(panel.frame.width, VideoExportPanel.widths.lowerBound, "English needs no more")
        XCTAssertEqual(panel.frame.size, panel.fittingSize)
        let tall = panel.frame.height
        pick(VideoExportFormat.audio.title, in: panel.formatMenu)
        XCTAssertLessThan(panel.frame.height, tall)
        XCTAssertEqual(panel.frame.size, panel.fittingSize)
        for format in VideoExportFormat.available {
            pick(format.title, in: panel.formatMenu)
            XCTAssertEqual(panel.frame.width, VideoExportPanel.widths.lowerBound, "\(format) is wider than the panel")
            XCTAssertEqual(owner.changes.last?.format, format)
        }
    }

    /// The controls stay where they are when another format needs other rows,
    /// and are wide enough for everything they can say.
    func testControlsKeepTheirPlace() {
        let panel = panel()
        let place = panel.formatMenu.convert(panel.formatMenu.bounds, to: panel)
        XCTAssertGreaterThan(place.width, panel.frame.width / 2)
        func check(_ what: String) {
            let now = panel.formatMenu.convert(panel.formatMenu.bounds, to: panel)
            XCTAssertEqual(now.minX, place.minX, accuracy: 0.5, what)
            XCTAssertEqual(now.width, place.width, accuracy: 0.5, what)
            for menu in [panel.presetMenu, panel.formatMenu, panel.resolutionMenu, panel.frameRateMenu, panel.fileSizeMenu]
                where !menu.isHiddenOrHasHiddenAncestor {
                XCTAssertGreaterThanOrEqual(menu.frame.width, menu.intrinsicContentSize.width, "\(what): \(menu.titleOfSelectedItem ?? "")")
            }
        }
        for format in VideoExportFormat.available {
            pick(format.title, in: panel.formatMenu)
            check(format.title)
        }
        for preset in VideoExportPresetStore.builtIns {
            pick(preset.name, in: panel.presetMenu)
            check(preset.name)
        }
    }

    /// A text that is cut off can say something else: in Russian “Save As…” lost
    /// everything but “Save”.
    func testEveryTextFitsInEveryLanguage() {
        defer { LanguageManager.shared.useForTesting(nil) }
        let languages = Bundle(for: Self.self).localizations.filter { $0 != "Base" }
        XCTAssertGreaterThan(languages.count, 30)
        for language in languages {
            LanguageManager.shared.useForTesting(language)
            let panel = panel(), width = panel.frame.width
            XCTAssertTrue(VideoExportPanel.widths.contains(width), "\(language): \(width)")
            for format in VideoExportFormat.available {
                pick(format.title, in: panel.formatMenu)
                panel.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.frame.width, width, "\(language), \(format): the controls moved")
                for view in descendants(of: panel) where !view.isHiddenOrHasHiddenAncestor {
                    let text: String
                    switch view {
                    case let button as NSButton: text = button.title
                    case let segments as NSSegmentedControl: text = segments.label(forSegment: 0) ?? ""
                    case let label as NSTextField where !label.isEditable && label.cell?.wraps == false: text = label.stringValue
                    default: continue
                    }
                    XCTAssertGreaterThanOrEqual(view.bounds.width + 1, view.intrinsicContentSize.width, "\(language), \(format): \(text)")
                }
            }
        }
    }

    // MARK: Settings

    func testPickingWhatIsShownChangesNothing() {
        // On this canvas a 3840 choice shows as Original, and 60 fps as the
        // take's own 30.
        let panel = panel { $0.mp4Resolution = .longEdge(3840); $0.frameRate = .fixed(60) }
        for menu in [panel.resolutionMenu, panel.frameRateMenu, panel.fileSizeMenu, panel.formatMenu] {
            pick(menu.titleOfSelectedItem ?? "", in: menu)
        }
        XCTAssertEqual(owner.changes, [])
        XCTAssertEqual(panel.settings.mp4Resolution, .longEdge(3840))
        XCTAssertEqual(panel.settings.frameRate, .fixed(60))
    }

    func testOnlyFrameRatesThatChangeSomethingAreOffered() {
        let panel = panel()
        XCTAssertEqual(panel.frameRateMenu.itemTitles, ["30 fps  (Original)", "25 fps", "24 fps"])
        pick("24 fps", in: panel.frameRateMenu)
        XCTAssertEqual(owner.changes.last?.frameRate, .fixed(24))
        pick("30 fps  (Original)", in: panel.frameRateMenu)
        XCTAssertEqual(owner.changes.last?.frameRate, .source)
        // A zoom is drawn at any moment, so more frames show more of it.
        owner.exporter.document.edit([.render, .segments]) { $0.zooms = [VideoZoomSegment(startTime: 0, endTime: 0.1)] }
        panel.reload()
        XCTAssertEqual(panel.frameRateMenu.itemTitles, ["30 fps  (Original)", "60 fps", "25 fps", "24 fps"])
    }

    func testACustomSizeStartsFromTheOneShownAndIsTyped() throws {
        let panel = panel { $0.mp4Resolution = .longEdge(1280) }
        pick("Custom…", in: panel.resolutionMenu)
        XCTAssertEqual(panel.settings.mp4Resolution, .exact(width: 1280, height: 720))
        XCTAssertEqual([panel.widthField.stringValue, panel.heightField.stringValue], ["1280", "720"])
        type("1080", into: panel.widthField, of: panel)
        type("1080", into: panel.heightField, of: panel)
        XCTAssertEqual(owner.changes.last?.mp4Resolution, .exact(width: 1080, height: 1080))
        XCTAssertTrue(panel.summary.stringValue.contains("1080×1080"), panel.summary.stringValue)
        // Half a number is no size: the last one stays, and nothing is saved
        // while the panel shows another.
        type("10", into: panel.widthField, of: panel)
        XCTAssertEqual(panel.settings.mp4Resolution, .exact(width: 1080, height: 1080))
        XCTAssertFalse(panel.message.isHidden)
        XCTAssertFalse(try button("Save", in: panel).isEnabled)
        type("100", into: panel.widthField, of: panel)
        XCTAssertTrue(panel.message.isHidden)
        XCTAssertTrue(try button("Save", in: panel).isEnabled)
        pick("2560 × 1440  (Original)", in: panel.resolutionMenu)
        XCTAssertEqual(owner.changes.last?.mp4Resolution, .original)
    }

    func testAFileSize() throws {
        let panel = panel()
        XCTAssertEqual(panel.fileSizeMenu.titleOfSelectedItem, "No limit")
        pick("Under 25 MB", in: panel.fileSizeMenu)
        XCTAssertEqual(owner.changes.last?.sizeLimit, 25)
        pick("Custom…", in: panel.fileSizeMenu)
        XCTAssertEqual(panel.limitField.stringValue, "25", "it starts from the one that was picked")
        type("8", into: panel.limitField, of: panel)
        XCTAssertEqual(owner.changes.last?.sizeLimit, 8)
        type("0", into: panel.limitField, of: panel)
        XCTAssertEqual(panel.settings.sizeLimit, 8)
        XCTAssertFalse(try button("Save", in: panel).isEnabled)
        pick("No limit", in: panel.fileSizeMenu)
        XCTAssertEqual(owner.changes.last?.sizeLimit, .some(nil))
        XCTAssertTrue(try button("Save", in: panel).isEnabled)
        // A size the menu doesn't have is one that was typed.
        XCTAssertEqual(self.panel { $0.sizeLimit = 40 }.fileSizeMenu.titleOfSelectedItem, "Custom…")
        XCTAssertEqual(self.panel { $0.sizeLimit = 50 }.fileSizeMenu.titleOfSelectedItem, "Under 50 MB")
    }

    /// Whoever can't export learns why before pressing Save.
    func testAnImpossibleExportCannotStart() throws {
        owner.exporter.document.edit([.render]) { $0.muted = true }
        let panel = panel(.audio)
        XCTAssertFalse(panel.message.stringValue.isEmpty)
        for title in ["Save", "Save As…", "Copy"] { XCTAssertFalse(try button(title, in: panel).isEnabled, title) }
        pick(VideoExportFormat.mp4.title, in: panel.formatMenu)
        XCTAssertTrue(panel.message.isHidden)
        try button("Save", in: panel).performClick(nil)
        try button("Copy", in: panel).performClick(nil)
        XCTAssertEqual(owner.actions, ["save", "copy"])
    }

    func testNumbersAreReadInTheUsersDigits() {
        XCTAssertEqual(VideoExportPanel.number(in: " 1920 "), 1920)
        for nonsense in ["", "abc", "12.5", "1e3000", "-"] { XCTAssertNil(VideoExportPanel.number(in: nonsense), nonsense) }
    }

    // MARK: Presets

    func testAPresetSetsThePanelAndAChangeLeavesIt() throws {
        let panel = panel(.gif)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Docs GIF", "GIF's defaults")
        pick("YouTube 1080p", in: panel.presetMenu)
        XCTAssertEqual(owner.exportPresetID, "youtube-1080p")
        XCTAssertEqual(owner.changes.last?.format, .mp4)
        XCTAssertEqual(owner.changes.last?.mp4Resolution, .longEdge(1920))
        XCTAssertEqual(panel.formatMenu.titleOfSelectedItem, VideoExportFormat.mp4.title)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "YouTube 1080p")
        pick("24 fps", in: panel.frameRateMenu)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Custom")
        pick("30 fps  (Original)", in: panel.frameRateMenu)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "YouTube 1080p")
    }

    func testAVerticalPresetOffersToTurnTheCanvas() throws {
        let panel = panel()
        pick("Social vertical", in: panel.presetMenu)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Social vertical")
        XCTAssertEqual(owner.exporter.document.project.look.frame.aspect, .auto, "a preset never edits the video")
        try button("Switch to 9:16", in: panel).performClick(nil)
        XCTAssertEqual(owner.actions, ["vertical"])
        XCTAssertNil(shownButton("Switch to 9:16", in: panel), "the canvas is vertical now")
        XCTAssertTrue(panel.summary.stringValue.contains("1080×1920"), panel.summary.stringValue)
        // Other presets don't mind.
        owner.exporter.document.edit([.render]) { $0.look.frame.aspect = .auto }
        pick("YouTube 1080p", in: panel.presetMenu)
        XCTAssertNil(shownButton("Switch to 9:16", in: panel))
    }

    func testSavingRenamingAndDeletingAPreset() throws {
        let panel = panel(.hevc)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Custom")
        pick("Save as Preset…", in: panel.presetMenu)
        XCTAssertFalse(panel.nameField.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Custom", "the menu shows the settings, not the command")
        type("Team", into: panel.nameField, of: panel)
        XCTAssertTrue(panel.control(panel.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertTrue(panel.nameField.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Team")
        XCTAssertEqual(VideoExportPresetStore.custom().map(\.name), ["Team"])
        XCTAssertEqual(owner.changes, [], "naming settings doesn't change them")

        pick("Rename “Team”…", in: panel.presetMenu)
        XCTAssertEqual(panel.nameField.stringValue, "Team")
        type("GitHub (under 10 MB)", into: panel.nameField, of: panel)
        XCTAssertTrue(panel.control(panel.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(panel.nameField.isHiddenOrHasHiddenAncestor, "that name is taken")
        type("Squad", into: panel.nameField, of: panel)
        XCTAssertTrue(panel.control(panel.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Squad")

        pick("Rename “Squad”…", in: panel.presetMenu)
        type("Other", into: panel.nameField, of: panel)
        XCTAssertTrue(panel.control(panel.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Squad")

        // The same name again takes the new settings.
        pick("Under 10 MB", in: panel.fileSizeMenu)
        pick("Save as Preset…", in: panel.presetMenu)
        type("squad", into: panel.nameField, of: panel)
        try button("Replace", in: panel).performClick(nil)
        XCTAssertEqual(VideoExportPresetStore.custom().map(\.settings.sizeLimit), [10])

        pick("Delete “squad”", in: panel.presetMenu)
        XCTAssertEqual(VideoExportPresetStore.custom(), [])
        XCTAssertEqual(panel.presetMenu.titleOfSelectedItem, "Custom")
        XCTAssertEqual(panel.settings.sizeLimit, 10, "the settings stay")
    }

    // MARK: Progress

    func testARunningExportTakesThePlaceOfTheForm() async throws {
        let coordinator = MediaExportCoordinator()
        let steps = AsyncStream<Double>.makeStream()
        let job = coordinator.start(title: "Take.mp4", status: "Exporting...", frames: 100, operation: { _, report in
            for await step in steps.stream { report(step) }
        }, completion: { [owner] _ in
            owner?.activeExportJob = nil
            owner?.savedURL = URL(fileURLWithPath: "/tmp/Take.mp4")
        })
        owner.activeExportJob = job
        let panel = panel()
        let progress = try XCTUnwrap(descendants(of: panel).first { $0 is VideoExportProgressView } as? VideoExportProgressView)
        XCTAssertFalse(progress.isHidden)
        XCTAssertTrue(panel.formatMenu.isHiddenOrHasHiddenAncestor)
        XCTAssertNil(shownButton("Save", in: panel))
        func wait(for text: String) async {
            for _ in 0..<500 where progress.status.stringValue != text { try? await Task.sleep(nanoseconds: 2_000_000) }
            XCTAssertEqual(progress.status.stringValue, text)
        }
        steps.continuation.yield(0.42)
        await wait(for: "Exporting... 42%")
        steps.continuation.yield(1)
        await wait(for: "Finishing file…")
        steps.continuation.finish()
        for _ in 0..<500 where !progress.isHidden { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(progress.isHidden)
        XCTAssertFalse(panel.formatMenu.isHiddenOrHasHiddenAncestor)
        try button("Show in Finder", in: panel).performClick(nil)
        XCTAssertEqual(owner.actions, ["reveal"])
    }

    func testCancelInThePanelStopsTheExport() async throws {
        let coordinator = MediaExportCoordinator()
        var result: Result<Void, Error>?
        let job = coordinator.start(title: "Take.mp4", status: "Exporting...", frames: nil, operation: { cancellation, _ in
            while true {
                try cancellation.check()
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }, completion: { result = $0 })
        owner.activeExportJob = job
        let panel = panel()
        try button("Cancel", in: panel).performClick(nil)
        await coordinator.waitUntilIdle()
        guard case .failure(let error)? = result else { return XCTFail("it went on") }
        XCTAssertTrue(error is CancellationError)
        for _ in 0..<500 where panel.formatMenu.isHiddenOrHasHiddenAncestor { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertFalse(panel.formatMenu.isHiddenOrHasHiddenAncestor)
    }
}
