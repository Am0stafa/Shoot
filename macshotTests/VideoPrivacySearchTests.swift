import AVFoundation
import XCTest

/// The list of private texts in the editor: what the user chooses of it is hidden
/// in one step, and nothing else ever is. Nobody is told that a video is clean when
/// it wasn't read, neither by the list nor by a file that waited for it.
@MainActor
final class VideoPrivacySearchTests: XCTestCase {
    private var directory: URL!
    private var panel: VideoInspectorView?, window: NSWindow?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        panel?.tearDown()
        (panel, window) = (nil, nil)
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Films

    private nonisolated struct Words: Sendable {
        let text: String, at: CGPoint
        /// The frames in which it is on the page.
        let frames: [ClosedRange<Int>]
        func isThere(_ frame: Int) -> Bool { frames.contains { $0.contains(frame) } }
    }

    private nonisolated static let address = Words(text: "jane.roe@example.com", at: CGPoint(x: 140, y: 60), frames: [10...24, 62...89]),
                                   card = Words(text: "4111 1111 1111 1111", at: CGPoint(x: 140, y: 200), frames: [30...80])

    private static func draw(_ words: [Words], _ frame: Int, showing: Bool = true, in context: CGContext) {
        Sheet.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), gray: 1, in: context)
        for line in 0..<12 { Sheet.write("Note \(line * 7_919 % 977)", at: CGPoint(x: 20, y: 20 + CGFloat(line) * 30), in: context) }
        for words in words where showing && words.isThere(frame) { Sheet.write(words.text, at: words.at, in: context) }
    }

    private static func reader(_ words: [Words]) -> ScreenReaderStub {
        ScreenReaderStub { time in
            let frame = Int((time * 30).rounded())
            return words.filter { $0.isThere(frame) }.map { .init(text: $0.text, rect: Sheet.rect($0.text, at: $0.at)) }
        }
    }

    private func document(_ words: [Words], frames: Int = 90) async throws -> VideoEditorDocument {
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 640, height: 400), frames: frames) { Self.draw(words, $1, in: $0) }
        let document = try await ExportFixture.document(movie, in: directory)
        document.edit([.render]) { $0.look = VideoLook() }
        document.privacySearch.readText = { [reader = Self.reader(words)] in reader.read($0, $1, $2) }
        return document
    }

    /// Searches, and says how it ended.
    @discardableResult
    private func search(_ document: VideoEditorDocument, meanwhile: () throws -> Void = {}) async throws -> VideoPrivacySearch.Ending {
        let done = expectation(description: "it says how it went"), search = document.privacySearch
        var ending: VideoPrivacySearch.Ending?
        search.onFinish = { ending = $0; done.fulfill() }
        search.start(kinds: SensitiveTextDetector.defaultKinds)
        XCTAssertTrue(search.isSearching)
        XCTAssertNil(search.results)
        try meanwhile()
        await fulfillment(of: [done], timeout: 150)
        XCTAssertFalse(search.isSearching)
        return try XCTUnwrap(ending)
    }

    // MARK: Choosing

    func testOnlyWhatIsChosenIsHiddenAndInOneStep() async throws {
        let words = [Self.address, Self.card]
        let pair = try await TwinFixture.documents(in: directory, size: CGSize(width: 640, height: 400), frames: 90) { Self.draw(words, $1, showing: $2, in: $0) }
        let document = pair.secret, search = document.privacySearch, empty = document.project.encoded()
        search.readText = { [reader = Self.reader(words)] in reader.read($0, $1, $2) }
        guard case .done(let results) = try await self.search(document) else { return XCTFail("done") }
        XCTAssertTrue(results.isComplete, "\(results.unread)")
        XCTAssertEqual(results.kinds, [.creditCard, .email], "the most harmful ones first")
        XCTAssertEqual(results.entries.map(\.finding.covers.count), [2, 1], "one entry for a text, however often it is there")
        XCTAssertEqual(document.project.encoded(), empty, "nothing is hidden before somebody has chosen")
        XCTAssertFalse(document.canUndo)
        let address = results.entries[0].id, card = results.entries[1].id
        XCTAssertEqual(search.chosen.map(\.id), [address, card])
        // Where a row leads to is where the text can be read.
        XCTAssertTrue(results.entries.allSatisfy { entry in entry.finding.covers.allSatisfy { $0.span.contains(entry.finding.moment(of: $0)) } })
        for (entry, words) in zip(results.entries, words) {
            for moment in entry.finding.moments(in: []) { XCTAssertTrue(words.isThere(Int((moment * 30).rounded())), "\(words.frames): \(moment)") }
        }

        search.choose(false, [address])
        XCTAssertEqual(search.style, .solid, "as in Settings")
        search.hide()
        XCTAssertEqual(document.project.censors.map(\.finding), ["credit_card"])
        XCTAssertEqual(document.project.censors.first?.style, .solid)
        XCTAssertEqual(search.hidden, [card])
        XCTAssertEqual(search.chosen.count, 0)
        let one = document.project.encoded()
        search.hide()
        XCTAssertEqual(document.project.encoded(), one, "there is nothing left to hide")

        document.undo()
        XCTAssertEqual(document.project.encoded(), empty, "one step takes it back")
        XCTAssertEqual(search.hidden, [])
        XCTAssertEqual(search.chosen.map(\.id), [card], "the list still knows what was chosen")
        document.redo()
        XCTAssertEqual(search.hidden, [card])

        search.choose(true, [address])
        search.style = .blur
        search.hide()
        XCTAssertEqual(search.hidden, [address, card])
        XCTAssertEqual(document.project.censors.map(\.style), [.solid, .blur, .blur])
        XCTAssertEqual(Set(document.project.censors.map(\.group)).count, 2, "each time can be taken back as a whole")
        XCTAssertFalse(document.project.censors.contains { $0.group == nil })

        // The same covers on the recording without them make the same video.
        document.edit([.render]) { $0.censors.forEach { $0.style = .solid } }
        pair.clean.edit([.segments, .render]) { $0.censors = VideoProject.decode(document.project.encoded())?.censors ?? [] }
        let left = try TwinFixture.differences(document, pair.clean)
        XCTAssertTrue(left.all.isEmpty, "\(left.all.count) frames show some of it: \(left.all.prefix(4))")

        // A second search finds the same, and doesn't hide it again.
        guard case .done(let again) = try await self.search(document) else { return XCTFail("done") }
        XCTAssertEqual(again.entries.count, 2)
        XCTAssertEqual(search.hidden.count, 2)
        let all = document.project.encoded()
        search.hide()
        XCTAssertEqual(document.project.encoded(), all)

        document.select(.censor(document.project.censors[1].id))
        search.removeCovers(of: document.project.censors[1].group)
        XCTAssertNil(document.selection)
        XCTAssertEqual(document.project.censors.map(\.finding), ["credit_card"])
        search.removeCovers()
        XCTAssertEqual(document.project.censors.count, 0)
        document.undo()
        document.undo()
        XCTAssertEqual(search.covers().count, 3)
        // A box that somebody has drawn isn't one of them.
        document.edit([.segments, .render]) { $0.censors.append(VideoCensorSegment(startTime: 0, endTime: 1)) }
        search.removeCovers()
        XCTAssertEqual(document.project.censors.count, 1)
        search.clear()
        XCTAssertNil(search.results)
    }

    /// What the editor writes is read by others: the project, and what it tells them.
    func testNothingThatWasReadIsWritten() async throws {
        let document = try await document([Self.address, Self.card]), search = document.privacySearch
        guard case .done(let results) = try await self.search(document) else { return XCTFail("done") }
        search.hide()
        document.saveNow(synchronously: true)
        var files = 0
        for case let file as URL in FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)! where file.pathExtension == "json" {
            files += 1
            let written = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            for text in ["jane", "example.com", "4111", "1111 1111"] { XCTAssertFalse(written.contains(text), "\(file.lastPathComponent): \(text)") }
        }
        XCTAssertGreaterThan(files, 0)
        var described = ""
        dump(results, to: &described)
        dump(document.project.censors, to: &described)
        for text in ["jane", "4111"] { XCTAssertFalse(described.contains(text)) }
    }

    /// What counts as hidden: the whole text for the whole time.
    func testWhatTheUserMovesAwayIsNotHiddenAnyMore() async throws {
        let document = try await document([Self.card]), search = document.privacySearch
        try await self.search(document)
        search.hide()
        XCTAssertEqual(search.hidden.count, 1)
        func assertHidden(_ isHidden: Bool, _ name: String, line: UInt = #line, _ change: (VideoProject, VideoCensorSegment) -> Void) {
            document.edit([.segments, .render]) { change($0, $0.censors[0]) }
            XCTAssertEqual(search.hidden.count, isHidden ? 1 : 0, name, line: line)
            XCTAssertEqual(search.chosen.count, isHidden ? 0 : 1, name, line: line)
            document.undo()
        }
        assertHidden(false, "shorter") { $1.endTime -= 0.2 }
        assertHidden(true, "longer") { $1.startTime -= 0.2 }
        assertHidden(false, "it fades in") { $1.fadeIn = 0.2 }
        assertHidden(false, "elsewhere") { $1.path = nil; $1.rect.origin.x += 0.02 }
        assertHidden(true, "a larger box that stays") { $1.path = nil; $1.rect = $1.rect.insetBy(dx: -0.02, dy: -0.02) }
        assertHidden(true, "cut in two") { project, cover in
            let second = VideoCensorSegment(startTime: 2, endTime: cover.endTime, style: .blur)
            second.path = cover.path
            cover.endTime = 2
            project.censors.append(second)
        }
        assertHidden(false, "cut in two, and one of them is gone") { $1.endTime = 2 }
        XCTAssertEqual(search.hidden.count, 1)
    }

    // MARK: What wasn't read

    func testAVideoThatWasOnlyReadRoughlyIsNeverCalledClean() async throws {
        let document = try await document([]), search = document.privacySearch
        guard case .done(let clean) = try await self.search(document) else { return XCTFail("done") }
        XCTAssertTrue(clean.isComplete)
        XCTAssertEqual(clean.entries.count, 0)

        let reader = Self.reader([])
        reader.answer = { .success(OCRReading(lines: $1.lines, isAccurate: false)) }
        search.readText = { reader.read($0, $1, $2) }
        guard case .done(let rough) = try await self.search(document) else { return XCTFail("done") }
        XCTAssertFalse(rough.isComplete)
        XCTAssertTrue(rough.isReaderFailing)

        // It finds what it can, and says that there may be more.
        let some = Self.reader([Self.card])
        some.answer = { number, reading in number == 0 ? .failure(CocoaError(.fileReadUnknown)) : .success(reading) }
        let other = try await self.document([Self.card])
        other.privacySearch.readText = { some.read($0, $1, $2) }
        guard case .done(let part) = try await self.search(other) else { return XCTFail("done") }
        XCTAssertEqual(part.entries.count, 1)
        XCTAssertFalse(part.isComplete)
        XCTAssertFalse(part.unread.isEmpty)
    }

    func testItCanBeStoppedAtOnceAndStartedAgain() async throws {
        let document = try await document([Self.card]), search = document.privacySearch
        let stuck = Self.reader([Self.card])
        stuck.answer = { _, _ in nil }
        search.readText = { stuck.read($0, $1, $2) }
        let start = ProcessInfo.processInfo.systemUptime
        guard case .cancelled = try await self.search(document, meanwhile: {
            search.start()
            Task {
                while stuck.reads.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
                search.cancel()
            }
        }) else { return XCTFail("cancelled") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 20)
        XCTAssertNil(search.results)
        // The next one isn't held up by what the first one waits for.
        search.readText = { [reader = Self.reader([Self.card])] in reader.read($0, $1, $2) }
        guard case .done(let results) = try await self.search(document) else { return XCTFail("done") }
        XCTAssertEqual(results.entries.count, 1)
        XCTAssertEqual(stuck.reads.count, 1)
        // Nobody loses the list for a second search that ends without one.
        search.choose(false, Set(results.entries.map(\.id)))
        guard case .cancelled = try await self.search(document, meanwhile: { search.cancel() }) else { return XCTFail("cancelled") }
        XCTAssertEqual(search.results?.entries.map(\.id), results.entries.map(\.id))
        XCTAssertEqual(search.chosen.count, 0, "as it was left")
        try FileManager.default.removeItem(at: document.source.mediaURL)
        guard case .failed(let reason) = try await self.search(document) else { return XCTFail("failed") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(search.results?.entries.map(\.id), results.entries.map(\.id))
    }

    // MARK: Files that wait

    func testAFileWaitsForTheSearchAndIsNotMadeWhenSomebodyHasToLook() async throws {
        let document = try await document([Self.card]), search = document.privacySearch, exporter = VideoEditorExporter(document: document)
        var settings = VideoExportSettings()
        settings.format = .prores422
        func job() throws -> (VideoExportJob, URL) {
            let url = directory.appendingPathComponent(UUID().uuidString + ".mov")
            return (try exporter.mp4Job(settings, outputURL: url), url)
        }
        func assertFails(_ job: (VideoExportJob, URL)?, _ reason: String, line: UInt = #line) async throws {
            let job = try XCTUnwrap(job, line: line)
            do {
                try await job.0.export(to: job.1)
                XCTFail("it was made", line: line)
            } catch { XCTAssertEqual(error.localizedDescription, reason, line: line) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.1.path), line: line)
        }
        var waiting: (VideoExportJob, URL)?
        func ask() throws {
            waiting = try job()
            XCTAssertEqual(waiting?.0.waitsFor, "Looking for private information first...")
        }

        try await self.search(document, meanwhile: ask)
        try await assertFails(waiting, "Private information was found. Choose what to hide, then export again.")
        XCTAssertNil(try job().0.waitsFor, "the user knows by now, and may export it like this")
        search.hide()
        // Hidden before, it is found again and nobody has to do anything.
        try await self.search(document, meanwhile: ask)
        var made = try XCTUnwrap(waiting)
        try await made.0.export(to: made.1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: made.1.path))
        // Not hidden, but that part isn't in the video.
        document.edit(.all) { $0.censors = []; $0.trimEnd = 0.4 }
        try await self.search(document, meanwhile: ask)
        made = try XCTUnwrap(waiting)
        try await made.0.export(to: made.1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: made.1.path))
        document.edit(.all) { $0.trimEnd = 3 }

        try await self.search(document) { try ask(); search.cancel() }
        try await assertFails(waiting, "The search for private information was stopped. Export again to do without it.")

        let rough = Self.reader([])
        rough.answer = { .success(OCRReading(lines: $1.lines, isAccurate: false)) }
        search.readText = { rough.read($0, $1, $2) }
        try await self.search(document, meanwhile: ask)
        try await assertFails(waiting, "Some of the video couldn't be searched for private information. Look at those places in the Privacy panel, then export again.")

        // A frame of a part that the trim leaves out shows it all the same.
        search.readText = { [reader = Self.reader([Self.card])] in reader.read($0, $1, $2) }
        document.edit(.all) { $0.trimEnd = 0.4 }
        var frames: [VideoAfterCovers<VideoFrameGrab.Request>] = [], questions: [VideoUnfinishedCovers.Work] = []
        try await self.search(document) {
            for time in [0.2, 1.5] { frames.append(try exporter.frameJob(at: time, trim: 0...0.4, settings: settings)) }
            questions = document.unfinishedCovers.questions
        }
        _ = try await frames[0].make { _ in }
        do {
            _ = try await frames[1].make { _ in }
            XCTFail("the card number is in it")
        } catch { XCTAssertEqual(error.localizedDescription, "Private information was found. Choose what to hide, then export again.") }
        // Its answer came while a save panel was open. The file isn't made then either.
        XCTAssertEqual(questions.count, 1)
        XCTAssertNoThrow(try VideoUnfinishedCovers.check(questions, for: document.project, showing: document.project.kept))
        XCTAssertThrowsError(try VideoUnfinishedCovers.check(questions, for: document.project, showing: 0...3))
        search.hide()
        XCTAssertNoThrow(try VideoUnfinishedCovers.check(questions, for: document.project, showing: 0...3))
        XCTAssertTrue(document.unfinishedCovers.questions.isEmpty, "a panel that is opened now has nothing to ask")
        document.edit(.all) { $0.censors = []; $0.trimEnd = 3 }

        // The window closes meanwhile. The file still learns what there is.
        search.readText = { [reader = Self.reader([Self.card])] in reader.read($0, $1, $2) }
        search.start(kinds: SensitiveTextDetector.defaultKinds)
        try ask()
        search.tearDown()
        try await assertFails(waiting, "Private information was found. Choose what to hide, then export again.")

        // There is no recording to search any more.
        try FileManager.default.removeItem(at: document.source.mediaURL)
        try await self.search(document, meanwhile: ask)
        try await assertFails(waiting, "The recording couldn't be searched for private information. Export again to do without it.")
    }

    // MARK: The panel

    private func show(_ document: VideoEditorDocument) -> VideoInspectorView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 900), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let panel = VideoInspectorView(document: document)
        panel.frame = window.contentLayoutRect
        window.contentView?.addSubview(panel)
        document.privacySearch.onChange = { [weak panel] in panel?.privacySearchChanged() }
        document.privacySearch.onProgress = { [weak panel] in panel?.refreshLiveValues() }
        panel.show(section: .privacy)
        (self.panel, self.window) = (panel, window)
        return panel
    }

    private func all<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        view.subviews.flatMap { sub -> [V] in
            guard !sub.isHidden else { return [] }
            return ((sub as? V).map { [$0] } ?? []) + all(type, in: sub)
        }
    }

    private func texts(_ view: NSView) -> [String] { all(NSTextField.self, in: view).map(\.stringValue) }
    private func button(_ title: String, in view: NSView) -> VideoPillButton? { all(VideoPillButton.self, in: view).first { $0.title == title || $0.attributedTitle.string == title } }

    func testThePanel() async throws {
        let many = (0..<30).map { Words(text: "user\(10 + $0)@example.com", at: CGPoint(x: 120 + CGFloat($0 / 15) * 250, y: 12 + CGFloat($0 % 15) * 25), frames: [5...35]) }
        let document = try await document(many + [Self.card].map { Words(text: $0.text, at: CGPoint(x: 120, y: 384), frames: [40...59]) }, frames: 60)
        let search = document.privacySearch, panel = show(document)
        XCTAssertTrue(button("Find Private Information", in: panel)?.isEnabled == true)
        XCTAssertEqual(all(VideoFindingRow.self, in: panel).count, 0)

        try await self.search(document) {
            XCTAssertNil(button("Find Private Information", in: panel))
            XCTAssertNotNil(button("Cancel", in: panel), "\(texts(panel))")
            XCTAssertTrue(texts(panel).contains("Reading what is on screen…"))
        }
        let results = try XCTUnwrap(search.results)
        XCTAssertEqual(results.entries.count, 31)
        XCTAssertTrue(texts(panel).contains("Found: 31. Nothing is hidden yet. Choose what to hide."), "\(texts(panel))")
        XCTAssertFalse(texts(panel).contains { $0.contains("user1") || $0.contains("4111") }, "it shows pictures, never what was read")
        XCTAssertEqual(all(VideoFindingRow.self, in: panel).count, 1 + 12, "the first ones of each kind")
        try XCTUnwrap(button("Show 18 More", in: panel)).performClick(nil)
        var rows = all(VideoFindingRow.self, in: panel)
        XCTAssertEqual(rows.count, 31)
        XCTAssertNil(button("Show 18 More", in: panel))
        XCTAssertTrue(rows.allSatisfy { $0.accessibilityLabel()?.contains("0:0") == true }, "\(rows.compactMap { $0.accessibilityLabel() }.prefix(2))")
        panel.layoutSubtreeIfNeeded()
        XCTAssertTrue(rows.allSatisfy { abs($0.frame.width - (VideoInspectorView.panelWidth - 32 - 8)) <= 1 }, "\(rows[0].frame)")

        // One of them is left out, then all addresses, then all but the card.
        func boxes() -> [VideoChoiceBox] { all(VideoChoiceBox.self, in: panel) }
        func heading(_ title: String) throws -> VideoChoiceBox { try XCTUnwrap(boxes().first { $0.attributedTitle.string == title }) }
        XCTAssertEqual(try heading("Emails").state, .on)
        try XCTUnwrap(all(VideoChoiceBox.self, in: rows[4]).first).performClick(nil)
        XCTAssertEqual(search.chosen.count, 30)
        XCTAssertEqual(try heading("Emails").state, .mixed)
        XCTAssertNotNil(button("Hide Selected (30)", in: panel))
        try heading("Emails").performClick(nil)
        XCTAssertEqual(search.chosen.count, 31, "the first click on the heading chooses all")
        try heading("Emails").performClick(nil)
        XCTAssertEqual(search.chosen.count, 1)
        XCTAssertEqual(try heading("Emails").state, .off)
        try heading("Credit Cards").performClick(nil)
        XCTAssertEqual(button("Hide Selected", in: panel)?.isEnabled, false)
        try heading("Emails").performClick(nil)
        try XCTUnwrap(button("Hide Selected (30)", in: panel)).performClick(nil)
        XCTAssertEqual(document.project.censors.count, 30)
        try await settle()
        XCTAssertTrue(texts(panel).contains("Found: 31. Hidden: 30."), "\(texts(panel))")
        XCTAssertEqual(try heading("Emails").isEnabled, false)
        XCTAssertNotNil(button("Remove These Covers", in: panel))
        rows = all(VideoFindingRow.self, in: panel)
        XCTAssertEqual(rows.count, 31, "they stay in the list")
        XCTAssertEqual(rows.filter { all(VideoChoiceBox.self, in: $0).isEmpty }.count, 30, "without a checkbox")
        // Undo gives it back.
        document.undo()
        try await settle()
        XCTAssertTrue(texts(panel).contains("Found: 31. Nothing is hidden yet. Choose what to hide."))
        XCTAssertNil(button("Remove These Covers", in: panel))
        XCTAssertEqual(try heading("Emails").state, .on)
        document.redo()
        try heading("Credit Cards").performClick(nil)
        try XCTUnwrap(button("Hide Selected (1)", in: panel)).performClick(nil)
        try await settle()
        XCTAssertTrue(texts(panel).contains("Everything that was found is hidden."))
        XCTAssertNil(button("Hide Selected", in: panel))

        // One of the covers knows the others.
        document.select(.censor(document.project.censors[3].id))
        try XCTUnwrap(button("Remove All 30 Covers of This Search", in: panel)).performClick(nil)
        XCTAssertEqual(document.project.censors.map(\.finding), ["credit_card"])
        XCTAssertNil(document.selection)
        try XCTUnwrap(button("Clear List", in: panel)).performClick(nil)
        try await settle()
        XCTAssertEqual(all(VideoFindingRow.self, in: panel).count, 0)
        XCTAssertNotNil(button("Find Private Information", in: panel))
        XCTAssertEqual(document.project.censors.count, 1, "what is hidden stays hidden")
    }

    func testThePanelSaysWhatItDoesNotKnow() async throws {
        let document = try await document([]), search = document.privacySearch, panel = show(document)
        let clean = "No private information was found."
        try await self.search(document)
        XCTAssertTrue(texts(panel).contains(clean), "\(texts(panel))")

        let rough = Self.reader([])
        rough.answer = { .success(OCRReading(lines: $1.lines, isAccurate: false)) }
        search.readText = { rough.read($0, $1, $2) }
        try await self.search(document)
        XCTAssertFalse(texts(panel).contains(clean))
        XCTAssertTrue(texts(panel).contains { $0.hasPrefix("The text on screen couldn't be read from 0:00.00 to 0:03.00") }, "\(texts(panel))")
        XCTAssertTrue(texts(panel).contains { $0.hasPrefix("Text recognition doesn't work") })
        XCTAssertNotNil(button("Show Me", in: panel))
        XCTAssertNotNil(button("Search Again", in: panel))

        // Another panel is left alone.
        panel.show(section: .zoom)
        let title = panel.titleLabel.stringValue
        try await self.search(document)
        XCTAssertEqual(panel.titleLabel.stringValue, title)
        XCTAssertFalse(texts(panel).contains { $0.hasPrefix("The text on screen") })
    }

    private func settle() async throws { for _ in 0..<5 { try await Task.sleep(nanoseconds: 10_000_000) } }
}
