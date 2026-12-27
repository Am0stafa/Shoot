import Cocoa
import XCTest

/// A new label starts like the one styled last: the next one in the same picture, in another
/// window, and after a restart (#408).
@MainActor
final class TextStyleMemoryTests: XCTestCase {

    private let settings: [String: Any?] = [
        "textFontSize": nil, "textFontFamily": nil, "textBold": nil, "textItalic": nil, "textUnderline": nil,
        "textStrikethrough": nil, "textAlignment": nil, "textBgEnabled": nil, "textBgColor": nil,
        "textOutlineEnabled": nil, "textOutlineColor": nil, "textGlyphStrokeEnabled": nil, "textGlyphStrokeColor": nil,
        "snapGuidesEnabled": false, "doubleClickToCopy": false, "lastUsedTool": nil,
        "lastUsedColor": nil, "lastUsedColorOpacity": nil,
    ]

    private func editor() -> EditorView {
        let view = EditorRotationTests.makeEditor(width: 400, height: 300)
        view.currentTool = .text
        return view
    }

    private func open(_ text: String, at point: NSPoint, in view: OverlayView) throws -> NSTextView {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
        let box = try XCTUnwrap(view.textEditView)
        box.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        return box
    }

    private func label(_ text: String, at point: NSPoint, in view: OverlayView) throws -> Annotation {
        _ = try open(text, at: point, in: view)
        return try XCTUnwrap(view.commitTextFieldIfNeeded())
    }

    private func row(_ view: OverlayView) throws -> ToolOptionsRowView {
        try XCTUnwrap(view.subviews.compactMap { $0 as? ToolOptionsRowView }.first)
    }

    private enum Letter: Int, CaseIterable { case bold = 980, italic, underline, strikethrough }

    private func toggle(_ letter: Letter, in view: OverlayView) throws {
        let button = try XCTUnwrap(try row(view).viewWithTag(letter.rawValue) as? NSButton, "\(letter)")
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
    }

    private func press(_ title: String, in view: OverlayView) throws {
        let button = try XCTUnwrap(try row(view).subviews.compactMap { $0 as? NSButton }.first { $0.title == title }, title)
        button.state = button.state == .on ? .off : .on
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
    }

    private func align(_ alignment: NSTextAlignment, in view: OverlayView) throws {
        let button = try XCTUnwrap(try row(view).subviews.compactMap { $0 as? NSButton }
            .first { $0.action == Selector(("alignmentChanged:")) && $0.tag == alignment.rawValue })
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
    }

    private func style(_ label: Annotation) -> [String] {
        let letters = [(label.isBold, "bold"), (label.isItalic, "italic"), (label.isUnderline, "underline"),
                       (label.isStrikethrough, "strikethrough")].filter(\.0).map(\.1)
        let boxes = [(label.textBgColor, "fill"), (label.textOutlineColor, "outline"), (label.textGlyphStrokeColor, "stroke")]
            .compactMap { color, name in color.map { "\(name) \(PresetColorPalette.hex($0) ?? "?")" } }
        return ["\(label.fontFamilyName ?? "System") \(Int(label.fontSize))"] + letters + boxes
            + (label.textAlignment == .left ? [] : [label.textAlignment == .center ? "centered" : "right"])
    }

    func testTheNextLabelStartsLikeTheOneStyledLast() throws {
        try withDefaults(settings) {
            let view = editor()
            XCTAssertEqual(style(try label("Plain", at: NSPoint(x: 20, y: 290), in: view)), ["System 20"], "the default is what it was")
            for letter in Letter.allCases { try toggle(letter, in: view) }
            try align(.right, in: view)
            try press("+", in: view)
            try press(L("Fill"), in: view)
            view.applyPickedColor(.red, for: .textBg)
            let expected = ["System 21", "bold", "italic", "underline", "strikethrough", "fill FF0000", "right"]
            XCTAssertEqual(style(try label("One", at: NSPoint(x: 20, y: 230), in: view)), expected)
            XCTAssertEqual(style(try label("Two", at: NSPoint(x: 20, y: 170), in: view)), expected, "between labels")
            XCTAssertEqual(UserDefaults.standard.string(forKey: "textAlignment"), "right", "its number differs on an Intel Mac")

            let next = editor()  // reads what is stored, as after a restart
            XCTAssertEqual(style(try label("Three", at: NSPoint(x: 20, y: 230), in: next)), expected)
            try toggle(.bold, in: next)
            XCTAssertFalse(try label("Four", at: NSPoint(x: 20, y: 170), in: next).isBold)
            XCTAssertFalse(try label("Five", at: NSPoint(x: 20, y: 170), in: editor()).isBold)
        }
    }

    /// Selecting an old label to move it, or opening it to correct a word, gave its size and fill to the next one.
    func testALabelThatIsOnlyLookedAtGivesNothing() throws {
        try withDefaults(settings) {
            let view = editor()
            try toggle(.bold, in: view)
            try press(L("Fill"), in: view)
            let old = try label("Old", at: NSPoint(x: 20, y: 290), in: view)
            try toggle(.bold, in: view)
            try press(L("Fill"), in: view)
            let plain = style(try label("Plain", at: NSPoint(x: 20, y: 230), in: view))
            XCTAssertEqual(plain, ["System 20"])

            view.selectAnnotations([old])
            XCTAssertTrue(view.textEditor.bold, "its own style is shown")
            view.selectAnnotations([])
            XCTAssertFalse(view.textEditor.bold)
            XCTAssertEqual(style(try label("Next", at: NSPoint(x: 20, y: 170), in: view)), plain)

            let line = Annotation(tool: .line, startPoint: .zero, endPoint: NSPoint(x: 10, y: 10), color: .red, strokeWidth: 2)
            view.annotations.append(line)
            view.selectAnnotations([old])
            view.selectAnnotations([line])
            XCTAssertFalse(view.textEditor.bold, "nor by way of something else")

            view.selectAnnotations([old])
            for ends in [{ _ = view.commitTextFieldIfNeeded() }, { view.cancelTextEditing() }] {
                view.editTextAnnotation(old)
                XCTAssertTrue(view.textEditor.bold)
                XCTAssertTrue(view.textEditor.bgEnabled)
                ends()
                XCTAssertFalse(view.textEditor.bold)
            }
            XCTAssertEqual(style(old), ["System 20", "bold", "fill 000000"], "it stays as it was")
            XCTAssertEqual(style(try label("Last", at: NSPoint(x: 20, y: 110), in: view)), plain)
        }
    }

    /// The color sampler has no options, and an editor starts with it when it was used last.
    func testASelectedLabelShowsItsOptionsWhateverTheToolIs() throws {
        try withDefaults(settings) {
            let first = editor()
            let old = try label("Old", at: NSPoint(x: 20, y: 290), in: first)
            first.currentTool = .colorSampler
            defer { OverlayView.resetRememberedTool() }
            let view = EditorRotationTests.makeEditor(width: 400, height: 300)
            XCTAssertEqual(view.currentTool, .colorSampler)
            view.annotations.append(old)
            view.currentTool = .select
            view.selectAnnotations([old])
            XCTAssertFalse(try row(view).isHidden)
            XCTAssertTrue(try row(view).editingAnnotation === old)
            view.selectAnnotations([])
            XCTAssertTrue(try row(view).isHidden, "the tool has none")
        }
    }

    func testAChangedLabelGivesItsWholeStyleToTheNextOne() throws {
        try withDefaults(settings) {
            let view = editor()
            let old = try label("Old", at: NSPoint(x: 20, y: 290), in: view)
            (old.fontSize, old.isItalic, old.textBgColor, old.textAlignment) = (40, true, .red, .center)
            view.selectAnnotations([old])
            try toggle(.underline, in: view)
            let expected = ["System 40", "italic", "underline", "fill FF0000", "centered"]
            XCTAssertEqual(style(old), expected)
            view.selectAnnotations([])
            XCTAssertEqual(style(try label("Next", at: NSPoint(x: 200, y: 60), in: view)), expected)
            XCTAssertEqual(style(try label("Restart", at: NSPoint(x: 20, y: 170), in: editor())), expected)
        }
    }

    func testAWordOfItsOwnStyleSaysNothingAboutTheNextLabel() throws {
        try withDefaults(settings) {
            let view = editor()
            let box = try open("one two", at: NSPoint(x: 20, y: 290), in: view)
            box.setSelectedRange(NSRange(location: 4, length: 3))
            try toggle(.bold, in: view)
            try press("+", in: view)
            try press(L("Fill"), in: view)
            let formatted = try XCTUnwrap(view.commitTextFieldIfNeeded()?.attributedText)
            func font(at index: Int) -> NSFont? { formatted.attribute(.font, at: index, effectiveRange: nil) as? NSFont }
            XCTAssertEqual([font(at: 0)?.pointSize, font(at: 5)?.pointSize], [20, 21])
            XCTAssertEqual(style(try label("Next", at: NSPoint(x: 20, y: 170), in: view)), ["System 20", "fill 000000"],
                           "the fill is the whole label's")

            let whole = try open("three", at: NSPoint(x: 20, y: 110), in: view)
            whole.setSelectedRange(NSRange(location: 0, length: 5))
            try toggle(.bold, in: view)
            view.commitTextFieldIfNeeded()
            XCTAssertTrue(try label("Bold", at: NSPoint(x: 20, y: 50), in: view).isBold)
        }
    }

    // MARK: - Selected labels

    /// Changes of a selected label's style had no step to undo, and an editor closed without asking about them.
    func testANewStyleIsOneStep() throws {
        try withDefaults(settings) {
            let view = editor()
            let one = try label("One", at: NSPoint(x: 20, y: 290), in: view)
            let two = try label("Two", at: NSPoint(x: 20, y: 170), in: view)
            let steps = view.undoStack.count

            view.currentTool = .select
            view.selectAnnotations([one])
            try toggle(.bold, in: view)
            try toggle(.italic, in: view)  // the row went away after the first one
            try press("+", in: view)
            view.applyPickedColor(.blue, for: .textOutline)
            try press(L("Outline"), in: view)
            let styled = style(one)
            XCTAssertEqual(styled, ["System 21", "bold", "italic", "outline 0000FF"])
            view.undo()
            XCTAssertEqual([style(one), style(two)], [["System 20"], ["System 20"]])
            XCTAssertEqual(view.undoStack.count, steps)
            view.redo()
            XCTAssertEqual(style(one), styled)

            view.currentTool = .text
            view.selectAnnotations([one, two])
            try toggle(.strikethrough, in: view)
            XCTAssertEqual([one.isStrikethrough, two.isStrikethrough], [true, true])
            view.undo()
            XCTAssertEqual([one.isStrikethrough, two.isStrikethrough], [false, false], "both in one step")
            XCTAssertEqual(style(one), styled)
            XCTAssertEqual(style(two), ["System 20"])
        }
    }

    /// The options are of the first one. The others took its size, its font and everything else with
    /// any of them, and after Undo the options went on showing the style that was gone.
    func testSeveralLabelsKeepTheRestOfTheirStyle() throws {
        try withDefaults(settings) {
            let view = editor()
            let one = try label("One", at: NSPoint(x: 20, y: 290), in: view)
            let two = try label("Two", at: NSPoint(x: 20, y: 170), in: view)
            (one.isBold, two.fontSize, two.isItalic, two.textAlignment, two.textBgColor) = (true, 40, true, .center, .red)
            for (first, second) in [(one, two), (two, one)] {
                view.selectAnnotations([first, second])
                try press("+", in: view)
                view.applyPickedColor(.blue, for: .textBg)
                try toggle(.underline, in: view)
                XCTAssertEqual(style(one), ["System 21", "bold", "underline"] + (first === two ? ["fill 0000FF"] : []))
                XCTAssertEqual(style(two), ["System 41", "italic", "underline", "fill 0000FF", "centered"])
                XCTAssertTrue(try isLit(.underline, in: view))
                view.undo()
                XCTAssertEqual([style(one), style(two)], [["System 20", "bold"], ["System 40", "italic", "fill FF0000", "centered"]])
                XCTAssertFalse(try isLit(.underline, in: view), "the options show what the labels have")
                XCTAssertEqual((try row(view).viewWithTag(998) as? NSTextField)?.stringValue, first === one ? "20" : "40")
                view.redo()
                XCTAssertTrue(try isLit(.underline, in: view))
                view.undo()
            }
        }
    }

    /// These buttons say with their background that they are on.
    private func isLit(_ letter: Letter, in view: OverlayView) throws -> Bool {
        try XCTUnwrap(try row(view).viewWithTag(letter.rawValue) as? NSButton).layer?.backgroundColor != nil
    }

    /// Its letters have their color in the text, which stayed as it was.
    func testANewColorReachesTheLettersOfASelectedLabel() throws {
        try withDefaults(settings) {
            let view = editor()
            view.currentColor = .red
            let box = try open("one two", at: NSPoint(x: 20, y: 290), in: view)
            box.setSelectedRange(NSRange(location: 4, length: 3))
            try press("+", in: view)
            let label = try XCTUnwrap(view.commitTextFieldIfNeeded()), rect = label.textDrawRect
            func colors() throws -> [String?] {
                let text = try XCTUnwrap(label.attributedText)
                return [0, 5].map { (text.attribute(.foregroundColor, at: $0, effectiveRange: nil) as? NSColor).flatMap(PresetColorPalette.hex) }
            }
            let red = try colors(), before = label.textImage
            view.selectAnnotations([label])
            view.applyPickedColor(.blue, for: .drawColor)
            XCTAssertEqual(try colors(), ["0000FF", "0000FF"])
            XCTAssertFalse(label.textImage === before, "drawn again")
            XCTAssertEqual(label.textDrawRect, rect)
            let sizes = [0, 5].map { (label.attributedText?.attribute(.font, at: $0, effectiveRange: nil) as? NSFont)?.pointSize }
            XCTAssertEqual(sizes, [20, 21], "a word keeps its own size")
            view.undo()
            XCTAssertEqual(try colors(), red)
            XCTAssertTrue(label.textImage === before)
        }
    }

    /// Eight points are the least, but a picture that was made smaller has labels below that.
    func testMinusMakesNoLabelLarger() throws {
        try withDefaults(settings) {
            let view = editor()
            let label = try label("Small", at: NSPoint(x: 20, y: 290), in: view)
            let size = try XCTUnwrap(view.pictureSize)
            XCTAssertTrue(view.resizePicture(to: PictureSize(width: size.width / 4, height: size.height / 4)))
            XCTAssertEqual(label.fontSize, 5)
            view.selectAnnotations([label])
            try press("−", in: view)
            XCTAssertEqual(label.fontSize, 5)
            try press("+", in: view)
            XCTAssertEqual(label.fontSize, 6)
        }
    }

    /// The lines of a label as they are drawn.
    private func lines(_ label: Annotation) throws -> [String] {
        let text = Annotation.scaled(try XCTUnwrap(label.attributedText), by: 1 / label.drawScale)
        let storage = NSTextStorage(attributedString: text), layout = NSLayoutManager()
        let column = NSTextContainer(size: NSSize(width: label.textDrawRect.width / label.drawScale - 8 + 0.01, height: 10_000))
        column.lineFragmentPadding = 0
        layout.addTextContainer(column)
        storage.addLayoutManager(layout)
        var lines: [String] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: column)) { _, _, _, glyphs, _ in
            lines.append((text.string as NSString).substring(with: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        return lines
    }

    /// Makes the letters bold, much larger and regular again.
    private func assertItsLinesStay(_ label: Annotation, count: Int, in view: OverlayView, _ situation: String) throws {
        let box = label.textDrawRect, before = try lines(label)
        XCTAssertEqual(before.count, count, situation)
        view.selectAnnotations([label])
        try toggle(.bold, in: view)
        XCTAssertEqual(try lines(label), before, "bold, \(situation)")
        XCTAssertGreaterThan(label.textDrawRect.width, box.width)
        XCTAssertEqual(label.textDrawRect.height, box.height, accuracy: 0.01, "no empty line is left, \(situation)")
        XCTAssertEqual(label.textDrawRect.minX, box.minX, "its top left corner stays")
        XCTAssertEqual(label.textDrawRect.maxY, box.maxY, accuracy: 0.01)
        for step in ["+", "−"] {
            for _ in 0..<20 { try press(step, in: view) }
            XCTAssertEqual(try lines(label), before, "\(step), \(situation)")
        }
        try toggle(.bold, in: view)
        XCTAssertEqual(try lines(label), before, situation)
        XCTAssertEqual(label.textDrawRect.width, box.width, accuracy: 1.01 * label.drawScale, situation)
        XCTAssertEqual(label.textDrawRect.height, box.height, accuracy: 0.01, situation)
        view.undo()
        XCTAssertEqual(label.textDrawRect, box, situation)
    }

    /// Bold letters are wider: "Selected" became "Selecte" and "d".
    func testASelectedLabelKeepsItsLinesInOtherLetters() throws {
        try withDefaults(settings) {
            let view = editor()
            let one = try label("Selected", at: NSPoint(x: 20, y: 290), in: view)
            let two = try label("A label with some words on two lines", at: NSPoint(x: 20, y: 200), in: view)
            try assertItsLinesStay(one, count: 1, in: view, "as typed")
            try assertItsLinesStay(two, count: 2, in: view, "as typed")

            let size = try XCTUnwrap(view.pictureSize)
            XCTAssertTrue(view.resizePicture(to: PictureSize(width: size.width / 2, height: size.height / 2)))
            try assertItsLinesStay(one, count: 1, in: view, "on a picture half as large")
            try assertItsLinesStay(two, count: 2, in: view, "on a picture half as large")
        }
    }

    func testALabelDraggedToAnotherWidthKeepsItWhileThereIsRoom() throws {
        for (dragged, expected) in [(-30, ["Some ", "words"]), (40, ["Some words"])] as [(CGFloat, [String])] {
            try withDefaults(settings) {
                let view = editor()
                let label = try label("Some words", at: NSPoint(x: 20, y: 290), in: view)
                label.textDrawRect.size.width += dragged
                label.layOutLabel()
                let width = label.textDrawRect.width
                view.selectAnnotations([label])
                try toggle(.bold, in: view)
                XCTAssertEqual(label.textDrawRect.width, width)
                XCTAssertEqual(try lines(label), expected)
                for _ in 0..<20 { try press("+", in: view) }
                XCTAssertGreaterThan(label.textDrawRect.width, width)
                XCTAssertEqual(try lines(label), expected, "no word is cut in two")
            }
        }
        try withDefaults(settings) {
            let view = editor()
            let label = try label("Selected", at: NSPoint(x: 20, y: 290), in: view)
            label.isBold = true
            label.reRenderTextImage()
            XCTAssertEqual(try lines(label), ["Selecte", "d"], "as macshot left it before")
            view.selectAnnotations([label])
            try toggle(.bold, in: view)
            XCTAssertEqual(try lines(label), ["Selected"])
        }
    }

    /// The swatch changed, the label didn't.
    func testAPickedColourReachesTheSelectedLabel() throws {
        try withDefaults(settings) {
            let view = editor()
            for name in ["Fill", "Outline"] { try press(L(name), in: view) }
            let old = try label("Old", at: NSPoint(x: 20, y: 290), in: view)
            view.selectAnnotations([old])
            view.applyPickedColor(.green, for: .textBg)
            view.applyPickedColor(.blue, for: .textOutline)
            XCTAssertEqual(style(old), ["System 20", "fill 00FF00", "outline 0000FF"])
        }
    }

    /// The step was made after the capture's others had been cleared, and waited in the next one.
    func testAChangeAtTheEndOfACaptureLeavesNoStepBehind() throws {
        try withDefaults(settings) {
            let view = editor()
            view.selectAnnotations([try label("Old", at: NSPoint(x: 20, y: 290), in: view)])
            try toggle(.bold, in: view)
            view.reset()
            XCTAssertTrue(view.undoStack.isEmpty)
        }
    }
}
