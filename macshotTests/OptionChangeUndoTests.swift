import Cocoa
import XCTest

/// The options row changes a selected annotation at once. That is a step of its own to undo,
/// before whatever came earlier and after whatever came later.
@MainActor
final class OptionChangeUndoTests: XCTestCase {

    private let settings: [String: Any?] = [
        "currentStrokeWidth": nil, "snapGuidesEnabled": false, "doubleClickToCopy": false,
        "lastUsedColor": nil, "lastUsedColorOpacity": nil, "annotationOutlineColor": nil,
    ]

    private func editor(with line: Annotation) -> EditorView {
        let view = EditorRotationTests.makeEditor(width: 300, height: 200)
        view.currentTool = .select
        view.annotations = [line]
        view.undoStack = [.added(line)]
        view.selectAnnotations([line])
        return view
    }

    private func line() -> Annotation {
        Annotation(tool: .line, startPoint: NSPoint(x: 20, y: 30), endPoint: NSPoint(x: 120, y: 60), color: .red, strokeWidth: 4)
    }

    private func strokeSlider(of view: EditorView) throws -> NSSlider {
        let row = try XCTUnwrap(view.subviews.compactMap { $0 as? ToolOptionsRowView }.first)
        return try XCTUnwrap(row.subviews.compactMap { $0 as? NSSlider }.first { $0.tag == AnnotationTool.line.rawValue })
    }

    private func setStroke(_ width: Double, of view: EditorView) throws {
        let slider = try strokeSlider(of: view)
        slider.doubleValue = width
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
    }

    private func drag(_ view: EditorView, from start: NSPoint, to end: NSPoint) {
        for (type, point) in [(.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] as [(NSEvent.EventType, NSPoint)] {
            let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
    }

    func testItIsUndoneBeforeWhatCameEarlier() throws {
        try withDefaults(settings) {
            let line = line(), view = editor(with: line)
            try setStroke(9, of: view)
            XCTAssertEqual(line.strokeWidth, 9)
            view.undo()
            XCTAssertEqual(view.annotations.count, 1, "the line itself was added before")
            XCTAssertEqual(line.strokeWidth, 4)
            XCTAssertEqual(try strokeSlider(of: view).doubleValue, 4, "the slider shows what the line has")
            view.redo()
            XCTAssertEqual(line.strokeWidth, 9)
            view.undo()
            view.undo()
            XCTAssertTrue(view.annotations.isEmpty)
        }
    }

    /// Stored after the picture was turned, it brought the line back to where it was before.
    func testItIsUndoneAfterWhatCameLater() throws {
        try withDefaults(settings) {
            let changes: [(String, (EditorView) -> Void)] = [
                ("turned", { $0.rotateImage(.right) }), ("mirrored", { $0.flipImageHorizontally() }),
                ("upside down", { $0.flipImageVertically() }),
                ("resized", { $0.resizePicture(to: PictureSize(width: 150, height: 100)) }),
                ("nudged", { $0.nudgeSelectedAnnotations(by: NSPoint(x: 10, y: 0)) }),
                ("dragged", { self.drag($0, from: NSPoint(x: 45, y: 37), to: NSPoint(x: 65, y: 72)) }),  // its middle has a handle
                ("duplicated", { $0.duplicateSelectedAnnotations() }),
                ("deleted", { $0.deleteAnnotations($0.annotations) }),
            ]
            for (name, change) in changes {
                let line = line(), view = editor(with: line)
                try setStroke(9, of: view)
                change(view)
                XCTAssertTrue(name == "duplicated" || name == "deleted" || line.startPoint != NSPoint(x: 20, y: 30), name)
                view.selectAnnotations([])
                view.undo()
                XCTAssertEqual(view.annotations.count, 1, name)
                XCTAssertEqual(line.startPoint, NSPoint(x: 20, y: 30), name)
                XCTAssertEqual(line.strokeWidth, 9, name)
                view.undo()
                XCTAssertEqual(line.strokeWidth, 4, name)
                XCTAssertEqual(line.startPoint, NSPoint(x: 20, y: 30), name)
            }
        }
    }

    /// A new color was there to see and had no step: Undo took the line itself away.
    func testAColorIsAStep() throws {
        try withDefaults(settings) {
            let line = line(), view = editor(with: line)
            for color in [NSColor.green, .orange, .blue] { view.applyPickedColor(color, for: .drawColor) }  // as in a drag
            XCTAssertEqual(PresetColorPalette.hex(line.color), "0000FF")
            XCTAssertTrue(DetachedEditorWindowController(windowlessFor: view).closeNeedsConfirmation())
            view.undo()
            XCTAssertEqual(PresetColorPalette.hex(line.color), PresetColorPalette.hex(.red))
            XCTAssertEqual(view.annotations.count, 1)
            view.redo()
            XCTAssertEqual(PresetColorPalette.hex(line.color), "0000FF")

            // With a second one, and after another option.
            let other = self.line()
            view.annotations.append(other)
            view.selectAnnotations([line, other])
            view.applyPickedColor(.green, for: .drawColor)
            view.applyPickedColor(.black, for: .annotationOutline)
            XCTAssertEqual([line, other].map { $0.outlineColor != nil }, [true, true])
            view.undo()
            XCTAssertEqual([line, other].map { PresetColorPalette.hex($0.color) }, ["0000FF", PresetColorPalette.hex(.red)])
            XCTAssertEqual([line, other].map { $0.outlineColor != nil }, [false, false])
        }
    }

    // MARK: - Several that were added together

    private func group(in view: EditorView) -> [Annotation] {
        let lines = [line(), line(), line()], groupID = UUID()
        lines.forEach { $0.groupID = groupID }
        view.annotations = lines
        view.undoStack = lines.map { .added($0) }
        return lines
    }

    /// Redo put the changed one there a second time.
    func testAChangeOfOneOfThemIsAStepOfItsOwn() throws {
        try withDefaults(settings) {
            let view = editor(with: line()), lines = group(in: view)
            view.selectAnnotations([lines[1]])
            try setStroke(9, of: view)
            view.undo()
            XCTAssertEqual(lines.map(\.strokeWidth), [4, 4, 4])
            view.undo()
            XCTAssertTrue(view.annotations.isEmpty)
            view.redo()
            XCTAssertEqual(view.annotations.count, 3)
            XCTAssertEqual(lines.map(\.strokeWidth), [4, 4, 4])
            view.redo()
            XCTAssertEqual(view.annotations.count, 3)
            XCTAssertEqual(lines.map(\.strokeWidth), [4, 9, 4])
            view.undo()
            view.undo()
            XCTAssertTrue(view.annotations.isEmpty)
        }
    }

    /// Undo after pasting copies of automatic covers took the covers away as well.
    func testPastedCopiesDoNotBelongToThem() {
        withDefaults(settings) {
            let view = editor(with: line()), lines = group(in: view)
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            for count in [2, 1] {
                view.selectAnnotations(Array(lines.prefix(count)))
                view.copySelectedAnnotations(to: pasteboard)
                view.pasteAnnotations(from: pasteboard)
                XCTAssertEqual(view.annotations.count, 3 + count)
                view.undo()
                XCTAssertEqual(view.annotations.count, 3, "one step for \(count)")
                view.redo()
                XCTAssertEqual(view.annotations.count, 3 + count)
                view.undo()
            }
        }
    }

    /// It is there to see, so closing asks about it like about a line that was just drawn.
    func testClosingAsksAboutIt() throws {
        try withDefaults(settings) {
            let view = editor(with: line())
            let controller = DetachedEditorWindowController(windowlessFor: view)
            XCTAssertFalse(controller.closeNeedsConfirmation())
            try setStroke(9, of: view)
            XCTAssertTrue(controller.closeNeedsConfirmation())
        }
    }

    func testOnceSavedItIsNoLaterEdit() throws {
        try withDefaults(settings) {
            let view = editor(with: line())
            let controller = DetachedEditorWindowController(windowlessFor: view)
            try setStroke(9, of: view)
            let save = try XCTUnwrap(controller.captureHistorySave())
            view.selectAnnotations([])
            XCTAssertEqual(view.undoStateIdentity, save.undoState)
        }
    }
}
