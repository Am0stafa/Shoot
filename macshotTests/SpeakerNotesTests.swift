import AppKit
import Carbon.HIToolbox
import XCTest

/// How the speaker notes scroll by themselves. The time comes from the tests.
final class SpeakerNotesScrollerTests: XCTestCase {
    private func playing(end: Double = 1_000) -> SpeakerNotesScroller {
        var scroller = SpeakerNotesScroller()
        scroller.pointsPerSecond = 30
        scroller.setEnd(end)
        scroller.play()
        return scroller
    }

    private func run(_ scroller: inout SpeakerNotesScroller, from start: TimeInterval, for seconds: TimeInterval, fps: Double = 60) {
        for frame in 0...Int((seconds * fps).rounded()) { scroller.advance(to: start + Double(frame) / fps) }
    }

    func testTheSpeedIsTheSameAtAnyFrameRate() {
        for fps in [24.0, 60, 120] {
            var scroller = playing()
            run(&scroller, from: 100, for: 10, fps: fps)
            XCTAssertEqual(scroller.position, 300, accuracy: 0.001)
        }
    }

    /// The Mac slept, or macshot was busy: nobody read on in the meantime.
    func testAGapBetweenTwoFramesSkipsNoText() {
        var scroller = playing()
        scroller.advance(to: 100)
        scroller.advance(to: 160)
        XCTAssertEqual(scroller.position, 30 * SpeakerNotesScroller.longestStep, accuracy: 0.001)
    }

    func testThePointerOverTheTextHoldsIt() {
        var scroller = playing()
        run(&scroller, from: 100, for: 1)
        scroller.hold(true)
        XCTAssertFalse(scroller.needsFrames, "nothing has to run")
        run(&scroller, from: 101, for: 5)
        XCTAssertEqual(scroller.position, 30, accuracy: 0.001)

        scroller.hold(false)
        XCTAssertTrue(scroller.needsFrames, "it goes on by itself")
        run(&scroller, from: 106, for: 1)
        XCTAssertEqual(scroller.position, 60, accuracy: 0.001)
    }

    func testTextThePresenterScrolledRestsAndGoesOnFromThere() {
        var scroller = playing()
        run(&scroller, from: 100, for: 1)
        scroller.wasMoved(to: 400, at: 101)
        run(&scroller, from: 101, for: SpeakerNotesScroller.rest)
        XCTAssertEqual(scroller.position, 400, accuracy: 0.001)
        run(&scroller, from: 101 + SpeakerNotesScroller.rest, for: 1)
        XCTAssertEqual(scroller.position, 430, accuracy: 0.001)
    }

    func testItStopsAtTheEndAndStartsOverFromThere() {
        var scroller = playing(end: 15)
        run(&scroller, from: 100, for: 2)
        XCTAssertEqual(scroller.position, 15)
        XCTAssertFalse(scroller.isPlaying)

        // Whoever scrolled there by hand can be a fraction short of it.
        scroller.wasMoved(to: 14.6, at: 102)
        scroller.play()
        run(&scroller, from: 110, for: 0.1)
        XCTAssertEqual(scroller.position, 3, accuracy: 0.001)
    }

    func testATextThatFitsHasNothingToScroll() {
        var scroller = SpeakerNotesScroller()
        scroller.setEnd(-40)
        scroller.play()
        XCTAssertFalse(scroller.isPlaying)
        XCTAssertFalse(scroller.canPlay)
    }

    func testItStaysWithinATextThatGotShorter() {
        var scroller = playing()
        scroller.wasMoved(to: 900, at: 100)
        scroller.setEnd(250)
        XCTAssertEqual(scroller.position, 250)
    }
}

/// What the notes keep between launches, and where they open.
final class SpeakerNotesSettingsTests: XCTestCase {
    private func withStore(_ body: (UserDefaults) throws -> Void) throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "speaker-notes")
        defer { ScratchDefaults.discard(name) }
        try body(defaults)
    }

    func testWhatIsStoredStaysWithinWhatTheWindowCanShow() throws {
        try withStore { defaults in
            let usual = SpeakerNotesSettings()
            XCTAssertEqual(.stored(in: defaults), usual)

            let keys = [SpeakerNotesSettings.fontSizeKey, SpeakerNotesSettings.speedKey, SpeakerNotesSettings.opacityKey]
            for (value, expected) in [("big", usual), (Double.nan, usual), (-5, SpeakerNotesSettings(fontSize: 12, speed: 5, opacity: 0.5)),
                                      (9_999, SpeakerNotesSettings(fontSize: 72, speed: 60, opacity: 1))] as [(Any, SpeakerNotesSettings)] {
                for key in keys { defaults.set(value, forKey: key) }
                XCTAssertEqual(.stored(in: defaults), expected, "\(value)")
            }
        }
    }

    func testTheTextSizeGoesUpAndDownToTheEndsOfTheList() {
        var sizes: [Double] = []
        var settings = SpeakerNotesSettings(fontSize: 12)
        XCTAssertNil(settings.smallerFontSize)
        while let larger = settings.largerFontSize {
            sizes.append(larger)
            settings.fontSize = larger
        }
        XCTAssertEqual(sizes, Array(SpeakerNotesSettings.fontSizes.dropFirst()))
        // A size that isn't in the list, set by hand.
        settings.fontSize = 25
        XCTAssertEqual(settings.smallerFontSize, 24)
        XCTAssertEqual(settings.largerFontSize, 28)
    }

    /// The text is private, and the place belongs to these displays.
    func testOnlyTheLookIsPartOfExportedSettings() {
        for key in [SpeakerNotesSettings.fontSizeKey, SpeakerNotesSettings.speedKey, SpeakerNotesSettings.opacityKey] {
            XCTAssertTrue(SettingsPortability.isPortable(key), key)
        }
        for key in [SpeakerNotesStore.textKey, SpeakerNotesStore.frameKey] {
            XCTAssertFalse(SettingsPortability.isPortable(key), key)
        }
    }

    func testAPlaceThatMakesNoSenseIsIgnored() throws {
        try withStore { defaults in
            let frame = CGRect(x: -300, y: 40.5, width: 480, height: 240)
            SpeakerNotesStore.store(frame: frame, in: defaults)
            XCTAssertEqual(SpeakerNotesStore.frame(in: defaults), frame)
            for value in ["somewhere", "{{0, 0}, {0, 240}}", "{{nan, 0}, {480, 240}}", 7] as [Any] {
                defaults.set(value, forKey: SpeakerNotesStore.frameKey)
                XCTAssertNil(SpeakerNotesStore.frame(in: defaults), "\(value)")
            }
        }
    }

    // MARK: - Place

    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    /// Without the menu bar and the Dock.
    private let free = CGRect(x: 0, y: 80, width: 1512, height: 864)

    private func place(_ last: CGRect?) -> CGRect {
        SpeakerNotesPlacement.frame(last: last, displays: [display], current: free)
    }

    func testTheyFirstOpenAtTheTopInTheMiddle() {
        XCTAssertEqual(place(nil), CGRect(x: 516, y: 704, width: 480, height: 240))
    }

    func testTheyComeBackToWhereTheyWere() {
        for last in [CGRect(x: 100, y: 200, width: 700, height: 300),
                     CGRect(x: 100, y: 742, width: 480, height: 240),   // over the menu bar
                     CGRect(x: -380, y: 100, width: 480, height: 240),  // a part of the title is enough
                     CGRect(x: 100, y: -200, width: 480, height: 240)] {
            XCTAssertEqual(place(last), last)
        }
    }

    func testTheyMoveWhenTheirTitleIsOutOfReach() {
        for last in [CGRect(x: 1_800, y: 200, width: 700, height: 300),  // on a display that is gone
                     CGRect(x: 100, y: 800, width: 480, height: 240),    // the title is above the top
                     CGRect(x: -440, y: 100, width: 480, height: 240),
                     CGRect(x: 100, y: -230, width: 480, height: 240)] {
            let frame = place(last)
            XCTAssertEqual(frame.size, last.size)
            XCTAssertTrue(free.contains(frame), "\(frame)")
        }
    }

    func testDraggingTheCornerLeavesTheTitleWhereItIs() {
        let start = CGRect(x: 100, y: 300, width: 480, height: 240)
        XCTAssertEqual(SpeakerNotesPlacement.frame(start, withCornerMovedBy: CGVector(dx: 60, dy: -50)),
                       CGRect(x: 100, y: 250, width: 540, height: 290))
        let smallest = SpeakerNotesPlacement.frame(start, withCornerMovedBy: CGVector(dx: -900, dy: 900))
        XCTAssertEqual(smallest, CGRect(x: 100, y: 540 - SpeakerNotesPlacement.smallestSize.height,
                                        width: SpeakerNotesPlacement.smallestSize.width, height: SpeakerNotesPlacement.smallestSize.height))
    }

    func testTheyFitOnASmallerDisplay() {
        XCTAssertEqual(place(CGRect(x: 2_000, y: 0, width: 3_000, height: 2_000)), free)
    }
}

/// The window of the notes. It gets its events from the tests and is never on
/// screen, so it can't take the keyboard from anyone.
@MainActor
final class SpeakerNotesPanelTests: XCTestCase {
    private func makePanel(_ text: String = "") throws -> SpeakerNotesPanel {
        _ = NSApplication.shared
        let panel = SpeakerNotesPanel(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        panel.textView.string = text
        panel.textView.setLook(fontSize: 24, color: .white, caret: .white)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.textView.fitHeight()
        return panel
    }

    private func press(_ point: NSPoint, in panel: SpeakerNotesPanel) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // A view that tracks the mouse waits for this one.
        NSApp.postEvent(try event(.leftMouseUp), atStart: false)
        panel.sendEvent(try event(.leftMouseDown))
        while NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) != nil {}
    }

    private func middle(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    // MARK: - Keyboard

    func testOnlyAClickIntoTheTextTakesTheKeyboard() throws {
        let panel = try makePanel()
        XCTAssertFalse(panel.canBecomeKey)
        for point in [NSPoint(x: 150, y: 225), middle(of: panel.playButton), middle(of: panel.speedSlider)] {
            try press(point, in: panel)
            XCTAssertFalse(panel.canBecomeKey, "\(point)")
        }
        try press(NSPoint(x: 240, y: 40), in: panel)
        XCTAssertTrue(panel.canBecomeKey, "below a short text is still in it")
        panel.becomeKey()
        panel.resignKey()
        XCTAssertFalse(panel.canBecomeKey, "the next time takes another click")
    }

    /// A take must not tell what was typed into the notes. It hears of a key
    /// later than the notes do, so of Esc after they gave the keyboard back.
    func testTheNotesKnowWhichKeysWereTheirs() throws {
        let panel = try makePanel()
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        XCTAssertFalse(panel.hadKeyboard(at: now()))
        panel.becomeKey()
        XCTAssertTrue(panel.hadKeyboard(at: now()))
        let escape = now()
        panel.resignKey()
        XCTAssertTrue(panel.hadKeyboard(at: escape))
        XCTAssertFalse(panel.hadKeyboard(at: now() + 0.001))
    }

    func testEscIsForTheInputMethodWhileItComposes() throws {
        let panel = try makePanel()
        var escapes = 0
        panel.textView.onEscape = { escapes += 1 }
        let escape = TestKeyEvent.keyDown(characters: "\u{1b}", keyCode: TestKeyEvent.Code.escape)
        panel.textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        panel.textView.keyDown(with: escape)
        XCTAssertEqual(escapes, 0)
        panel.textView.unmarkText()
        panel.textView.keyDown(with: escape)
        XCTAssertEqual(escapes, 1)
    }

    /// Another app is active, so macshot has no menu bar to handle these.
    func testCommandsWorkWithoutAMenuBar() throws {
        let panel = try makePanel("one")
        XCTAssertTrue(panel.makeFirstResponder(panel.textView))
        func command(_ character: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
            panel.performKeyEquivalent(with: TestKeyEvent.keyDown(characters: character, keyCode: keyCode, modifiers: modifiers))
        }
        XCTAssertTrue(command("a", TestKeyEvent.Code.a))
        XCTAssertEqual(panel.textView.selectedRange(), NSRange(location: 0, length: 3))
        panel.textView.insertText("two", replacementRange: panel.textView.selectedRange())
        XCTAssertTrue(command("z", TestKeyEvent.Code.z))
        XCTAssertEqual(panel.textView.string, "one")
        XCTAssertTrue(command("z", TestKeyEvent.Code.z, [.command, .shift]))
        XCTAssertEqual(panel.textView.string, "two")

        var closed = 0
        panel.onClose = { closed += 1 }
        XCTAssertTrue(command("w", TestKeyEvent.Code.w))
        XCTAssertTrue(command("q", UInt16(kVK_ANSI_Q)), "it would quit macshot in the middle of a take")
        XCTAssertEqual(closed, 2)
    }

    // MARK: - Text

    func testPastedTextLosesItsFormatting() throws {
        let panel = try makePanel("Hello. ")
        let text = panel.textView
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([NSAttributedString(string: "Big news", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.red])])
        text.setSelectedRange(NSRange(location: 7, length: 0))
        XCTAssertTrue(text.readSelection(from: board))
        XCTAssertEqual(text.string, "Hello. Big news")

        let storage = try XCTUnwrap(text.textStorage)
        let whole = NSRange(location: 0, length: storage.length)
        var range = NSRange()
        let attributes = storage.attributes(at: 0, longestEffectiveRange: &range, in: whole)
        XCTAssertEqual(range, whole, "all of it looks the same")
        XCTAssertEqual(attributes[.font] as? NSFont, .systemFont(ofSize: 24))
        XCTAssertEqual(attributes[.foregroundColor] as? NSColor, .white)
    }

    func testATextThatWouldGetTooLongIsRefused() throws {
        let panel = try makePanel(String(repeating: "word ", count: SpeakerNotesStore.longestText / 5))
        let text = panel.textView
        var refusals = 0
        text.onTooLong = { refusals += 1 }
        let whole = text.string
        text.insertText("more", replacementRange: NSRange(location: 5, length: 0))
        XCTAssertEqual(refusals, 1)
        XCTAssertEqual(text.string, whole)
        text.insertText("more", replacementRange: NSRange(location: 5, length: 4))
        text.insertText("", replacementRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(refusals, 1, "what fits is still possible")
        XCTAssertTrue(text.string.hasPrefix("more word "))
    }

    /// The presenter must not lose the place.
    func testTheLineAtTheTopStaysWhenTheTextOrTheWindowChangesItsSize() throws {
        let panel = try makePanel((1...200).map { "Paragraph \($0) is about something that takes more than one line in a window as narrow as this one." }.joined(separator: "\n"))
        let text = panel.textView, clip = panel.scrollView.contentView
        let layout = try XCTUnwrap(text.layoutManager), container = try XCTUnwrap(text.textContainer)
        func top() -> String {
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: clip.bounds.minY - text.textContainerOrigin.y), in: container)
            let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: layout.characterIndexForGlyph(at: glyph), length: 0))
            return (text.string as NSString).substring(with: paragraph).components(separatedBy: " is").first ?? ""
        }
        let start = layout.boundingRect(forGlyphRange: (text.string as NSString).range(of: "Paragraph 120"), in: container)
        clip.scroll(to: NSPoint(x: 0, y: start.minY + text.textContainerOrigin.y))
        XCTAssertEqual(top(), "Paragraph 120")

        text.keepingPlace { text.setLook(fontSize: 42, color: .white, caret: .white) }
        XCTAssertEqual(top(), "Paragraph 120")
        panel.setContentSize(NSSize(width: 900, height: 200))
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(top(), "Paragraph 120")
        XCTAssertEqual(text.frame.width, clip.bounds.width)
    }

    // MARK: - Out of recordings

    /// macOS would draw all of these in windows of their own, which a
    /// recording shows.
    func testNothingOverTheTextOpensAnotherWindow() throws {
        let panel = try makePanel("one")
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 240, y: 40), modifierFlags: [], timestamp: 0,
                                                     windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertNil(panel.textView.menu(for: click))
        // A force click looks a word up.
        let pressures = panel.textView.gestureRecognizers.map(\.pressureConfiguration) + [panel.textView.pressureConfiguration].compactMap { $0 }
        XCTAssertTrue(!pressures.isEmpty && pressures.allSatisfy { $0.pressureBehavior == .primaryClick })
        var views = [try XCTUnwrap(panel.contentView)]
        while let view = views.popLast() {
            XCTAssertNil(view.toolTip)
            views += view.subviews
        }
    }

    func testTheTitleSaysWhatTheControlUnderThePointerDoes() throws {
        let panel = try makePanel("one")
        XCTAssertEqual(panel.titleText, L("Speaker Notes"))
        panel.showPlaying(false, canPlay: true)
        try setPointer(over: panel.playButton, true)
        XCTAssertEqual(panel.titleText, L("Start scrolling"))
        panel.showPlaying(true, canPlay: true)
        XCTAssertEqual(panel.titleText, L("Stop scrolling"))
        try setPointer(over: panel.playButton, false)
        XCTAssertEqual(panel.titleText, L("Speaker Notes"))
        panel.becomeKey()
        XCTAssertEqual(panel.titleText, L("Press Esc when done."))
        panel.say("Too much")
        XCTAssertEqual(panel.titleText, "Too much")
    }
}

/// Moves the pointer onto a view or off it, as its tracking area would say.
@MainActor
private func setPointer(over view: NSView, _ isOver: Bool) throws {
    let observer = try XCTUnwrap(view.trackingAreas.lazy.compactMap { $0.owner as? HoverObserver }.first)
    let event = try XCTUnwrap(NSEvent.enterExitEvent(with: isOver ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    if isOver { observer.mouseEntered(with: event) } else { observer.mouseExited(with: event) }
}

/// The notes from opening to closing.
@MainActor
final class SpeakerNotesControllerTests: XCTestCase {
    private final class Log { var entries: [String] = [] }
    private let log = Log()
    private var store: (defaults: UserDefaults, name: String)!

    override func setUpWithError() throws {
        store = try ScratchDefaults.make(prefix: "speaker-notes")
    }

    override func tearDown() {
        ScratchDefaults.discard(store.name)
    }

    /// Says when the window would go on screen or leave it.
    private func makeNotes(_ text: String = "") -> SpeakerNotesController {
        if !text.isEmpty { SpeakerNotesStore.store(text: text, in: store.defaults) }
        return SpeakerNotesController(defaults: store.defaults, show: { [log] _ in log.entries.append("shown") },
                                      hide: { [log] _ in log.entries.append("hidden") }, onChange: { [log] in log.entries.append("changed") })
    }

    private let longText = (1...300).map { "Line \($0)" }.joined(separator: "\n")

    private func visibleTop(of notes: SpeakerNotesController) throws -> CGFloat {
        try XCTUnwrap(notes.panel).scrollView.contentView.bounds.minY
    }

    func testTheTextAndThePlaceSurviveARelaunch() throws {
        let first = makeNotes()
        first.open()
        let panel = try XCTUnwrap(first.panel)
        let visible = try XCTUnwrap(NSScreen.preferred).visibleFrame
        let frame = NSRect(x: visible.minX + 20, y: visible.minY + 30, width: 500, height: 200)
        panel.setFrame(frame, display: false)
        panel.textView.insertText("Zoë 🎤\n\tfirst", replacementRange: NSRange(location: 0, length: 0))
        first.close()

        let second = makeNotes()
        second.open()
        XCTAssertEqual(second.panel?.textView.string, "Zoë 🎤\n\tfirst")
        XCTAssertEqual(second.panel?.frame, frame)
    }

    /// Quitting macshot doesn't close the notes.
    func testWhatWasTypedIsSavedAfterAPause() async throws {
        let notes = makeNotes()
        notes.open()
        try XCTUnwrap(notes.panel).textView.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
        for _ in 0..<50 where SpeakerNotesStore.text(in: store.defaults).isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(SpeakerNotesStore.text(in: store.defaults), "typed")
    }

    /// Closed by mistake, they come back as they were.
    func testTheyOpenAgainAsTheyWereClosed() throws {
        let notes = makeNotes(longText)
        notes.toggle()
        let panel = try XCTUnwrap(notes.panel)
        panel.textView.insertText("new ", replacementRange: NSRange(location: 0, length: 0))
        panel.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 700))
        let top = try visibleTop(of: notes)
        notes.toggle()
        XCTAssertFalse(notes.isOpen)
        notes.toggle()
        XCTAssertTrue(notes.panel === panel)
        XCTAssertEqual(try visibleTop(of: notes), top, accuracy: 1)
        panel.textView.undoManager?.undo()
        XCTAssertEqual(panel.textView.string, longText)
        XCTAssertEqual(log.entries, ["shown", "changed", "hidden", "changed", "shown", "changed"])
    }

    /// Nothing may run while the text can't move.
    func testTheClockRunsOnlyWhileTheTextMoves() throws {
        let notes = makeNotes(longText)
        notes.open()
        let panel = try XCTUnwrap(notes.panel), clock = try XCTUnwrap(notes.clock)
        XCTAssertFalse(clock.isRunning)
        panel.playButton.performClick(nil)
        XCTAssertTrue(clock.isRunning)

        try setPointer(over: panel.scrollView, true)
        XCTAssertFalse(clock.isRunning, "held")
        try setPointer(over: panel.scrollView, false)
        XCTAssertTrue(clock.isRunning)

        notes.setHidden(true)
        XCTAssertFalse(clock.isRunning, "macshot takes a screenshot")
        notes.setHidden(false)
        XCTAssertTrue(clock.isRunning)

        panel.playButton.performClick(nil)
        XCTAssertFalse(clock.isRunning)
        panel.playButton.performClick(nil)
        notes.close()
        XCTAssertFalse(clock.isRunning)
        notes.open()
        XCTAssertFalse(clock.isRunning, "they don't start by themselves")
    }

    func testAShortTextCannotBeStarted() throws {
        let notes = makeNotes("Short.")
        notes.open()
        let panel = try XCTUnwrap(notes.panel)
        XCTAssertFalse(panel.playButton.isEnabled)
        panel.textView.insertText(longText, replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(panel.playButton.isEnabled)
    }

    func testTheTextMovesOnWholePixelsUntilTheEnd() throws {
        let notes = makeNotes((1...12).map { "Line \($0)" }.joined(separator: "\n"))
        notes.open()
        let panel = try XCTUnwrap(notes.panel)
        let end = panel.textView.frame.height - panel.scrollView.contentView.bounds.height
        XCTAssertGreaterThan(end, 50)
        panel.playButton.performClick(nil)
        var positions: [CGFloat] = []
        for frame in 0..<6_000 where notes.scroller.isPlaying {
            notes.showFrame(at: 1_000_000 + Double(frame) / 60)
            positions.append(try visibleTop(of: notes))
        }
        XCTAssertFalse(notes.scroller.isPlaying)
        XCTAssertFalse(try XCTUnwrap(notes.clock).isRunning)
        XCTAssertEqual(try XCTUnwrap(positions.last), end, accuracy: 1)
        XCTAssertEqual(positions, positions.sorted(), "it never jumps back")
        let scale = panel.backingScaleFactor
        XCTAssertTrue(positions.allSatisfy { ($0 * scale).rounded() == $0 * scale })
        // 20 lines a minute: the seven lines or so past the first ones take about 20 seconds.
        XCTAssertEqual(Double(positions.count) / 60, Double(end) / notes.scroller.pointsPerSecond, accuracy: 0.1)
    }

    /// Scrolling by hand while the text moves: it rests, then goes on there.
    func testScrollingByHandComesFirst() throws {
        let notes = makeNotes(longText)
        notes.open()
        let panel = try XCTUnwrap(notes.panel)
        panel.playButton.performClick(nil)
        panel.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1_500))
        let now = CACurrentMediaTime()
        let rest = SpeakerNotesScroller.rest
        for frame in 0..<Int(rest * 60) { notes.showFrame(at: now + Double(frame) / 60) }
        XCTAssertEqual(try visibleTop(of: notes), 1_500)
        for frame in 0...60 { notes.showFrame(at: now + rest + Double(frame) / 60) }
        XCTAssertEqual(try visibleTop(of: notes), 1_500 + CGFloat(notes.scroller.pointsPerSecond), accuracy: 1)
    }

    func testTheControlsChangeAndKeepTheLook() throws {
        let notes = makeNotes(longText)
        notes.open()
        let panel = try XCTUnwrap(notes.panel)
        let speed = notes.scroller.pointsPerSecond
        panel.largerButton.performClick(nil)
        XCTAssertEqual(panel.textView.font?.pointSize, 28)
        XCTAssertGreaterThan(notes.scroller.pointsPerSecond, speed, "as many lines a minute as before")
        panel.speedSlider.doubleValue = 40
        panel.speedSlider.sendAction(panel.speedSlider.action, to: panel.speedSlider.target)
        panel.opacitySlider.doubleValue = 0.6
        panel.opacitySlider.sendAction(panel.opacitySlider.action, to: panel.opacitySlider.target)
        XCTAssertEqual(SpeakerNotesSettings.stored(in: store.defaults), SpeakerNotesSettings(fontSize: 28, speed: 40, opacity: 0.6))
    }

    /// Off screen while macshot takes a screenshot, whatever is done to them
    /// in the meantime.
    func testTheyWaitUntilAScreenshotIsTaken() {
        let notes = makeNotes()
        notes.setHidden(true)
        notes.open()
        XCTAssertEqual(log.entries, ["changed"], "opened, but not on screen yet")
        notes.setHidden(false)
        XCTAssertEqual(log.entries, ["changed", "shown"])

        log.entries = []
        notes.setHidden(true)
        notes.close()
        notes.setHidden(false)
        XCTAssertFalse(log.entries.contains("shown"), "closed ones don't come back")
    }
}
