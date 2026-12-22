import Cocoa
import XCTest

/// Join lines in the text recognition window, in the copied text and in
/// Settings, which share one choice.
@MainActor
final class RecognizedTextTests: XCTestCase {

    private static let paragraph = [
        "Nothing is saved until you press a key or",
        "choose a button in the toolbar, and you can",
        "still move the edges of the selection.",
    ]
    /// A paragraph of three lines, a gap, and a paragraph of one.
    private static let lines = [(paragraph[0], 200, 410), (paragraph[1], 160, 430), (paragraph[2], 120, 380), ("Best, Anna", 40, 100)]
        .map { OCRTextLine(text: $0.0, frame: CGRect(x: 30, y: $0.1, width: $0.2, height: 28)) }
    private static let onItsOwnLines = (paragraph + ["Best, Anna"]).joined(separator: "\n")
    private static let joined = paragraph.joined(separator: " ") + "\nBest, Anna"

    // MARK: - Editing

    func testSwitchingThereAndBack() {
        var text = RecognizedText(lines: Self.lines, joinsLines: false)
        XCTAssertEqual(text.text, Self.onItsOwnLines)
        text.joinsLines = true
        XCTAssertEqual(text.text, Self.joined)
        XCTAssertEqual(text, RecognizedText(lines: Self.lines, joinsLines: true))
        text.joinsLines = false
        XCTAssertEqual(text.text, Self.onItsOwnLines)
    }

    func testSwitchingKeepsWhatTheUserChanged() {
        var text = RecognizedText(lines: Self.lines, joinsLines: false)
        // A corrected line is still a part of its paragraph; an added one isn't.
        text.text = "My notes\n" + Self.onItsOwnLines.replacingOccurrences(of: "toolbar", with: "tool bar") + "\n"
        text.joinsLines = true
        let corrected = "My notes\n" + Self.joined.replacingOccurrences(of: "toolbar", with: "tool bar") + "\n"
        XCTAssertEqual(text.text, corrected)

        // Below a paragraph that wasn't touched, a changed one stays on one line.
        text.text = corrected.replacingOccurrences(of: "Best, Anna", with: "Best wishes, Anna")
        text.joinsLines = false
        XCTAssertEqual(text.text, "My notes\n" + Self.onItsOwnLines.replacingOccurrences(of: "toolbar", with: "tool bar")
            .replacingOccurrences(of: "Best, Anna", with: "Best wishes, Anna") + "\n")

        text.joinsLines = true
        text.text = text.text.replacingOccurrences(of: "Nothing", with: "Nothing at all")
        text.joinsLines = false
        XCTAssertEqual(text.text.components(separatedBy: "\n").count, 4, "the changed paragraph stays on one line")
        XCTAssertTrue(text.text.contains("Nothing at all is saved until you press a key or choose"))

        text.text = ""
        text.joinsLines = true
        XCTAssertEqual(text.text, "")
    }

    func testTheDictionaryTellsHyphensApart() throws {
        let isMissing = NSSpellChecker.shared.checkSpelling(of: "wellknown", startingAt: 0, language: "en", wrap: false,
                                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        try XCTSkipIf(isMissing, "no dictionary in this environment")
        let lines = [("This is one of the more well-", 400), ("known ways to restore a lost connec-", 420), ("tion to the server", 200)]
        let text = RecognizedText(lines: lines.enumerated().map { index, line in
            OCRTextLine(text: line.0, frame: CGRect(x: 0, y: 200 - 40 * index, width: line.1, height: 28))
        }, joinsLines: true)
        XCTAssertEqual(text.text, "This is one of the more well-known ways to restore a lost connection to the server")
    }

    // MARK: - The copied text

    func testTheCopiedTextFollowsTheChoice() {
        let result = OCRScanResult(lines: Self.lines, qrCodes: [])
        withDefaults(["ocrJoinLines": nil]) { XCTAssertEqual(result.copyText, Self.onItsOwnLines, "off until it is turned on") }
        withDefaults(["ocrJoinLines": true]) { XCTAssertEqual(result.copyText, Self.joined) }
    }

    // MARK: - The window

    private func window(joinsLines: Bool, lines: [OCRTextLine] = RecognizedTextTests.lines) throws -> (OCRResultController, NSButton, NSTextView) {
        _ = NSApplication.shared
        UserDefaults.standard.set(joinsLines, forKey: "ocrJoinLines")
        let controller = OCRResultController(result: OCRScanResult(lines: lines, qrCodes: []), image: nil)
        guard let content = controller.window?.contentView else { throw XCTSkip("no screen in this environment") }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let all = views(content)
        return (controller, try XCTUnwrap(all.compactMap { $0 as? NSButton }.first { $0.title == L("Join lines") }),
                try XCTUnwrap(all.compactMap { $0 as? NSTextView }.first))
    }

    private func nextEvent() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }

    func testTheCheckboxSwitchesTheTextAndIsRemembered() throws {
        try withDefaults(["ocrJoinLines": nil]) {
            let (controller, checkbox, textView) = try window(joinsLines: false)
            defer { controller.close() }
            XCTAssertEqual(checkbox.state, .off)
            XCTAssertEqual(textView.string, Self.onItsOwnLines)
            textView.selectAll(nil)

            checkbox.performClick(nil)
            XCTAssertEqual(textView.string, Self.joined)
            XCTAssertEqual(textView.selectedRange().length, (Self.joined as NSString).length, "all of it is still selected")
            XCTAssertTrue(OCRScanResult.joinsLines)
            nextEvent()

            textView.undoManager?.undo()
            XCTAssertEqual(textView.string, Self.onItsOwnLines)
            XCTAssertEqual(checkbox.state, .off)
            XCTAssertFalse(OCRScanResult.joinsLines)
            textView.undoManager?.redo()
            XCTAssertEqual(textView.string, Self.joined)
            XCTAssertEqual(checkbox.state, .on)
            XCTAssertTrue(OCRScanResult.joinsLines)
        }
    }

    func testTheWindowOpensWithTheRememberedChoice() throws {
        try withDefaults(["ocrJoinLines": nil]) {
            let (controller, checkbox, textView) = try window(joinsLines: true)
            defer { controller.close() }
            XCTAssertEqual(checkbox.state, .on)
            XCTAssertEqual(textView.string, Self.joined)

            let (empty, disabled, message) = try window(joinsLines: true, lines: [])
            defer { empty.close() }
            XCTAssertFalse(disabled.isEnabled, "there are no lines to join")
            XCTAssertEqual(message.string, L("(No text detected in the selected area)"))
        }
    }

    /// The paragraphs are translated again, and one undo brings the old
    /// translation back together with its lines.
    func testSwitchingWhileATranslationIsShown() throws {
        try withDefaults(["ocrJoinLines": nil]) {
            let (controller, checkbox, textView) = try window(joinsLines: false)
            defer { controller.close() }
            controller.translateTexts = { texts, _, completion in completion(.success(texts.map { $0.uppercased() })) }
            let translate = try XCTUnwrap(checkbox.window?.contentView?.button(titled: L("Translate")))

            translate.performClick(nil)
            XCTAssertEqual(textView.string, Self.onItsOwnLines.uppercased())
            XCTAssertEqual(translate.title, L("Show Original"))
            nextEvent()
            checkbox.performClick(nil)
            XCTAssertEqual(textView.string, Self.joined.uppercased())
            nextEvent()
            translate.performClick(nil)
            XCTAssertEqual(textView.string, Self.joined, "the original is joined too")
            XCTAssertEqual(translate.title, L("Translate"))
            nextEvent()

            textView.undoManager?.undo()
            textView.undoManager?.undo()
            XCTAssertEqual(textView.string, Self.onItsOwnLines.uppercased())
            XCTAssertEqual(checkbox.state, .off)
            XCTAssertEqual(translate.title, L("Show Original"))
            translate.performClick(nil)
            XCTAssertEqual(textView.string, Self.onItsOwnLines)
        }
    }
}

private extension NSView {
    func button(titled title: String) -> NSButton? {
        if let button = self as? NSButton, button.title == title { return button }
        return subviews.lazy.compactMap { $0.button(titled: title) }.first
    }
}
