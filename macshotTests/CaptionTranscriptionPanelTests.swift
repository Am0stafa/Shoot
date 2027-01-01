import AppKit
import XCTest

/// Making captions from the Captions panel, with a stand-in for the recognizer.
@MainActor
final class CaptionTranscriptionPanelTests: XCTestCase {
    private typealias Word = CaptionTimeline.Word
    private var directory: URL!
    private let speech = StubSpeech()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: CaptionTranscription.languageKey)
        UserDefaults.standard.removeObject(forKey: CaptionTranscription.audioKey)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func open(_ captions: [VideoCaptionSegment] = [], seconds: Double = 10, microphone: Bool = true,
                      system: Bool = false) async throws -> CaptionPanelFixture {
        let take = try await StudioAudioFixture.take(in: directory, seconds: seconds, fps: 10, microphone: microphone ? { _ in 0 } : nil,
                                                     system: system ? { _ in 0 } : nil)
        let document = try await StudioAudioFixture.document(for: take, in: directory)
        document.transcription = CaptionTranscription(document: document, speech: speech)
        let shown = try await CaptionPanelFixture.open(captions, of: document, in: directory, for: self)
        // It asks the system what it can do.
        if microphone { try await wait { document.transcription.support != nil } }
        try await settle(shown)
        return shown
    }

    /// Lets the panel catch up: it is built anew after what changed it is done.
    private func settle(_ shown: CaptionPanelFixture) async throws {
        try await Task.sleep(nanoseconds: 50_000_000)
        shown.window.layoutIfNeeded()
    }

    private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("waited too long")
    }

    private func languages(_ shown: CaptionPanelFixture) throws -> NSPopUpButton { try shown.row(InspectorPopupRow.self, L("Language")).popupButton }

    private func shows(_ text: String, in shown: CaptionPanelFixture) -> Bool { shown.find(NSTextField.self) { $0.stringValue == text } != nil }

    private func downloadNote(_ language: String) -> String {
        String(format: L("macOS first downloads the speech model for %@ from Apple."), CaptionTranscription.name(of: Locale(identifier: language)))
    }

    func testPickingALanguage() async throws {
        let known = ["it_IT", "ar_SA", "en_US"].map(Locale.init(identifier:))
        speech.languages = SpeechSupport(transcriber: .init(known: [known[0], known[2]], installed: [known[2]]), dictation: .init(known: known, installed: [known[1]]))
        let shown = try await open(), popup = try languages(shown)
        let names = known.map(CaptionTranscription.name(of:)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        XCTAssertEqual(Array(popup.itemTitles.dropFirst()), names)
        XCTAssertEqual(popup.indexOfSelectedItem, 0, "the Mac's own")

        func pick(_ language: String) async throws {
            let popup = try languages(shown)
            popup.selectItem(withTitle: CaptionTranscription.name(of: Locale(identifier: language)))
            popup.sendAction(popup.action, to: popup.target)
            try await settle(shown)
        }
        try await pick("it_IT")
        XCTAssertEqual(shown.document.transcription.language?.identifier, "it_IT")
        XCTAssertEqual(try languages(shown).titleOfSelectedItem, CaptionTranscription.name(of: Locale(identifier: "it_IT")))
        // Before anything is downloaded, the panel says so.
        XCTAssertTrue(shows(downloadNote("it_IT"), in: shown))
        XCTAssertEqual(speech.asked, [])
        try await pick("ar_SA")
        XCTAssertFalse(shows(downloadNote("it_IT"), in: shown))
        XCTAssertFalse(shows(downloadNote("ar_SA"), in: shown), "it is here already")

        // One that was picked on another Mac is still what the list says.
        shown.document.transcription.language = Locale(identifier: "tlh")
        try await settle(shown)
        XCTAssertEqual(try languages(shown).titleOfSelectedItem, CaptionTranscription.name(of: Locale(identifier: "tlh")))
        XCTAssertEqual(try languages(shown).numberOfItems, 5)
    }

    /// Only a recording that keeps the microphone and the Mac's sound apart asks
    /// whose words are wanted.
    func testPickingWhoseWordsGetCaptions() async throws {
        let single = try await open()
        XCTAssertNil(single.find(NSPopUpButton.self) { $0.accessibilityLabel() == L("Audio") })

        let shown = try await open(system: true)
        func popup() throws -> NSPopUpButton { try shown.row(InspectorPopupRow.self, L("Audio")).popupButton }
        XCTAssertEqual(try popup().itemTitles, [L("All"), L("Microphone"), L("System audio")])
        XCTAssertEqual(try popup().indexOfSelectedItem, 0)
        for (index, audio) in [(2, CaptionTranscription.Audio.system), (1, .microphone), (0, .all)] {
            let shownPopup = try popup()
            shownPopup.selectItem(at: index)
            shownPopup.sendAction(shownPopup.action, to: shownPopup.target)
            try await settle(shown)
            XCTAssertEqual(shown.document.transcription.audio, audio)
            XCTAssertEqual(try popup().indexOfSelectedItem, index)
        }
        // Also when it changes elsewhere.
        shown.document.transcription.audio = .system
        try await settle(shown)
        XCTAssertEqual(try popup().titleOfSelectedItem, L("System audio"))
    }

    func testWordsShowInTheListWhileTheyAreHeard() async throws {
        let old = CaptionPanelFixture.caption(0, 2, "The old one")
        let shown = try await open([old]), transcription = shown.document.transcription
        speech.say(Word.spoken("So here is the new one.", from: 1), in: shown.document.source.mediaURL.lastPathComponent)
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.share == 1 }
        try await settle(shown)

        let row = try XCTUnwrap(shown.find(CaptionProgressRow.self)), list = try XCTUnwrap(shown.find(CaptionListView.self))
        XCTAssertTrue(shows(L("Transcribing…"), in: shown))
        XCTAssertTrue(shows("100%", in: shown))
        XCTAssertGreaterThan(row.frame.width, 200)
        XCTAssertEqual(list.partial?.map(\.text), ["So here is the new one."])
        XCTAssertNil(shown.find(NSButton.self) { $0.title == L("Regenerate Captions") }, "one at a time")
        XCTAssertNil(shown.find(NSPopUpButton.self) { $0.accessibilityLabel() == L("Language") })
        XCTAssertEqual(shown.document.project.captions, [old], "nothing is decided yet")

        speech.isHeld = false
        _ = try await task.value
        try await settle(shown)
        XCTAssertNil(shown.find(CaptionProgressRow.self))
        XCTAssertNil(list.partial)
        XCTAssertNotNil(shown.find(NSButton.self) { $0.title == L("Regenerate Captions") })
        XCTAssertEqual(shown.document.project.captions.map(\.text), ["So here is the new one."])
    }

    /// The newest words are what one follows. 308 points is the panel of the
    /// smallest window.
    func testTheNewestCaptionIsInSight() async throws {
        for height in [308, 360, 640] {
            let shown = try await open(seconds: 40), transcription = shown.document.transcription
            shown.panel.frame.size.height = CGFloat(height)
            speech.say((0..<14).flatMap { Word.spoken("This is caption number \($0).", from: Double($0) * 2.5) },
                       in: shown.document.source.mediaURL.lastPathComponent)
            speech.isHeld = true
            let task = Task { try await transcription.generate() }
            try await wait { transcription.progress?.share == 1 }
            try await settle(shown)
            let table = shown.table, newest = table.rect(ofRow: table.numberOfRows - 1)
            XCTAssertEqual(table.numberOfRows, 14)
            XCTAssertTrue(table.visibleRect.contains(newest), "\(newest) isn't in \(table.visibleRect) of a panel of \(height)")
            speech.isHeld = false
            _ = try await task.value
            try await settle(shown)
            let tall = shown.list.frame.height
            shown.list.refresh()
            shown.window.layoutIfNeeded()
            XCTAssertEqual(shown.list.frame.height, tall, "it was too short in a panel of \(height)")
        }
    }

    func testFirstCaptionsBringTheListAndTheStyles() async throws {
        let shown = try await open(), transcription = shown.document.transcription
        speech.say(Word.spoken("Hello there.", from: 1), in: shown.document.source.mediaURL.lastPathComponent)
        XCTAssertNil(shown.find(CaptionListView.self))
        XCTAssertNotNil(shown.find(NSButton.self) { $0.title == L("Generate Captions") })
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.share == 1 }
        try await settle(shown)
        XCTAssertNotNil(shown.find(CaptionListView.self))
        XCTAssertEqual(shown.all(CaptionStyleTile.self).count, 0)
        speech.isHeld = false
        _ = try await task.value
        try await settle(shown)
        XCTAssertEqual(shown.all(CaptionStyleTile.self).count, 4)
    }

    func testCancelledRunLeavesThePanelAsItWas() async throws {
        let shown = try await open(), transcription = shown.document.transcription
        speech.say(Word.spoken("Never mind.", from: 1), in: shown.document.source.mediaURL.lastPathComponent)
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.captions.isEmpty == false }
        try await settle(shown)
        XCTAssertNotNil(shown.find(CaptionListView.self))
        task.cancel()
        _ = try? await task.value
        try await settle(shown)
        XCTAssertNil(shown.find(CaptionProgressRow.self))
        XCTAssertNil(shown.find(CaptionListView.self))
        XCTAssertNotNil(shown.find(NSButton.self) { $0.title == L("Generate Captions") })
    }

    /// Without its field, the next letters would be shortcuts: C cuts the video.
    func testTypingGoesOnWhenThePanelHasNews() async throws {
        let shown = try await open([CaptionPanelFixture.caption(0, 2, "Hello there")]), transcription = shown.document.transcription
        let editor = try shown.type(in: 0)
        editor.insertText("Goodbye", replacementRange: NSRange(location: 0, length: 5))
        // The languages are known only now.
        speech.languages.transcriber.known.append(Locale(identifier: "it_IT"))
        await transcription.findSupport()
        try await settle(shown)
        XCTAssertTrue(shown.editor === editor)
        editor.insertText(" from", replacementRange: NSRange(location: 7, length: 0))
        XCTAssertEqual(shown.texts, ["Goodbye from there"])
        XCTAssertEqual(try languages(shown).numberOfItems, 2)

        shown.panel.endTyping()
        try await settle(shown)
        XCTAssertEqual(try languages(shown).numberOfItems, 3, "the panel shows it now")
        XCTAssertEqual(shown.texts, ["Goodbye from there"])
    }

    /// What is typed when a run starts would be replaced a moment later.
    func testCaptionsCantBeEditedDuringARun() async throws {
        let shown = try await open([CaptionPanelFixture.caption(0, 2, "Hello there")]), transcription = shown.document.transcription
        let editor = try shown.type(in: 0)
        editor.insertText("Goodbye", replacementRange: NSRange(location: 0, length: 5))
        speech.isHeld = true
        // Nothing is said, so the old ones stay to the end.
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.share == 1 }
        try await settle(shown)
        XCTAssertNil(shown.editor)
        XCTAssertEqual(shown.texts, ["Goodbye there"], "what was typed stays")
        XCTAssertNotNil(shown.find(CaptionProgressRow.self), "at once, not when typing ends")
        XCTAssertEqual(shown.list.partial?.map(\.text), ["Goodbye there"])
        shown.pressReturn(on: 0)
        XCTAssertNil(shown.editor)

        speech.isHeld = false
        let count = try await task.value
        try await settle(shown)
        XCTAssertEqual(count, 0)
        XCTAssertNil(shown.list.partial)
        _ = try shown.type(in: 0)
    }

    func testRunThatEndsLeavesAnotherFieldAlone() async throws {
        let shown = try await open(), transcription = shown.document.transcription
        speech.say(Word.spoken("Hello there.", from: 1), in: shown.document.source.mediaURL.lastPathComponent)
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.share == 1 }
        let card = InsertFixture.card(.gray, title: "Title", at: 0.5, for: 1)
        shown.document.edit([.segments, .timing, .render]) { $0.inserts = [card] }
        shown.document.select(.insert(card.id))
        shown.panel.editCardTitle()
        let editor = try XCTUnwrap(shown.editor)
        speech.isHeld = false
        _ = try await task.value
        try await settle(shown)
        XCTAssertTrue(shown.editor === editor && editor.window != nil)
        XCTAssertEqual(shown.document.project.captions.map(\.text), ["Hello there."])
    }

    func testProgressRow() throws {
        var cancelled = 0
        let row = CaptionProgressRow { cancelled += 1 }
        func texts() -> [String] {
            func look(in view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(look) }
            return look(in: row).filter { !$0.isEmpty }
        }
        row.show(.init(stage: .downloading))
        XCTAssertEqual(texts(), [L("Downloading the speech model…")], "nobody knows how far it is")
        row.show(.init(stage: .downloading, done: 0.429))
        XCTAssertEqual(texts(), [L("Downloading the speech model…"), "42%"])
        row.show(.init(stage: .listening, done: 0.999))
        XCTAssertEqual(texts(), [L("Transcribing…"), "99%"], "it isn't done")
        func button(in view: NSView) -> NSButton? { view as? NSButton ?? view.subviews.lazy.compactMap(button).first }
        try XCTUnwrap(button(in: row)).performClick(nil)
        XCTAssertEqual(cancelled, 1)
    }

    func testRecordingWithoutSoundIsCaptionedByItsVoiceover() async throws {
        let shown = try await open(microphone: false), document = shown.document
        XCTAssertTrue(shows(L("This recording has no audio to transcribe."), in: shown))
        XCTAssertNil(shown.find(NSButton.self) { $0.title == L("Generate Captions") })
        let name = try StudioAudioFixture.write({ _ in 0 }, seconds: 2, as: "wav", to: document)
        document.edit([.render, .timing]) {
            $0.audioClips = [VideoAudioClip(kind: .voiceover, fileName: name, displayName: "Voice-over", startTime: 1, duration: 2, mediaStart: 0, mediaDuration: 2)]
        }
        shown.panel.rebuild()
        try await settle(shown)
        XCTAssertNotNil(shown.find(NSButton.self) { $0.title == L("Generate Captions") })
        XCTAssertFalse(shows(L("This recording has no audio to transcribe."), in: shown))
    }
}
