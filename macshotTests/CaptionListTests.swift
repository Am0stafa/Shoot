import AppKit
import XCTest

/// The captions as text in the Captions panel, and what working on them does to
/// the project.
@MainActor
final class CaptionListTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func caption(_ start: Double, _ end: Double, _ text: String) -> VideoCaptionSegment {
        CaptionPanelFixture.caption(start, end, text)
    }

    // MARK: Where to split, what to find

    func testWhereACaptionIsSplit() {
        let caption = caption(1, 5, "One two three four")
        func place(_ cursor: Int?, _ time: Double) -> Int? { caption.splitPlace(cursor: cursor, at: CaptionMoment(source: time)) }
        XCTAssertEqual(place(5, 1), 5, "at the cursor, even within a word")
        XCTAssertEqual(place(nil, 4.5), 14, "before the word being said")
        XCTAssertEqual(place(18, 4.5), 14, "a cursor at the end splits nothing off")
        XCTAssertEqual(place(0, 2.5), 4)
        XCTAssertEqual(place(nil, 1.2), 8, "in the middle during the first word")
        XCTAssertEqual(place(nil, 9), 8, "and from anywhere else")
        XCTAssertNil(self.caption(1, 2, "Word").splitPlace(cursor: nil, at: CaptionMoment(source: 1)))
        XCTAssertEqual(VideoCaptionSegment(startTime: 0, endTime: 4, text: "a b c d").splitPlace(cursor: nil, at: CaptionMoment(source: 9)), 4)
    }

    func testGoingThroughMatches() {
        var captions = [caption(0, 1, "Jon met Jon"), caption(1, 2, "nobody"), caption(2, 3, "jon left")]
        var finder = CaptionFinder()
        finder.update(query: "jon", captions: captions)
        XCTAssertEqual(finder.matches.map(\.row), [0, 0, 2])
        XCTAssertEqual(finder.current, 0)
        finder.step(-1)
        XCTAssertEqual(finder.match, .init(row: 2, range: NSRange(location: 0, length: 3)))
        finder.step(1)
        XCTAssertEqual(finder.current, 0)
        finder.move(toRow: 0, location: 1)
        XCTAssertEqual(finder.match?.range.location, 8)
        XCTAssertEqual(finder.ranges(inRow: 0).map(\.isCurrent), [false, true])
        // The caption it was in is gone: on to the next match.
        captions.remove(at: 0)
        finder.update(query: "jon", captions: captions)
        XCTAssertEqual(finder.match, .init(row: 1, range: NSRange(location: 0, length: 3)))
        finder.update(query: "  ", captions: captions)
        XCTAssertNil(finder.match)
        finder.step(1)
        XCTAssertNil(finder.match)
    }

    /// Before the cut 1 s of it is seen, and of the second one nothing.
    func testWhenACaptionIsSeen() throws {
        let project = VideoProject(sourceDuration: 20, look: VideoLook())
        project.trimStart = 1
        project.cuts = [VideoCutSegment(startTime: 4, endTime: 8)]
        let clock = VideoSoundClock(project: project), captions = CaptionClock(entries: clock.timeMap)
        func seen(_ start: Double, _ end: Double) -> ClosedRange<Double>? { captions.shown(caption(start, end, "a b"), within: clock.edit) }
        let first = try XCTUnwrap(seen(3, 6))
        XCTAssertEqual(first.lowerBound - clock.edit.lowerBound, 2, accuracy: 0.001)
        XCTAssertEqual(first.upperBound - clock.edit.lowerBound, 3, accuracy: 0.001)
        XCTAssertNil(seen(5, 7))
        XCTAssertNil(seen(0, 0.8), "before the trimmed start")
        XCTAssertEqual(try XCTUnwrap(captions.visibleTime(of: caption(3, 6, "a b"), within: clock.edit)), first.lowerBound + 0.13, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(captions.visibleTime(of: caption(3, 3.1, "a b"), within: clock.edit)), first.lowerBound + 0.05, accuracy: 0.001)
    }

    // MARK: In the panel

    private func open(_ captions: [VideoCaptionSegment]) async throws -> CaptionPanelFixture {
        try await CaptionPanelFixture.open(captions, in: directory, for: self)
    }

    func testPickingACaption() async throws {
        let shown = try await open([caption(0, 1, "First one"), caption(1, 2, "Second one"), caption(2, 3, "Third one")])
        let ids = shown.document.project.captions.map(\.id), list = shown.list
        XCTAssertEqual(shown.table.numberOfRows, 3)
        shown.select(1)
        XCTAssertEqual(shown.document.selection, .caption(ids[1]))
        XCTAssertNotNil(list.superview, "the panel stays")

        // Picked on the timeline, from another panel.
        shown.panel.show(section: .zoom)
        XCTAssertNil(list.superview)
        shown.document.select(.caption(ids[2]))
        XCTAssertEqual(shown.panel.section, .captions)
        XCTAssertTrue(shown.list === list && list.superview != nil)
        XCTAssertEqual(shown.table.selectedRow, 2)
        shown.document.select(nil)
        XCTAssertEqual(shown.table.selectedRow, -1)
        XCTAssertNotNil(list.superview)
    }

    func testTypingInACaption() async throws {
        let shown = try await open([caption(0, 1, "Hello world"), caption(1, 4, "Welcome to the shwo")])
        let editor = try shown.type(in: 1), list = shown.list
        XCTAssertEqual(editor.string, "Welcome to the shwo")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 19, length: 0))
        let times = shown.document.project.captions[1].words.map(\.start)
        // The last word is deleted before it is typed again.
        editor.insertText("", replacementRange: NSRange(location: 14, length: 5))
        XCTAssertEqual(shown.texts[1], "Welcome to the", "in the picture while it is typed")
        editor.insertText(" big show", replacementRange: editor.selectedRange())
        XCTAssertEqual(shown.texts[1], "Welcome to the big show")
        let words = shown.document.project.captions[1].words
        XCTAssertEqual(words.prefix(3).map(\.start), Array(times.prefix(3)))
        XCTAssertEqual(words[3].start, times[3], "the two new words share the time of the one they replace")
        XCTAssertTrue(shown.document.isInGesture)

        // Something else in the panel changes: typing goes on.
        shown.document.edit([.render]) { $0.look.captions.fontSize = 60 }
        XCTAssertTrue(shown.editor === editor && list.superview != nil)

        XCTAssertTrue(editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.insertNewline(_:))) ?? false)
        XCTAssertFalse(shown.document.isInGesture)
        XCTAssertTrue(shown.window.firstResponder === shown.table)
        XCTAssertEqual(shown.texts, ["Hello world", "Welcome to the big show"])
        shown.document.undo()
        XCTAssertEqual(shown.texts, ["Hello world", "Welcome to the shwo"], "one step")
        XCTAssertEqual(shown.document.project.captions[1].words.map(\.start), times)
    }

    func testEscapePutsTheTextBack() async throws {
        let shown = try await open([caption(0, 1, "Hello world")])
        let editor = try shown.type(in: 0), before = shown.document.project.captions
        editor.insertText("Goodbye", replacementRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(shown.texts, ["Goodbye world"])
        _ = editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(shown.document.project.captions, before)
        XCTAssertFalse(shown.document.isInGesture)
        XCTAssertNil(shown.editor)
    }

    func testACaptionWithoutTextGoes() async throws {
        let shown = try await open([caption(0, 1, "Hello"), caption(1, 2, "world")])
        let editor = try shown.type(in: 0)
        editor.insertText("", replacementRange: NSRange(location: 0, length: 5))
        XCTAssertEqual(shown.texts, ["", "world"], "still there while it is typed in")
        shown.panel.endTyping()
        XCTAssertEqual(shown.texts, ["world"])
        XCTAssertNil(shown.document.selection)
        shown.document.undo()
        XCTAssertEqual(shown.texts, ["Hello", "world"])
    }

    func testSplittingAtTheCursorAndJoining() async throws {
        let shown = try await open([caption(0, 4, "One two three four"), caption(4, 5, "five")])
        let editor = try shown.type(in: 0)
        editor.setSelectedRange(NSRange(location: 7, length: 0))
        try shown.button(L("Split caption")).performClick(nil)
        XCTAssertEqual(shown.texts, ["One two", "three four", "five"])
        XCTAssertEqual(shown.document.project.captions.map(\.startTime), [0, 2, 4])
        XCTAssertEqual(shown.table.selectedRow, 1, "the new one")
        try shown.button(L("Join with next caption")).performClick(nil)
        XCTAssertEqual(shown.texts, ["One two", "three four five"])
        XCTAssertEqual(shown.document.project.captions[1].endTime, 5)
        XCTAssertFalse(try shown.button(L("Join with next caption")).isEnabled, "nothing follows")
        shown.document.undo()
        shown.document.undo()
        XCTAssertEqual(shown.texts, ["One two three four", "five"])
    }

    func testDeleting() async throws {
        let shown = try await open([caption(0, 1, "a"), caption(1, 2, "b"), caption(2, 3, "c")])
        shown.select(1)
        let delete = try shown.button(L("Delete caption"))
        delete.performClick(nil)
        XCTAssertEqual(shown.texts, ["a", "c"])
        XCTAssertEqual(shown.document.selection, .caption(shown.document.project.captions[1].id), "ready for the next one")
        shown.table.keyDown(with: TestKeyEvent.keyDown(characters: "\u{7F}", keyCode: 51))
        XCTAssertEqual(shown.texts, ["a"])
        delete.performClick(nil)
        XCTAssertEqual(shown.texts, [])
        XCTAssertNil(shown.document.selection)
    }

    /// Two names are wrong all over a talk.
    func testFindAndReplace() async throws {
        let shown = try await open([caption(0, 2, "jon and Jon"), caption(2, 3, "nobody"), caption(3, 5, "Thanks, Jon.")])
        shown.find("jon")
        let replacement = try XCTUnwrap(shown.find(NSTextField.self) { $0.placeholderString == L("Replace with") })
        XCTAssertNil(shown.document.selection, "typing goes nowhere yet")
        replacement.stringValue = "John"
        let words = shown.document.project.captions.map { $0.words.map(\.start) }
        try shown.button(L("Replace")).performClick(nil)
        XCTAssertEqual(shown.texts, ["John and Jon", "nobody", "Thanks, Jon."])
        try shown.button(L("Next match")).performClick(nil)
        XCTAssertEqual(shown.table.selectedRow, 2)
        try shown.button(L("Replace all")).performClick(nil)
        XCTAssertEqual(shown.texts, ["John and John", "nobody", "Thanks, John."])
        XCTAssertEqual(shown.document.project.captions.map { $0.words.map(\.start) }, words, "said when they were")
        shown.document.undo()
        XCTAssertEqual(shown.texts, ["John and Jon", "nobody", "Thanks, Jon."], "all at once")
    }

    /// While speech is being recognized its words come in, and nothing can be
    /// done to them yet.
    func testWordsAsTheyComeIn() async throws {
        let shown = try await open([caption(0, 1, "old")])
        shown.select(0)
        shown.list.show(partial: [caption(0, 1, "Hello"), caption(1, 2, "every")])
        XCTAssertEqual(shown.table.numberOfRows, 2)
        XCTAssertFalse(try shown.button(L("Delete caption")).isEnabled)
        shown.table.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey))
        XCTAssertNil(shown.editor)
        shown.list.show(partial: [caption(0, 1, "Hello"), caption(1, 2, "everyone"), caption(2, 3, "and")])
        XCTAssertEqual(shown.table.numberOfRows, 3)
        XCTAssertEqual(shown.texts, ["old"], "the project has them once they are all there")
        shown.list.show(partial: nil)
        XCTAssertEqual(shown.table.numberOfRows, 1)
        XCTAssertEqual(shown.table.selectedRow, 0)
    }

    /// An hour of talking.
    func testAThousandCaptions() async throws {
        let shown = try await open((0..<1500).map { caption(Double($0) * 0.004, Double($0 + 1) * 0.004, "Caption \($0), about as long as most") })
        XCTAssertEqual(shown.table.numberOfRows, 1500)
        XCTAssertLessThan(shown.list.frame.height, 500)
        XCTAssertLessThan(shown.table.subviews.count, 60, "only what can be seen has views")
        shown.document.select(.caption(shown.document.project.captions[1400].id))
        XCTAssertGreaterThan(shown.table.visibleRect.minY, 10_000, "picked on the timeline it is shown")
        shown.document.edit([.render, .segments]) { $0.captions[1400].edit("Another") }
        let cell = try XCTUnwrap(shown.table.view(atColumn: 0, row: 1400, makeIfNecessary: false) as? NSTableCellView)
        XCTAssertEqual(cell.textField?.stringValue, "Another")
    }
}

extension CaptionPanelFixture {
    var list: CaptionListView { panel.captionList }
    var table: NSTableView { find(NSTableView.self)! }
    var search: NSSearchField { find(NSSearchField.self)! }
    var texts: [String] { document.project.captions.map(\.text) }
    var editor: NSTextView? { window.firstResponder as? NSTextView }

    func select(_ row: Int) { table.selectRowIndexes([row], byExtendingSelection: false) }

    /// Starts typing in a caption, as Return does.
    func type(in row: Int) throws -> NSTextView {
        pressReturn(on: row)
        return try XCTUnwrap(editor, "nothing to type in")
    }

    func pressReturn(on row: Int) {
        select(row)
        table.keyDown(with: TestKeyEvent.keyDown(characters: "\r", keyCode: TestKeyEvent.Code.returnKey))
    }

    func find(_ text: String) {
        search.stringValue = text
        search.sendAction(search.action, to: search.target)
    }
}
