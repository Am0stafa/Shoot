import Cocoa
import XCTest

/// Text in the text box only becomes a label when it is committed, and the
/// commit used to happen only on a click on the canvas or a tool switch.
/// Toolbar buttons are views of their own, so Copy, Save, Pin… made the
/// image without the text being typed, and a label being re-edited (lifted
/// off the canvas while its box is open) was lost for good.
@MainActor
final class TextOutputCommitTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue,
        "doubleClickToCopy": false,
        "uploadConfirmEnabled": false,
        "lastUsedTool": nil,
    ]

    private func makeOverlay(_ delegate: OutputProbeDelegate) -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
        delegate.view = view
        view.overlayDelegate = delegate
        view.applySelection(NSRect(x: 20, y: 20, width: 360, height: 260))
        XCTAssertEqual(view.state, .selected)
        return view
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else {
            fatalError("could not synthesize \(type)")
        }
        return event
    }

    /// Click with the Text tool and type, leaving the box open.
    private func typeText(_ text: String, at point: NSPoint, in view: OverlayView) throws {
        view.currentTool = .text
        view.mouseDown(with: mouse(.leftMouseDown, at: point))
        view.mouseUp(with: mouse(.leftMouseUp, at: point))
        let textView = try XCTUnwrap(view.textEditView, "a click with the Text tool opens a text box")
        textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(textView.string, text)
    }

    /// Replace everything in the open box.
    private func retype(_ text: String, in view: OverlayView) throws {
        let textView = try XCTUnwrap(view.textEditView)
        textView.insertText(text, replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
    }

    /// A committed label, as if typed and then clicked away from.
    private func label(_ text: String, at point: NSPoint, in view: OverlayView) throws -> Annotation {
        try typeText(text, at: point, in: view)
        return try XCTUnwrap(view.commitTextFieldIfNeeded())
    }

    private func texts(_ view: OverlayView) -> [String] {
        view.annotations.filter { $0.tool == .text }.compactMap(\.text)
    }

    /// An arrow added as one undo step, as if just drawn.
    @discardableResult
    private func addArrow(to view: OverlayView) -> Annotation {
        let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 40, y: 40), endPoint: NSPoint(x: 90, y: 90),
                               color: .red, strokeWidth: 3)
        view.annotations.append(arrow)
        view.undoStack.append(.added(arrow))
        view.redoStack.removeAll()
        return arrow
    }

    // MARK: - Every output includes the text being typed

    func testEveryToolbarOutputIncludesTextStillBeingTyped() throws {
        var actions: [(ToolbarButtonAction, String)] = [
            (.copy, "copy"), (.save, "save"), (.pin, "pin"), (.ocr, "ocr"),
            (.share, "share"), (.detach, "detach"),
        ]
        #if !OFFLINE
        actions.append((.upload, "upload"))
        #endif
        if #available(macOS 14.0, *) { actions.append((.removeBackground, "removeBackground")) }

        try withDefaults(settings) {
            for (action, request) in actions {
                let delegate = OutputProbeDelegate()
                let view = makeOverlay(delegate)
                try typeText("Step 1", at: NSPoint(x: 120, y: 160), in: view)
                view.handleToolbarAction(action)
                XCTAssertEqual(delegate.requests.map(\.name), [request])
                XCTAssertEqual(delegate.requests.first?.labels, ["Step 1"],
                               "\(request) must render the text that was still in the box")
                XCTAssertNil(view.textEditView, "\(request) closes the box it committed")
            }
        }
    }

    func testTheSaveButtonsMenuIncludesTextStillBeingTyped() throws {
        try withDefaults(settings) {
            for (selector, request) in [("saveAsMenuAction", "saveAs"), ("saveToFolderMenuAction", "saveToFolder")] {
                let delegate = OutputProbeDelegate()
                let view = makeOverlay(delegate)
                try typeText("Step 2", at: NSPoint(x: 120, y: 160), in: view)
                let action = NSSelectorFromString(selector)
                XCTAssertTrue(view.responds(to: action), "the Save button's menu item \(selector) is gone")
                _ = view.perform(action)
                XCTAssertEqual(delegate.requests.map(\.name), [request])
                XCTAssertEqual(delegate.requests.first?.labels, ["Step 2"])
            }
        }
    }

    func testCancelDoesNotCommit() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            try typeText("Draft", at: NSPoint(x: 120, y: 160), in: view)
            view.handleToolbarAction(.cancel)
            XCTAssertEqual(delegate.cancels, 1)
            XCTAssertTrue(view.annotations.isEmpty, "cancel throws the capture away; nothing to commit")
        }
    }

    func testAnEmptyBoxCommitsNothing() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            try typeText("", at: NSPoint(x: 120, y: 160), in: view)
            view.handleToolbarAction(.copy)
            XCTAssertEqual(delegate.requests.first?.labels, [])
            XCTAssertTrue(view.undoStack.isEmpty)
        }
    }

    // MARK: - Re-editing a label

    func testCopyDuringAReEditIncludesTheEditedLabel() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Before", at: NSPoint(x: 120, y: 160), in: view)
            view.editTextAnnotation(original)
            XCTAssertTrue(view.annotations.isEmpty, "the label is lifted off the canvas while it is edited")
            try retype("After", in: view)

            view.handleToolbarAction(.copy)
            XCTAssertEqual(delegate.requests.first?.labels, ["After"],
                           "a label being re-edited must not vanish from the output")
            XCTAssertTrue(view.annotations.first === original, "re-editing keeps the same label")
        }
    }

    func testOneUndoRestoresTheWordingBeforeAReEdit() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Before", at: NSPoint(x: 120, y: 160), in: view)
            let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 40, y: 40), endPoint: NSPoint(x: 90, y: 90),
                                   color: .red, strokeWidth: 3)
            view.annotations.append(arrow)
            view.undoStack.append(.added(arrow))

            view.editTextAnnotation(original)
            try retype("After", in: view)
            view.commitTextFieldIfNeeded()
            XCTAssertEqual(texts(view), ["After"])
            XCTAssertTrue(view.annotations.first === original, "the label keeps its place under later marks")
            XCTAssertTrue(view.annotations.last === arrow)

            view.undo()
            XCTAssertEqual(texts(view), ["Before"], "one undo returns the previous wording")
            XCTAssertEqual(view.annotations.count, 2, "undo must not remove the label or the arrow")
            view.redo()
            XCTAssertEqual(texts(view), ["After"])
            XCTAssertEqual(view.annotations.count, 2, "redo must not stack the old and new text")
        }
    }

    func testEscapeDuringAReEditPutsTheLabelBackUnchanged() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Keep me", at: NSPoint(x: 120, y: 160), in: view)
            let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 40, y: 40), endPoint: NSPoint(x: 90, y: 90),
                                   color: .red, strokeWidth: 3)
            view.annotations.append(arrow)
            let undoDepth = view.undoStack.count

            view.editTextAnnotation(original)
            try retype("Scratch that", in: view)
            view.cancelTextEditing()

            XCTAssertTrue(view.annotations.first === original, "the label returns at its old depth")
            XCTAssertTrue(view.annotations.last === arrow)
            XCTAssertEqual(texts(view), ["Keep me"])
            XCTAssertEqual(view.undoStack.count, undoDepth, "cancelling adds no undo step")
        }
    }

    func testOpeningALabelAndLeavingItUnchangedIsNotAnEdit() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Same", at: NSPoint(x: 120, y: 160), in: view)
            let undoDepth = view.undoStack.count
            let identity = view.undoStateIdentity

            view.editTextAnnotation(original)
            view.commitTextFieldIfNeeded()

            XCTAssertEqual(view.undoStack.count, undoDepth)
            XCTAssertEqual(view.undoStateIdentity, identity, "an untouched re-edit must not mark the editor dirty")
            XCTAssertTrue(view.annotations.first === original)
        }
    }

    func testEmptyingALabelIsAnUndoableDeletion() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Delete me", at: NSPoint(x: 120, y: 160), in: view)

            view.editTextAnnotation(original)
            try retype("", in: view)
            XCTAssertNil(view.commitTextFieldIfNeeded())
            XCTAssertTrue(view.annotations.isEmpty)

            view.undo()
            XCTAssertTrue(view.annotations.first === original, "undo brings the emptied label back")
            XCTAssertEqual(texts(view), ["Delete me"])
        }
    }

    func testUndoFromTheToolbarCommitsARelabelFirst() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Before", at: NSPoint(x: 120, y: 160), in: view)

            view.editTextAnnotation(original)
            try retype("After", in: view)
            view.handleToolbarAction(.undo)

            XCTAssertNil(view.textEditView)
            XCTAssertTrue(view.annotations.first === original, "undo must not skip a label that was lifted out")
            XCTAssertEqual(texts(view), ["Before"], "undo while relabelling undoes the relabel")
        }
    }

    // A new label's box is in neither the annotations nor the undo history,
    // so toolbar Undo/Redo work on the steps before it and leave it open.

    func testToolbarRedoWhileTypingANewLabelRedoesTheStepBeforeIt() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let arrow = addArrow(to: view)
            view.handleToolbarAction(.undo)
            XCTAssertTrue(view.annotations.isEmpty)

            try typeText("Note", at: NSPoint(x: 120, y: 160), in: view)
            view.handleToolbarAction(.redo)

            XCTAssertTrue(view.annotations.first === arrow, "redo brings back the arrow undone before typing")
            XCTAssertEqual(view.textEditView?.string, "Note", "the box stays open with its text")
            XCTAssertTrue(view.redoStack.isEmpty)
            XCTAssertNotNil(view.commitTextFieldIfNeeded())
            XCTAssertEqual(texts(view), ["Note"])
            XCTAssertEqual(view.annotations.count, 2)
        }
    }

    func testToolbarUndoWhileTypingANewLabelUndoesTheStepBeforeIt() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let arrow = addArrow(to: view)

            try typeText("Note", at: NSPoint(x: 120, y: 160), in: view)
            view.handleToolbarAction(.undo)

            XCTAssertTrue(view.annotations.isEmpty, "undo removes the arrow, not the text being typed")
            XCTAssertEqual(view.textEditView?.string, "Note", "the box stays open with its text")
            if case .added(let undone)? = view.redoStack.last {
                XCTAssertTrue(undone === arrow)
            } else {
                XCTFail("the arrow is what can be redone")
            }
            XCTAssertNotNil(view.commitTextFieldIfNeeded())
            XCTAssertEqual(texts(view), ["Note"], "the typed text is still committed")
        }
    }

    func testReEditingAnotherLabelCommitsTheOpenBoxInItsOwnFormatting() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let small = try label("Small", at: NSPoint(x: 120, y: 160), in: view)
            view.textEditor.fontSize = 40
            let large = try label("Large", at: NSPoint(x: 120, y: 100), in: view)
            XCTAssertEqual(large.fontSize, 40)

            view.editTextAnnotation(large)
            try retype("Larger", in: view)
            view.editTextAnnotation(small)

            XCTAssertEqual(large.text, "Larger", "the open box is committed, not dropped")
            XCTAssertEqual(large.fontSize, 40, "and in its own size, not the next label's")
            XCTAssertTrue(view.annotations.contains { $0 === large })
            XCTAssertEqual(view.textEditor.fontSize, small.fontSize, "the next label's formatting is loaded")
        }
    }

    func testOnlyALabelOnThisCanvasCanBeReEdited() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let stray = Annotation(tool: .text, startPoint: .zero, endPoint: NSPoint(x: 40, y: 20),
                                   color: .red, strokeWidth: 3)
            stray.text = "Elsewhere"
            view.editTextAnnotation(stray)
            XCTAssertNil(view.textEditView)
            view.cancelTextEditing()
            XCTAssertTrue(view.annotations.isEmpty, "cancel must not put a foreign label on this canvas")
        }
    }

    // MARK: - Pooled overlays

    /// Overlay controllers are reused across captures. A re-edit abandoned by
    /// the toolbar's Cancel used to stay remembered, and the next capture's
    /// first Escape put the old label into it.
    func testAnAbandonedReEditDoesNotReappearInTheNextCapture() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Last capture", at: NSPoint(x: 120, y: 160), in: view)
            view.editTextAnnotation(original)
            view.handleToolbarAction(.cancel)
            view.reset()

            view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
            view.applySelection(NSRect(x: 30, y: 30, width: 300, height: 200))
            try typeText("New", at: NSPoint(x: 150, y: 150), in: view)
            view.cancelTextEditing()

            XCTAssertTrue(view.annotations.isEmpty, "nothing from the previous capture may reappear")
        }
    }

    // MARK: - The label's edit button

    /// Select the label with a click, then render the overlay once, as the
    /// screen would, so its controls (and its edit button) are where a click
    /// can find them.
    private func editButtonCenter(of label: Annotation, in view: OverlayView) throws -> NSPoint {
        click(view, at: NSPoint(x: label.textDrawRect.midX, y: label.textDrawRect.midY))
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let button = view.annotationEditButtonRect
        XCTAssertNotEqual(button, .zero, "a selected label shows its edit button")
        return NSPoint(x: button.midX, y: button.midY)
    }

    private func click(_ view: OverlayView, at point: NSPoint) {
        view.mouseDown(with: mouse(.leftMouseDown, at: point))
        view.mouseUp(with: mouse(.leftMouseUp, at: point))
    }

    /// Escape in the box, the way its key binding delivers it.
    private func pressEscape(in view: OverlayView) throws {
        let textView = try XCTUnwrap(view.textEditView)
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func testEscapeAfterTheEditButtonPutsTheLabelBackUnchanged() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Keep me", at: NSPoint(x: 120, y: 160), in: view)
            let arrow = addArrow(to: view)
            let undoDepth = view.undoStack.count

            click(view, at: try editButtonCenter(of: original, in: view))
            XCTAssertNotNil(view.textEditView, "the edit button opens the label for editing")
            XCTAssertFalse(view.annotations.contains { $0 === original }, "the label is lifted off the canvas")
            try retype("Scratch that", in: view)
            try pressEscape(in: view)

            XCTAssertNil(view.textEditView)
            XCTAssertTrue(view.annotations.first === original, "the label returns at its old depth")
            XCTAssertTrue(view.annotations.last === arrow)
            XCTAssertEqual(texts(view), ["Keep me"])
            XCTAssertEqual(view.undoStack.count, undoDepth, "cancelling adds no undo step")
        }
    }

    func testRelabellingThroughTheEditButtonIsOneUndoStep() throws {
        try withDefaults(settings) {
            let delegate = OutputProbeDelegate()
            let view = makeOverlay(delegate)
            let original = try label("Before", at: NSPoint(x: 120, y: 160), in: view)
            addArrow(to: view)

            click(view, at: try editButtonCenter(of: original, in: view))
            try retype("After", in: view)
            view.handleToolbarAction(.copy)
            XCTAssertEqual(delegate.requests.first?.labels, ["After"], "Copy renders the label being edited")
            XCTAssertTrue(view.annotations.first === original, "re-editing keeps the same label in its place")

            view.undo()
            XCTAssertEqual(texts(view), ["Before"], "one undo returns the previous wording")
            XCTAssertEqual(view.annotations.count, 2)
        }
    }

    // MARK: - Editor

    /// No beautify or effects on the editor's outputs, and red text (over
    /// the fixture's blue quadrant) so the rendered label is easy to find.
    private var editorSettings: [String: Any?] {
        settings.merging([
            "beautifyEnabled": false, "effectsPreset": nil, "effectsBrightness": nil,
            "effectsContrast": nil, "effectsSaturation": nil, "effectsSharpness": nil,
            "lastUsedColor": nil,
        ]) { _, editor in editor }
    }

    private func makeEditor(_ delegate: OutputProbeDelegate? = nil) -> EditorView {
        let editor = EditorView()
        editor.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        editor.screenshotImage = ImageProbe.quadrantImage(width: 300, height: 200)
        if let delegate {
            delegate.view = editor
            editor.overlayDelegate = delegate
        }
        editor.applySelection(NSRect(x: 0, y: 0, width: 300, height: 200))
        return editor
    }

    /// The editor's close prompt compares undo state, which text in the box
    /// doesn't touch until it is committed — so the window's close check
    /// commits first.
    func testTypingInTheEditorCountsAsAnEditOnceCommitted() throws {
        try withDefaults(settings) {
            let editor = makeEditor()
            let clean = editor.undoStateIdentity

            try typeText("Note", at: NSPoint(x: 80, y: 120), in: editor)
            XCTAssertEqual(editor.undoStateIdentity, clean, "uncommitted text is invisible to the dirty check")
            editor.commitTextFieldIfNeeded()
            XCTAssertNotEqual(editor.undoStateIdentity, clean)

            let image = try XCTUnwrap(editor.captureSelectedRegion())
            XCTAssertEqual(image.size, NSSize(width: 300, height: 200))
            XCTAssertEqual(texts(editor), ["Note"])
        }
    }

    /// The editor's own toolbar (Copy, Save, Pin…) goes through the same
    /// handleToolbarAction as the overlay's.
    func testEditorToolbarOutputsIncludeTextStillBeingTyped() throws {
        var actions: [(ToolbarButtonAction, String)] = [
            (.copy, "copy"), (.save, "save"), (.pin, "pin"), (.ocr, "ocr"), (.share, "share"),
        ]
        #if !OFFLINE
        actions.append((.upload, "upload"))
        #endif
        try withDefaults(editorSettings) {
            for (action, request) in actions {
                let delegate = OutputProbeDelegate()
                let editor = makeEditor(delegate)
                try typeText("Step 1", at: NSPoint(x: 80, y: 120), in: editor)
                editor.handleToolbarAction(action)
                XCTAssertEqual(delegate.requests.map(\.name), [request])
                XCTAssertEqual(delegate.requests.first?.labels, ["Step 1"],
                               "editor \(request) must render the text that was still in the box")
            }
        }
    }

    func testEditorToolbarCopyDuringAReEditIncludesTheEditedLabel() throws {
        try withDefaults(editorSettings) {
            let delegate = OutputProbeDelegate()
            let editor = makeEditor(delegate)
            let original = try label("Before", at: NSPoint(x: 80, y: 120), in: editor)
            editor.editTextAnnotation(original)
            try retype("After", in: editor)

            editor.handleToolbarAction(.copy)
            XCTAssertEqual(delegate.requests.first?.labels, ["After"])
            XCTAssertTrue(editor.annotations.first === original)
        }
    }

    /// Done, Copy, Save, Save & Close and every other output of the editor
    /// window render through captureHistorySave, which the top bar reaches
    /// without passing through the canvas.
    func testEditorWindowOutputsIncludeTextStillBeingTyped() throws {
        try withDefaults(editorSettings) {
            let editor = makeEditor()
            let controller = DetachedEditorWindowController(windowlessFor: editor)
            try typeText("Done", at: NSPoint(x: 80, y: 120), in: editor)

            let save = try XCTUnwrap(controller.captureHistorySave())
            XCTAssertNil(editor.textEditView, "the box was committed")
            XCTAssertEqual(save.annotationData?.annotations.compactMap(\.text), ["Done"],
                           "the editable copy keeps the label")
            let label = try XCTUnwrap(editor.annotations.first)
            let raw = try XCTUnwrap(save.annotationData?.rawImage)
            XCTAssertTrue(try rendersSomething(in: label.textDrawRect, of: save.image, over: raw),
                          "the saved image shows the text")
            XCTAssertEqual(save.undoState, editor.undoStateIdentity, "the save covers the committed label")
        }
    }

    func testEditorWindowOutputsIncludeALabelBeingReEdited() throws {
        try withDefaults(editorSettings) {
            let editor = makeEditor()
            let original = try label("Before", at: NSPoint(x: 80, y: 120), in: editor)
            let controller = DetachedEditorWindowController(windowlessFor: editor)
            editor.editTextAnnotation(original)
            try retype("After", in: editor)

            let save = try XCTUnwrap(controller.captureHistorySave())
            XCTAssertEqual(save.annotationData?.annotations.compactMap(\.text), ["After"],
                           "a label being re-edited must not vanish from Done or Save")
            XCTAssertTrue(editor.annotations.first === original)
        }
    }

    func testClosingAnEditorWithTextStillBeingTypedAsksToSave() throws {
        try withDefaults(editorSettings) {
            let editor = makeEditor()
            let controller = DetachedEditorWindowController(windowlessFor: editor)
            XCTAssertFalse(controller.closeNeedsConfirmation(), "an untouched editor closes without asking")

            try typeText("Unsaved", at: NSPoint(x: 80, y: 120), in: editor)
            XCTAssertTrue(controller.closeNeedsConfirmation(), "text in the box is an unsaved edit")
            XCTAssertEqual(texts(editor), ["Unsaved"], "and a label now, so Save & Close keeps it")
        }
    }

    func testClosingAnEditorDuringAReEditAsksToSave() throws {
        try withDefaults(editorSettings) {
            let editor = makeEditor()
            let original = try label("Saved", at: NSPoint(x: 80, y: 120), in: editor)
            let controller = DetachedEditorWindowController(windowlessFor: editor)

            editor.editTextAnnotation(original)
            XCTAssertFalse(controller.closeNeedsConfirmation(), "opening a label and leaving it is not an edit")
            XCTAssertTrue(editor.annotations.first === original, "and the label is back")

            editor.editTextAnnotation(original)
            try retype("Edited", in: editor)
            XCTAssertTrue(controller.closeNeedsConfirmation(), "a relabel still in the box is an unsaved edit")
            XCTAssertTrue(editor.annotations.first === original)
            XCTAssertEqual(texts(editor), ["Edited"])
        }
    }

    /// Whether any pixel inside `rect` (canvas points, bottom-left origin)
    /// differs between the two renders of the same canvas.
    private func rendersSomething(in rect: NSRect, of image: NSImage, over raw: NSImage) throws -> Bool {
        let drawn = try PixelGrid(image)
        let bare = try PixelGrid(raw)
        XCTAssertEqual(drawn.width, bare.width)
        XCTAssertEqual(drawn.height, bare.height)
        let scale = CGFloat(drawn.width) / image.size.width
        let area = rect.intersection(NSRect(origin: .zero, size: image.size))
        guard !area.isEmpty else { return false }
        for y in Int(((image.size.height - area.maxY) * scale).rounded(.down))..<Int(((image.size.height - area.minY) * scale).rounded(.up)) {
            for x in Int((area.minX * scale).rounded(.down))..<Int((area.maxX * scale).rounded(.up))
            where x < drawn.width && y < drawn.height && drawn.rgba(x, y) != bare.rgba(x, y) {
                return true
            }
        }
        return false
    }
}

/// Records each output request with the text labels on the canvas at that
/// moment, which is what the output would render.
@MainActor
final class OutputProbeDelegate: OverlayViewDelegate {
    weak var view: OverlayView?
    private(set) var requests: [(name: String, labels: [String])] = []
    private(set) var cancels = 0

    private func record(_ name: String) {
        let labels = view?.annotations.filter { $0.tool == .text }.compactMap(\.text) ?? []
        requests.append((name, labels))
    }

    func overlayViewDidConfirm() { record("copy") }
    func overlayViewDidRequestSave() { record("save") }
    func overlayViewDidRequestSaveAs() { record("saveAs") }
    func overlayViewDidRequestFileSave() { record("saveToFolder") }
    func overlayViewDidRequestPin() { record("pin") }
    func overlayViewDidRequestOCR() { record("ocr") }
    func overlayViewDidRequestUpload() { record("upload") }
    func overlayViewDidRequestShare(anchorView: NSView?) { record("share") }
    @available(macOS 14.0, *)
    func overlayViewDidRequestRemoveBackground() { record("removeBackground") }
    func overlayViewDidRequestDetach() { record("detach") }
    func overlayViewDidCancel() { cancels += 1 }

    func overlayViewDidFinishSelection(_ rect: NSRect) {}
    func overlayViewSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidRequestQuickSave() {}
    func overlayViewDidRequestEnterRecordingMode() {}
    func overlayViewDidRequestStartRecording(rect: NSRect) {}
    func overlayViewDidRequestStopRecording() {}
    func overlayViewDidRequestScrollCapture(rect: NSRect) {}
    func overlayViewDidRequestStopScrollCapture() {}
    func overlayViewDidRequestCancelScrollCapture() {}
    func overlayViewDidRequestToggleAutoScroll() {}
    func overlayViewDidRequestAccessibilityPermission() {}
    func overlayViewDidRequestInputMonitoringPermission() {}
    func overlayViewDidBeginSelection() {}
    func overlayViewRemoteSelectionDidChange(_ rect: NSRect) {}
    func overlayViewDidChangeSnapMode() {}
    func overlayViewRemoteSelectionDidFinish(_ rect: NSRect) {}
    func overlayViewDidRequestAddCapture() {}
}
