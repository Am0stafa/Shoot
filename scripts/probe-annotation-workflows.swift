import Cocoa
import PDFKit
import UniformTypeIdentifiers

/// Installed as main.swift only in the launcher's private source copy.
/// Drives the real editor with synthesized mouse events and renders its own
/// windows (never the screen) to PNGs in the probe's output folder:
///   Select tool + marquee, editing a pasted image past the canvas edge,
///   measure scale (draw reference, enter "90 mm", undo/redo), a .macshot
///   project round trip (save, reopen, save in place), text still being
///   typed (re-edit undo, close prompt), and the editor extras, see below.
@MainActor
final class AnnotationWorkflowsProbe: NSObject, NSApplicationDelegate {
    /// Inside the sandbox container, so the probe runs with the shipping entitlements.
    private let output: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("annotation-workflows-probe", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private var failures = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Every run starts with the settings macshot ships with.
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        UserDefaults.standard.set(false, forKey: "beautifyEnabled")
        UserDefaults.standard.set(0, forKey: "historySize")
        log("OUTPUT \(output.path)")
        Task { @MainActor in
            await run()
            for scenario in [runCoverScenario, runCanvasScenario, runRatioScenario, runCombineScenario] { await scenario() }
            log("DONE failures=\(failures)")
            NSApp.terminate(nil)
        }
    }

    // MARK: - Scenarios

    private func run() async {
        let image = makeImage()
        let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 120, y: 120), endPoint: NSPoint(x: 300, y: 260),
                               color: .systemRed, strokeWidth: 5)
        let rect = Annotation(tool: .rectangle, startPoint: NSPoint(x: 500, y: 300), endPoint: NSPoint(x: 760, y: 470),
                              color: .systemYellow, strokeWidth: 4)
        DetachedEditorWindowController.open(image: image, annotations: [arrow, rect])
        await pause(0.8)
        guard let (window, editor) = findEditor() else { return fail("editor did not open") }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await pause(0.3)
        snap(window, "01-editor-opened")

        // Select tool: first toolbar button, V shortcut, marquee on empty space.
        editor.handleToolbarAction(.tool(.select))
        await pause(0.2)
        check(editor.currentTool == .select, "select tool armed from toolbar")
        snap(window, "02-select-tool-armed")
        await drag(editor, from: NSPoint(x: 60, y: 40), to: NSPoint(x: 820, y: 500), steps: 8, release: false)
        snap(window, "03-marquee-dragging")
        await mouse(.leftMouseUp, editor, NSPoint(x: 820, y: 500))
        await pause(0.2)
        snap(window, "04-marquee-selected-both")
        check(editor.annotations.count == 2, "marquee drew nothing new")

        // Dragging a body with the Select tool moves it, never draws.
        await mouse(.leftMouseDown, editor, NSPoint(x: 600, y: 80)) // empty: clears selection
        await mouse(.leftMouseUp, editor, NSPoint(x: 600, y: 80))
        let before = arrow.startPoint
        await drag(editor, from: NSPoint(x: 210, y: 190), to: NSPoint(x: 260, y: 160), steps: 5)
        check(abs(arrow.startPoint.x - before.x - 50) < 1.5 && abs(arrow.startPoint.y - before.y + 30) < 1.5,
              "select tool moved the arrow (\(before) -> \(arrow.startPoint))")
        check(editor.annotations.count == 2, "moving drew nothing new")

        // Arrow keys nudge the selected arrow (real key events through the window).
        let beforeNudge = arrow.startPoint
        let depthBeforeNudge = editor.undoStack.count
        for (code, shift) in [(UInt16(124), false), (124, false), (126, true)] {
            let character = String(UnicodeScalar([124: 0xF703, 126: 0xF700][Int(code)]!)!)
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                          modifierFlags: shift ? [.shift, .function, .numericPad] : [.function, .numericPad],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: character, charactersIgnoringModifiers: character,
                                          isARepeat: false, keyCode: code) {
                NSApp.sendEvent(key)
                await pause(0.05)
            }
        }
        check(arrow.startPoint.x == beforeNudge.x + 2 && arrow.startPoint.y == beforeNudge.y + 10,
              "arrow keys nudged the selection (\(beforeNudge) -> \(arrow.startPoint))")
        check(editor.undoStack.count == depthBeforeNudge + 1, "the nudge run is one undo entry")
        check(rect.startPoint == NSPoint(x: 500, y: 300), "clicking empty space deselected the rectangle, so it stayed put")
        editor.undo()
        check(arrow.startPoint == beforeNudge, "one undo reverts the whole nudge run (\(arrow.startPoint))")
        let movedArrowStart = arrow.startPoint

        // A pasted image at the bottom: its lower handles sit in the margin.
        editor.addCaptureImage(makeImage(width: 320, height: 200, hue: 0.8))
        await pause(0.3)
        guard let stamp = editor.annotations.last, stamp.tool == .stamp else { return fail("no pasted image") }
        let canvas = editor.selectionRect
        log("canvas after paste: \(canvas) stamp: \(stamp.boundingRect) frame: \(editor.frame) bounds: \(editor.bounds)")
        snap(window, "05-pasted-image-handles-in-margin")
        // Bottom-left handle is at the canvas corner; grab it from just outside the image.
        let corner = NSPoint(x: stamp.boundingRect.minX, y: stamp.boundingRect.minY)
        check(!canvas.insetBy(dx: 0.5, dy: 0.5).contains(corner), "handle sits on/outside the canvas edge")
        let widthBefore = stamp.boundingRect.width
        // Scroll to the bottom, as a user would to reach the pasted image.
        if let scrollView = editor.enclosingScrollView {
            let clip = scrollView.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: -10_000),
                                                             size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
            await pause(0.2)
            snap(window, "05b-scrolled-to-bottom")
        }
        for probe in [NSPoint(x: corner.x - 2, y: corner.y - 2), NSPoint(x: 160, y: -10), NSPoint(x: 10, y: 10)] {
            let windowPoint = editor.convert(probe, to: nil)
            let hit = window.contentView?.hitTest(window.contentView!.convert(windowPoint, from: nil))
            log("hit \(probe) window \(windowPoint) -> \(hit.map { String(describing: type(of: $0)) } ?? "nil") interactive=\(editor.pointHitsAnnotationInteraction(probe))")
        }
        await drag(editor, from: NSPoint(x: corner.x - 2, y: corner.y - 2), to: NSPoint(x: corner.x - 2 + 60, y: corner.y - 2 + 40), steps: 6)
        await pause(0.2)
        check(abs(stamp.boundingRect.width - widthBefore) > 20,
              "resized from a handle outside the image (\(widthBefore) -> \(stamp.boundingRect.width))")
        snap(window, "06-pasted-image-resized-from-margin")

        // Drawing tool clicks in the margin draw nothing.
        editor.handleToolbarAction(.tool(.pencil))
        let count = editor.annotations.count
        await drag(editor, from: NSPoint(x: -20, y: canvas.midY), to: NSPoint(x: -30, y: canvas.midY + 50), steps: 4)
        check(editor.annotations.count == count, "pencil in the empty margin drew nothing")

        // Undo the resize, the canvas growth and the paste: the original image returns aligned.
        editor.undo(); editor.undo(); editor.undo()
        await pause(0.2)
        check(editor.annotations.count == 2, "paste undone")
        check(editor.selectionRect.size == NSSize(width: 900, height: 560), "canvas back to the image (\(editor.selectionRect))")
        check(arrow.startPoint == movedArrowStart, "arrow realigned after undoing canvas growth (\(arrow.startPoint))")
        snap(window, "07-after-undoing-paste")

        // Measure scale: no line selected -> popover offers to draw a reference.
        editor.handleToolbarAction(.tool(.measure))
        await pause(0.3)
        snap(window, "08-measure-options-set-scale")
        guard let scaleButton = find(NSButton.self, in: window.contentView!, where: { $0.tag == ToolOptionsRowView.measureScaleButtonTag })
        else { return fail("Set Scale button missing") }
        scaleButton.performClick(nil)
        await pause(0.6)
        snapPopover("09-scale-popover-no-reference")
        guard let drawReference = popoverButton(titled: L("Draw Reference Line")) else { return fail("no Draw Reference Line") }
        drawReference.performClick(nil)
        await pause(0.4)
        check(editor.isAwaitingMeasureReference, "waiting for a reference line")
        // A 300-point line; it should become "90 mm".
        await drag(editor, from: NSPoint(x: 100, y: 500), to: NSPoint(x: 400, y: 500), steps: 6)
        await pause(0.7)
        snapPopover("10-scale-popover-reference")
        guard let field = popoverView(NSTextField.self, where: { $0.isEditable }) else { return fail("no length field") }
        field.stringValue = "abc"
        popoverButton(titled: L("Set Scale"))?.performClick(nil)
        await pause(0.3)
        snapPopover("11-scale-popover-invalid-input")
        check(editor.measureCalibration == nil, "nonsense does not set a scale")
        field.stringValue = "90 mm"
        popoverButton(titled: L("Set Scale"))?.performClick(nil)
        await pause(0.4)
        check(editor.measureCalibration?.unit == MeasureUnit.millimeters, "scale set in mm")
        check(abs((editor.measureCalibration?.pointsPerUnit ?? 0) - 300.0 / 90) < 0.01, "3.33 points per mm")
        await drag(editor, from: NSPoint(x: 600, y: 120), to: NSPoint(x: 600, y: 270), steps: 5)  // 150 pt = 45 mm
        await drag(editor, from: NSPoint(x: 450, y: 60), to: NSPoint(x: 750, y: 220), steps: 5)  // diagonal
        await pause(0.3)
        let measures = editor.annotations.filter { $0.tool == .measure }
        check(measures.count == 3 && measures.allSatisfy { $0.measureCalibration != nil }, "every line carries the scale")
        snap(window, "12-measured-in-mm")

        // Show in inches.
        if let button = find(NSButton.self, in: window.contentView!, where: { $0.tag == ToolOptionsRowView.measureScaleButtonTag }) {
            button.performClick(nil)
            await pause(0.6)
            snapPopover("13-scale-popover-calibrated")
            if let popup = popoverView(NSPopUpButton.self, where: { $0.target != nil }) {
                popup.selectItem(at: MeasureUnit.allCases.firstIndex(of: .inches)!)
                _ = popup.target?.perform(popup.action, with: popup)
            }
            await pause(0.4)
        }
        check(editor.measureCalibration?.unit == MeasureUnit.inches, "shown in inches")
        snap(window, "14-measured-in-inches")

        editor.undo()  // back to mm
        check(editor.measureCalibration?.unit == MeasureUnit.millimeters, "undo returns to mm")
        editor.redo()
        check(editor.measureCalibration?.unit == MeasureUnit.inches, "redo returns to inches")

        // Project round trip.
        let projectURL = output.appendingPathComponent("Inspection Report.macshot")
        guard let raw = editor.captureSelectedRegionRaw(), let flat = editor.captureSelectedRegion() else {
            return fail("no raw image")
        }
        do {
            let snapshot = try MacshotProjectFile.Snapshot(
                rawImage: raw, flattenedImage: flat, annotations: editor.annotations.filter { $0.isMovable }.map { $0.clone() },
                editState: editor.captureEditState())
            let written = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                MacshotProjectFile.write(snapshot, to: projectURL) { result in
                    if case .failure(let error) = result { self.log("write error: \(error)") }
                    continuation.resume(returning: (try? result.get()) != nil)
                }
            }
            check(written, "project written")
        } catch { return fail("snapshot: \(error)") }
        let size = (try? projectURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        log("project size: \(size) bytes, type: \(String(describing: try? projectURL.resourceValues(forKeys: [.contentTypeKey]).contentType))")

        window.performClose(nil)  // dirty: a sheet asks
        await pause(0.6)
        snapSheet(window, "15-close-prompt")
        if let sheet = window.attachedSheet, let discard = find(NSButton.self, in: sheet.contentView!, where: { $0.title == L("Discard") }) {
            discard.performClick(nil)
        }
        await pause(0.6)

        guard let decoded = try? MacshotProjectFile.decode(contentsOf: projectURL) else { return fail("decode") }
        guard let contents = try? MacshotProjectFile.contents(of: decoded),
              case .editable(let rawImage, let annotations, let editState) = contents else {
            return fail("project did not reopen editable")
        }
        DetachedEditorWindowController.open(image: rawImage, annotations: annotations, editState: editState, projectURL: projectURL)
        await pause(0.8)
        guard let (reopened, reopenedEditor) = findEditor() else { return fail("reopened editor missing") }
        check(reopened.title == "Inspection Report", "window titled after the project (\(reopened.title))")
        check(reopened.representedURL == projectURL, "proxy icon points at the file")
        check(reopenedEditor.annotations.count == 5, "all annotations back (\(reopenedEditor.annotations.count))")
        check(reopenedEditor.measureCalibration?.unit == MeasureUnit.inches, "scale back")
        check(!reopened.isDocumentEdited, "fresh project is clean")
        reopenedEditor.handleToolbarAction(.tool(.measure))
        await pause(0.3)
        snap(reopened, "16-project-reopened")
        check(DetachedEditorWindowController.focusEditor(forProjectURL: projectURL), "second open focuses the same window")

        // Edit + Save Project writes in place without a panel.
        reopenedEditor.handleToolbarAction(.tool(.rectangle))
        await drag(reopenedEditor, from: NSPoint(x: 40, y: 40), to: NSPoint(x: 140, y: 100), steps: 4)
        await pause(0.2)
        check(reopened.isDocumentEdited, "edited project shows the dirty dot")
        let mtime = (try? projectURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        await pause(1.1)
        // The File menu's way, to the key window. There is none while the screen is locked.
        NSApp.sendAction(#selector(DetachedEditorWindowController.saveMacshotProject(_:)),
                         to: reopened.isKeyWindow ? nil : reopened.delegate, from: nil)
        await pause(1.5)
        let newMtime = (try? projectURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        check(newMtime > mtime, "Save Project (⇧⌘S) wrote the file in place")
        check(!reopened.isDocumentEdited, "clean after saving")
        check(reopened.attachedSheet == nil, "no save panel for a linked project")
        if let resaved = try? MacshotProjectFile.decode(contentsOf: projectURL),
           let contents = try? MacshotProjectFile.contents(of: resaved),
           case .editable(_, let anns, _) = contents {
            check(anns.count == 6, "saved file has the new rectangle (\(anns.count))")
        } else { fail("resaved project unreadable") }

        // Light toolbar appearance with the scale chip.
        UserDefaults.standard.set("light", forKey: "hudAppearance")
        NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
        reopenedEditor.handleToolbarAction(.tool(.measure))
        await pause(0.4)
        snap(reopened, "17-light-toolbar-measure")
        UserDefaults.standard.removeObject(forKey: "hudAppearance")
        NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
        reopened.close()
        await pause(0.3)
        await runOverlayScenario()
        await runTypedTextScenario()
    }

    /// Text still in the box is an edit: the close check commits it, and a
    /// re-edited label stays one object that a single undo returns.
    private func runTypedTextScenario() async {
        UserDefaults.standard.set(false, forKey: "doubleClickToCopy")
        UserDefaults.standard.set(false, forKey: "playCopySound")
        DetachedEditorWindowController.open(image: makeImage(width: 700, height: 420, hue: 0.33))
        await pause(0.8)
        guard let (window, editor) = findEditor() else { return fail("text editor did not open") }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await pause(0.3)

        editor.handleToolbarAction(.tool(.text))
        await mouse(.leftMouseDown, editor, NSPoint(x: 150, y: 300))
        await mouse(.leftMouseUp, editor, NSPoint(x: 150, y: 300))
        guard let box = editor.textEditView else { return fail("a click with the Text tool opens a box") }
        box.insertText("First label", replacementRange: NSRange(location: 0, length: 0))
        await pause(0.2)
        snap(window, "21-text-being-typed")
        window.performClose(nil)  // uncommitted typing: still asks
        await pause(0.6)
        check(window.attachedSheet != nil, "closing with text still in the box asks to save")
        snapSheet(window, "22-close-prompt-for-typing")
        sheetButton(window, L("Cancel"))?.performClick(nil)
        await pause(0.4)
        guard let label = editor.annotations.first(where: { $0.tool == .text }) else { return fail("typing became a label") }
        check(label.text == "First label", "the label kept what was typed")

        // Re-edit with a double-click, change the wording, close again.
        let inside = NSPoint(x: label.textDrawRect.midX, y: label.textDrawRect.midY)
        await mouse(.leftMouseDown, editor, inside)
        await mouse(.leftMouseUp, editor, inside)
        await mouse(.leftMouseDown, editor, inside, clickCount: 2)
        await mouse(.leftMouseUp, editor, inside, clickCount: 2)
        await pause(0.2)
        guard let reEdit = editor.textEditView else { return fail("double-click re-edits the label") }
        check(!editor.annotations.contains { $0 === label }, "the label leaves the canvas while it is edited")
        reEdit.insertText("Edited label", replacementRange: NSRange(location: 0, length: (reEdit.string as NSString).length))
        snap(window, "23-label-being-re-edited")
        window.performClose(nil)
        await pause(0.6)
        check(window.attachedSheet != nil, "closing during a re-edit asks to save")
        sheetButton(window, L("Cancel"))?.performClick(nil)
        await pause(0.4)
        check(editor.annotations.filter { $0.tool == .text }.count == 1, "one label, not old and new stacked")
        check(label.text == "Edited label", "the same label holds the new wording")
        editor.undo()
        check(label.text == "First label" && editor.annotations.contains { $0 === label },
              "one undo returns the previous wording (\(label.text ?? "nil"))")
        snap(window, "24-re-edit-undone")

        window.performClose(nil)
        await pause(0.6)
        sheetButton(window, L("Discard"))?.performClick(nil)
        await pause(0.6)
        check(!window.isVisible, "Discard closes the editor")
    }

    private func sheetButton(_ window: NSWindow, _ title: String) -> NSButton? {
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { return nil }
        return find(NSButton.self, in: content, where: { $0.title == title })
    }

    /// The capture overlay hosts the same canvas without a scroll view:
    /// toolbars and popovers live inside the view itself.
    private func runOverlayScenario() async {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Overlay probe"
        window.isReleasedWhenClosed = false
        let overlay = OverlayView(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        window.contentView = overlay
        overlay.screenshotImage = makeImage(width: 1100, height: 720, hue: 0.1)
        window.makeKeyAndOrderFront(nil)
        overlay.applySelection(NSRect(x: 150, y: 220, width: 760, height: 420))
        overlay.rebuildToolbarLayout()
        await pause(0.4)
        overlay.handleToolbarAction(.tool(.select))
        overlay.rebuildToolbarLayout()
        await pause(0.2)
        snap(window, "18-overlay-select-tool")

        // A line drawn past the selection's top edge: its end handle sits outside.
        overlay.handleToolbarAction(.tool(.line))
        await drag(overlay, from: NSPoint(x: 300, y: 500), to: NSPoint(x: 500, y: 630), steps: 5)
        let line = overlay.annotations.last
        check(line?.tool == .line, "line drawn in overlay")
        overlay.handleToolbarAction(.tool(.select))
        await mouse(.leftMouseDown, overlay, NSPoint(x: 400, y: 565))
        await mouse(.leftMouseUp, overlay, NSPoint(x: 400, y: 565))
        await pause(0.2)
        let count = overlay.annotations.count
        // Outside the selection on empty screen: nothing happens.
        await drag(overlay, from: NSPoint(x: 60, y: 60), to: NSPoint(x: 120, y: 120), steps: 3)
        check(overlay.annotations.count == count, "outside the selection draws nothing")

        overlay.handleToolbarAction(.tool(.measure))
        overlay.rebuildToolbarLayout()
        await pause(0.3)
        await drag(overlay, from: NSPoint(x: 200, y: 300), to: NSPoint(x: 500, y: 300), steps: 5)
        if let measure = overlay.annotations.last, measure.tool == .measure {
            overlay.showMeasureScalePopover(reference: measure, anchorView: nil)
            await pause(0.6)
            snapPopover("19-overlay-scale-popover")
            if let field = popoverView(NSTextField.self, where: { $0.isEditable }) {
                field.stringValue = "6' 2\""
                popoverButton(titled: L("Set Scale"))?.performClick(nil)
            }
            await pause(0.4)
            check(overlay.measureCalibration?.unit == .feet, "feet and inches set a scale in feet")
        } else { fail("overlay measure missing") }
        snap(window, "20-overlay-measured")
        window.close()
    }

    // MARK: - Helpers

    private func findEditor() -> (NSWindow, EditorView)? {
        for window in NSApp.windows.reversed() where window.isVisible {
            if let view = find(EditorView.self, in: window.contentView ?? NSView(), where: { _ in true }) {
                return (window, view)
            }
        }
        return nil
    }

    private func find<T: NSView>(_ type: T.Type, in root: NSView, where predicate: (T) -> Bool) -> T? {
        if let match = root as? T, predicate(match) { return match }
        for sub in root.subviews {
            if let found = find(type, in: sub, where: predicate) { return found }
        }
        return nil
    }

    private var popoverWindows: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
    }

    private func popoverView<T: NSView>(_ type: T.Type, where predicate: (T) -> Bool) -> T? {
        for window in popoverWindows {
            if let root = window.contentView, let found = find(type, in: root, where: predicate) { return found }
        }
        return nil
    }

    private func popoverButton(titled title: String) -> NSButton? {
        popoverView(NSButton.self, where: { $0.title == title })
    }

    private func mouseEvent(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint, clickCount: Int = 1,
                            flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        guard let window = view.window else { return nil }
        return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags,
                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: clickCount, pressure: 1)
    }

    private func mouse(_ type: NSEvent.EventType, _ view: NSView, _ canvasPoint: NSPoint, clickCount: Int = 1,
                       flags: NSEvent.ModifierFlags = []) async {
        guard let event = mouseEvent(type, view, canvasPoint, clickCount: clickCount, flags: flags) else { return }
        if clickCount > 1 {
            // Through the queue: double-click handling reads NSApp.currentEvent,
            // which sendEvent doesn't set.
            NSApp.postEvent(event, atStart: false)
        } else {
            NSApp.sendEvent(event)
        }
        await pause(0.03)
    }

    private func drag(_ view: NSView, from: NSPoint, to: NSPoint, steps: Int, release: Bool = true,
                      flags: NSEvent.ModifierFlags = []) async {
        await mouse(.leftMouseDown, view, from, flags: flags)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            await mouse(.leftMouseDragged, view, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), flags: flags)
        }
        if release { await mouse(.leftMouseUp, view, to, flags: flags) }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// `background` is for a view that is drawn over a window of the system.
    private func write(_ view: NSView, _ name: String, on background: NSColor? = nil) {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let background {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                background.setFill()
                view.bounds.fill(using: .destinationOver)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let url = output.appendingPathComponent(name + ".png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        log("SNAP \(url.path)")
    }

    private func snap(_ window: NSWindow, _ name: String) {
        window.displayIfNeeded()
        if let content = window.contentView { write(content, name) }
    }

    private func snapPopover(_ name: String) {
        guard let window = popoverWindows.last, let content = window.contentView else { return log("no popover for \(name)") }
        write(content.superview ?? content, name)
    }

    private func snapSheet(_ window: NSWindow, _ name: String) {
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { return log("no sheet for \(name)") }
        write(content.superview ?? content, name)
    }

    private func check(_ condition: Bool, _ message: String) {
        if condition { log("PASS \(message)") } else { fail(message) }
    }

    private func fail(_ message: String) {
        failures += 1
        log("FAIL \(message)")
    }

    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private func makeImage(width: Int = 900, height: Int = 560, hue: CGFloat = 0.58) -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let base = NSColor(hue: hue, saturation: 0.45, brightness: 0.35, alpha: 1)
        context.setFillColor(base.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor(hue: hue, saturation: 0.3, brightness: 0.8, alpha: 1).cgColor)
        for i in 0..<6 {
            context.fill(CGRect(x: 30 + i * width / 7, y: height / 3, width: width / 9, height: height / 3))
        }
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width, height: height))
    }
}

// MARK: - Editor extras

/// Censors and spotlights with round corners, a cover that leaves nothing there, a resized picture,
/// a moved area, copies made with Option, a locked ratio, captures combined into one, and a PDF
/// with its text.
extension AnnotationWorkflowsProbe {

    private func runCoverScenario() async {
        DetachedEditorWindowController.open(image: makePage())
        await pause(0.8)
        guard let (window, editor) = findEditor() else { return fail("the page did not open") }
        window.makeKeyAndOrderFront(nil)
        editor.handleToolbarAction(.tool(.pixelate))
        for look in [Look.light, .custom, .dark] {
            show(look)
            await pause(0.3)
            snap(window, "25-censor-options-\(look)")
        }
        let size = window.contentLayoutRect.size
        window.setContentSize(NSSize(width: 800, height: size.height))
        await pause(0.3)
        for look in [Look.custom, .light, .dark] {
            show(look)
            await pause(0.3)
            snap(window, "26-censor-options-in-two-lines-\(look)")
        }
        window.setContentSize(size)
        await pause(0.3)

        func setRadius(_ radius: Double) {
            guard let slider = find(NSSlider.self, in: window.contentView!, where: {
                $0.maxValue == Double(Annotation.maximumCornerRadius) && $0.action == Selector(("cornerRadiusChanged:"))
            }) else { return fail("no corner radius slider") }
            slider.doubleValue = radius
            slider.sendAction(slider.action, to: slider.target)
        }
        func choose(_ mode: CensorMode) {
            guard let modes = find(NSSegmentedControl.self, in: window.contentView!, where: {
                $0.action == Selector(("censorModeChanged:"))
            }) else { return fail("no censor styles") }
            modes.selectSegment(withTag: mode.rawValue)
            modes.sendAction(modes.action, to: modes.target)
        }

        setRadius(18)
        await drag(editor, from: NSPoint(x: 50, y: 400), to: NSPoint(x: 450, y: 446), steps: 6)
        await pause(0.3)
        check(editor.annotations.last?.rectCornerRadius == 18, "a censor gets the chosen corners")
        snap(window, "27-round-censor")
        setRadius(0)
        choose(.pixelate)
        await drag(editor, from: NSPoint(x: 50, y: 220), to: NSPoint(x: 450, y: 266), steps: 6)
        choose(.transparent)
        await drag(editor, from: NSPoint(x: 50, y: 340), to: NSPoint(x: 450, y: 386), steps: 6)
        await pause(0.3)
        snap(window, "28-see-through-censor")
        // Last: a drag that begins inside a spotlight moves it.
        editor.handleToolbarAction(.tool(.highlight))
        setRadius(30)
        await drag(editor, from: NSPoint(x: 40, y: 160), to: NSPoint(x: 520, y: 520), steps: 6)
        await pause(0.3)
        snap(window, "29-round-spotlight")
        guard let controller = window.delegate as? DetachedEditorWindowController,
              let picture = controller.captureHistorySave()?.image else { return fail("the page gives no output") }
        write(picture, "30-output-with-a-hole")
        check(alpha(of: picture, at: NSPoint(x: 250, y: 363)) == 0, "nothing is left under the see-through censor")
        check(alpha(of: picture, at: NSPoint(x: 250, y: 423)) == 1, "the solid one covers")
        await checkPDF(of: picture, covers: editor.faintCovers(on: picture))
        await runSaveScenario(picture, covers: editor.faintCovers(on: picture))

        editor.handleToolbarAction(.beautify)
        await pause(0.3)
        guard let toggle = find(NSButton.self, in: window.contentView!, where: {
            $0.action == Selector(("beautifyToggleChanged:"))
        }) else { return fail("no switch for Beautify") }
        toggle.setNextState()
        toggle.sendAction(toggle.action, to: toggle.target)
        for (segment, frame) in ["window", "rounded"].enumerated() {
            guard let frames = find(NSSegmentedControl.self, in: window.contentView!, where: {
                $0.action == Selector(("beautifyModeChanged:"))
            }) else { return fail("no frames for Beautify") }
            frames.selectedSegment = segment
            frames.sendAction(frames.action, to: frames.target)
            await pause(1)
            snap(window, "31-see-through-censor-in-beautify-\(frame)")
            guard let framed = controller.captureHistorySave()?.image else { return fail("no output with Beautify") }
            write(framed, "32-output-in-beautify-\(frame)")
            // The window has a body of its own, a light gray one.
            let padding = editor.beautifyConfig.padding
            let behind = color(of: framed, at: NSPoint(x: 250 + padding, y: 363 + padding))
            check(behind?.alphaComponent == 1 && (behind!.saturationComponent > 0.1) == (frame == "rounded"),
                  "the see-through censor shows what Beautify has behind it (\(frame))")
        }
        editor.setBeautifyEnabled(false)
        window.close()
    }

    /// What can be selected in a PDF, read by the text service of this app.
    private func checkPDF(of picture: NSImage, covers: [CGRect]) async {
        guard var output = try? ImageEncoder.PreparedImage(picture) else { return fail("no picture for a PDF") }
        output.format = .pdf
        guard let pixels = try? output.pixelsForEncoding() else { return fail("no pixels for a PDF") }
        // After an update macOS prepares its text model for up to a minute.
        let isAccurate = await withCheckedContinuation { continuation in
            VisionOCR.readText(in: pixels, waitsForAccurateModel: true) { result in
                continuation.resume(returning: (try? result.get())?.isAccurate == true)
            }
        }
        guard isAccurate else { return log("SKIP the text of a PDF: the accurate text model doesn't answer") }
        let read = await PDFImage.read(output, outside: covers).text.value
        check(read.isComplete, "all of the picture's text is read for a PDF")
        guard let data = output.encode(words: read.words) else { return fail("no PDF") }
        try? data.write(to: self.output.appendingPathComponent("33-page.pdf"))
        let text = PDFDocument(data: data)?.string ?? ""
        log("text of the PDF: \(text.split(separator: "\n"))")
        check(text.contains("Rivertown") && text.contains("Flour"), "the text of a PDF can be selected")
        check(!["4111", "anna", "182"].contains { text.contains($0) }, "but not what is covered")
    }

    /// The panel itself is drawn by another process; its options are ours.
    private func runSaveScenario(_ picture: NSImage, covers: [CGRect]) async {
        ImageSaveService.showSavePanel(for: picture, suggestedName: "Invoice", faintCovers: covers)
        await pause(1.5)
        guard let panel = NSApp.windows.compactMap({ $0 as? NSSavePanel }).first,
              let options = panel.accessoryView as? SaveOptionsView else { return fail("no save panel") }
        await options.measuring?.value
        write(options, "34-save-options", on: .windowBackgroundColor)
        for (title, name) in [("PDF", "Invoice.pdf"), ("JPEG", "Invoice.jpg"), ("PNG", "Invoice.png")] {
            options.formats.selectItem(withTitle: title)
            options.formats.sendAction(options.formats.action, to: options.formats.target)
            await options.measuring?.value
            await pause(0.5)
            log("\(title): the panel's name is \(panel.nameFieldStringValue), its file \(panel.url?.lastPathComponent ?? "nil")")
            check((panel.nameFieldStringValue as NSString).pathExtension.prefix(2) == (name as NSString).pathExtension.prefix(2),
                  "the name in the panel follows \(title)")
            write(options, "35-save-options-\(title.lowercased())", on: .windowBackgroundColor)
        }
        options.sizes.selectItem(at: 2)
        options.sizes.sendAction(options.sizes.action, to: options.sizes.target)
        await pause(0.3)
        write(options, "36-save-options-custom-size", on: .windowBackgroundColor)
        panel.cancel(nil)
        await pause(0.5)
    }

    private func runCanvasScenario() async {
        DetachedEditorWindowController.open(image: makePage())
        await pause(0.8)
        guard let (window, editor) = findEditor() else { return fail("the page did not open again") }
        window.makeKeyAndOrderFront(nil)
        guard let sizeButton = find(NSButton.self, in: window.contentView!, where: { $0.toolTip == L("Resize Image") })
        else { return fail("no size in the top bar") }
        for look in [Look.light, .custom, .dark] {
            show(look)
            sizeButton.performClick(nil)
            await pause(0.6)
            snapPopover("37-resize-\(look)")
            if look != .dark { PopoverHelper.dismiss() }
            await pause(0.4)
        }
        guard let resize = popoverView(ResizeImagePopoverView.self, where: { _ in true }) else { return fail("no resize popover") }
        resize.percentField.stringValue = "50"
        resize.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: resize.percentField))
        await pause(0.2)
        snapPopover("38-resize-to-half")
        resize.resizeButton.performClick(nil)
        await pause(0.5)
        check(editor.pictureSize == PictureSize(width: 900, height: 560), "half the size (\(String(describing: editor.pictureSize)))")
        snap(window, "39-resized")
        editor.undo()
        await pause(0.3)
        check(editor.pictureSize == PictureSize(width: 1800, height: 1120), "one undo returns the size")

        // Move Area: a frame, then the pixels in it.
        editor.handleToolbarAction(.tool(.moveArea))
        await drag(editor, from: NSPoint(x: 50, y: 460), to: NSPoint(x: 460, y: 506), steps: 6)
        await pause(0.2)
        snap(window, "40-area-marked")
        let steps = editor.undoStack.count
        await drag(editor, from: NSPoint(x: 200, y: 483), to: NSPoint(x: 560, y: 100), steps: 8)
        await pause(0.3)
        check(editor.undoStack.count == steps + 1, "moving the area is one step")
        snap(window, "41-area-moved")

        // Option makes a copy of what is dragged.
        editor.handleToolbarAction(.tool(.select))
        let count = editor.annotations.count
        await drag(editor, from: NSPoint(x: 560, y: 100), to: NSPoint(x: 560, y: 40), steps: 6, release: false, flags: .option)
        snap(window, "42-copy-being-dragged")
        await mouse(.leftMouseUp, editor, NSPoint(x: 560, y: 40), flags: .option)
        await pause(0.2)
        check(editor.annotations.count == count + 1, "an Option-drag leaves a copy")

        // The style of a selected label, and of the next one.
        editor.handleToolbarAction(.tool(.text))
        await click(editor, NSPoint(x: 560, y: 420))
        editor.textEditView?.insertText("Selected", replacementRange: NSRange(location: 0, length: 0))
        editor.commitTextFieldIfNeeded()
        editor.handleToolbarAction(.tool(.select))
        await click(editor, NSPoint(x: 590, y: 410))
        await pause(0.3)
        for look in [Look.light, .custom, .dark] {
            show(look)
            await pause(0.2)
            snap(window, "43-options-of-a-label-\(look)")
        }
        if let bold = window.contentView.flatMap({ find(NSButton.self, in: $0, where: { $0.tag == 980 }) }) {
            bold.performClick(nil)
        } else { fail("no options for a selected label") }
        editor.handleToolbarAction(.tool(.text))
        await click(editor, NSPoint(x: 560, y: 340))
        editor.textEditView?.insertText("Next", replacementRange: NSRange(location: 0, length: 0))
        editor.commitTextFieldIfNeeded()
        await pause(0.2)
        check(editor.annotations.last?.isBold == true, "the next label starts like the one styled last")
        snap(window, "44-next-label")
        window.close()
    }

    /// A locked ratio while the first selection is dragged, and afterwards.
    private func runRatioScenario() async {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1000, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        for look in [Look.light, .custom, .dark] {
            show(look)
            let overlay = OverlayView(frame: NSRect(x: 0, y: 0, width: 1000, height: 640))
            window.contentView = overlay
            overlay.screenshotImage = makeImage(width: 1000, height: 640, hue: 0.6)
            window.makeKeyAndOrderFront(nil)
            overlay.setPreSelectionPreset(.ratio(16.0 / 9))
            await drag(overlay, from: NSPoint(x: 200, y: 520), to: NSPoint(x: 700, y: 260), steps: 6, release: false)
            await pause(0.2)
            snap(window, "45-ratio-while-selecting-\(look)")
            await mouse(.leftMouseUp, overlay, NSPoint(x: 700, y: 260))
            await pause(0.3)
            snap(window, "46-ratio-of-the-selection-\(look)")
            let selection = overlay.selectionRect
            check(abs(selection.width / selection.height - 16.0 / 9) < 0.02, "the selection keeps the ratio (\(selection))")
        }
        window.close()
    }

    /// Captures marked in the history panel become one picture.
    private func runCombineScenario() async {
        UserDefaults.standard.set(10, forKey: "historySize")
        let history = ScreenshotHistory.shared
        for picture in [makeImage(width: 420, height: 300, hue: 0.02), makePage(), makeImage(width: 640, height: 400, hue: 0.4)] {
            _ = history.add(image: picture)
        }
        await history.waitUntilIdle()
        let panel = HistoryOverlayController()
        panel.show()
        await pause(1)
        func panelView() -> NSView? {
            for window in NSApp.windows where window.isVisible {
                if let view = find(NSView.self, in: window.contentView ?? NSView(), where: {
                    String(describing: type(of: $0)) == "HistoryPanelView"
                }) { return view }
            }
            return nil
        }
        guard let cards = panelView() else { return fail("no history panel") }
        write(cards, "47-history-panel")
        // To the view itself. The window of an app that isn't active, as while the screen is
        // locked, takes a plain click only to come forward.
        func press(_ point: NSPoint, flags: NSEvent.ModifierFlags = []) {
            if let down = mouseEvent(.leftMouseDown, cards, point, flags: flags) { cards.mouseDown(with: down) }
            if let up = mouseEvent(.leftMouseUp, cards, point, flags: flags) { cards.mouseUp(with: up) }
        }
        // The cards are 200 points wide with 14 between them.
        press(NSPoint(x: 338, y: 138), flags: .command)
        press(NSPoint(x: 124, y: 138))
        press(NSPoint(x: 552, y: 138))
        await pause(0.3)
        write(cards, "48-captures-marked")
        guard let combine = find(NSButton.self, in: cards, where: { $0.title == String(format: L("Combine %d..."), 3) })
        else { return fail("the marked captures can't be combined") }
        combine.performClick(nil)
        await pause(1)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == L("Combine Captures") }),
              let view = window.contentView as? CombineView else { return fail("no combine window") }
        await view.loading?.value
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: name)
            await pause(0.3)
            write(view.superview ?? view, "49-combine-\(name == .aqua ? "light" : "dark")")
        }
        view.arrangement.selectedSegment = 2
        view.arrangement.sendAction(view.arrangement.action, to: view.arrangement.target)
        view.background.selectItem(at: 2)
        view.background.sendAction(view.background.action, to: view.background.target)
        await pause(0.4)
        write(view.superview ?? view, "50-combine-grid-in-beautify")
        view.openButton.performClick(nil)
        await view.rendering?.value
        await pause(1)
        guard let (combined, editor) = findEditor() else { return fail("the combined picture did not open") }
        check(!window.isVisible, "the combine window is gone")
        check(editor.pictureSize != nil && editor.annotations.isEmpty, "one picture (\(String(describing: editor.pictureSize)))")
        snap(combined, "51-combined")
        combined.close()
        history.clear()
        await history.waitUntilIdle()
        UserDefaults.standard.set(0, forKey: "historySize")
    }

    // MARK: Helpers

    private enum Look: String { case dark, light, custom }

    private func show(_ look: Look) {
        ToolbarLayout.resetColors()
        UserDefaults.standard.set(look == .light ? "light" : "dark", forKey: "hudAppearance")
        if look == .custom {
            ToolbarLayout.saveBgColor(NSColor(srgbRed: 0.97, green: 0.91, blue: 0.78, alpha: 1))
            ToolbarLayout.saveIconColor(NSColor(srgbRed: 0.24, green: 0.16, blue: 0.05, alpha: 1))
            ToolbarLayout.saveAccentColor(NSColor(srgbRed: 0.76, green: 0.25, blue: 0.05, alpha: 1))
        }
        NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
    }

    private func click(_ view: NSView, _ point: NSPoint, flags: NSEvent.ModifierFlags = []) async {
        await mouse(.leftMouseDown, view, point, flags: flags)
        await mouse(.leftMouseUp, view, point, flags: flags)
    }

    private func write(_ picture: NSImage, _ name: String) {
        guard let pixels = picture.backingCGImage else { return fail("\(name) has no pixels") }
        let url = output.appendingPathComponent(name + ".png")
        try? NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:])?.write(to: url)
        log("SNAP \(url.path)")
    }

    private func alpha(of picture: NSImage, at point: NSPoint) -> CGFloat? {
        color(of: picture, at: point)?.alphaComponent
    }

    private func color(of picture: NSImage, at point: NSPoint) -> NSColor? {
        guard let pixels = picture.backingCGImage else { return nil }
        let scale = CGFloat(pixels.width) / picture.size.width
        return NSBitmapImageRep(cgImage: pixels).colorAt(x: Int(point.x * scale), y: pixels.height - 1 - Int(point.y * scale))
    }

    /// Text that can be read, at two pixels per point.
    private func makePage(width: Int = 900, height: Int = 560) -> NSImage {
        let context = CGContext(data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in ["Invoice for Rivertown Bakery", "Card 4111 1111 1111 1111", "Email anna@example.com",
                              "Flour, sugar and butter", "Total 182.40 euros", "Thank you for your order"].enumerated() {
            NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: 60, y: height - 90 - index * 60))
        }
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width, height: height))
    }
}

let probeApplication = NSApplication.shared
let probeDelegate = MainActor.assumeIsolated { AnnotationWorkflowsProbe() }
probeApplication.delegate = probeDelegate
probeApplication.setActivationPolicy(.regular)
probeApplication.run()
withExtendedLifetime(probeDelegate) {}
