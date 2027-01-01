import Cocoa
import XCTest

/// Moving the tool strip and the action strip by their grips: where a strip
/// can go, that its options row goes with it, and that nothing else happens.
@MainActor
final class ToolbarDraggingTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 800, height: 600)
    private let tools = NSSize(width: 200, height: 40)
    private let options = NSSize(width: 400, height: 36)

    // MARK: - Placement

    func testTheToolStripGoesToTheEdgesAndItsOptionsStayOnScreen() {
        let corner = ToolbarPlacement.group(barAt: NSPoint(x: -200, y: -200), barSize: tools,
                                            optionsSize: options, bounds: screen)
        XCTAssertEqual(corner.bar, NSRect(x: 4, y: 4, width: 200, height: 40))
        XCTAssertEqual(corner.options, NSRect(x: 4, y: 46, width: 400, height: 36),
                       "no room below the strip, so the options go above it")
        XCTAssertTrue(corner.optionsAbove)

        let middle = ToolbarPlacement.group(barAt: NSPoint(x: 300, y: 340), barSize: tools,
                                            optionsSize: options, bounds: screen)
        XCTAssertEqual(middle.bar, NSRect(x: 300, y: 300, width: 200, height: 40))
        XCTAssertEqual(middle.options, NSRect(x: 200, y: 262, width: 400, height: 36))
        XCTAssertFalse(middle.optionsAbove)
    }

    func testTheEditorsOptionsGoBelowTheStripAtTheTop() {
        let top = ToolbarPlacement.group(barAt: NSPoint(x: 1000, y: 1000), barSize: tools,
                                         optionsSize: options, optionsAbove: true, bounds: screen)
        XCTAssertEqual(top.bar, NSRect(x: 596, y: 556, width: 200, height: 40))
        XCTAssertEqual(top.options, NSRect(x: 396, y: 518, width: 400, height: 36))
        XCTAssertFalse(top.optionsAbove)
    }

    func testNothingGoesUnderTheNotch() {
        // A display left of the main one, in its own coordinates.
        let display = NSRect(x: -800, y: 0, width: 800, height: 600)
        let notch = NSRect(x: -450, y: 570, width: 100, height: 30)
        let actions = ToolbarPlacement.group(barAt: NSPoint(x: -420, y: 650), barSize: NSSize(width: 40, height: 100),
                                             bounds: display, obstructions: [notch])
        XCTAssertEqual(actions.bar, NSRect(x: -420, y: 466, width: 40, height: 100))

        // Below the notch there is no room above the strip for its options.
        let bar = ToolbarPlacement.group(barAt: NSPoint(x: -500, y: 650), barSize: tools, optionsSize: options,
                                         optionsAbove: true, bounds: display, obstructions: [notch])
        XCTAssertEqual(bar.bar.maxY, 566)
        XCTAssertFalse(bar.optionsAbove)
        XCTAssertFalse(bar.options.intersects(notch))

        // The menu bar's corners are free.
        let beside = ToolbarPlacement.group(barAt: NSPoint(x: -790, y: 650), barSize: tools,
                                            bounds: display, obstructions: [notch])
        XCTAssertEqual(beside.bar.maxY, 596)
    }

    func testAStripTallerThanItsWindowKeepsTheGripInside() {
        let strip = ToolbarPlacement.group(barAt: NSPoint(x: 100, y: 20), barSize: NSSize(width: 40, height: 500),
                                           bounds: NSRect(x: 0, y: 0, width: 300, height: 200))
        XCTAssertEqual(strip.bar.maxY, 196)
    }

    func testAStripKeepsItsDistanceToTheNearestEdgeOfTheEditorWindow() {
        let old = NSSize(width: 900, height: 600), new = NSSize(width: 1100, height: 700)
        func moved(_ topLeft: NSPoint) -> NSPoint {
            let place = ToolbarPlacement.topLeft(topLeft, barSize: NSSize(width: 40, height: 40),
                                                 afterResizing: old, to: new)
            return NSPoint(x: place.x - topLeft.x, y: place.y - topLeft.y)
        }
        XCTAssertEqual(moved(NSPoint(x: 10, y: 60)), .zero)
        XCTAssertEqual(moved(NSPoint(x: 430, y: 320)), NSPoint(x: 100, y: 50))
        XCTAssertEqual(moved(NSPoint(x: 850, y: 590)), NSPoint(x: 200, y: 100))
    }

    func testTooltipsTakeTheSideOfTheStripWithRoom() {
        let tip = NSSize(width: 80, height: 20)
        func frame(item: NSRect, strip: NSRect, isVertical: Bool, obstructions: [NSRect] = []) -> NSRect {
            ToolbarPlacement.tooltipFrame(size: tip, item: item, strip: strip, isVertical: isVertical,
                                          bounds: screen, obstructions: obstructions)
        }
        let button = NSRect(x: 310, y: 304, width: 32, height: 32)
        let bar = NSRect(x: 300, y: 262, width: 200, height: 78)
        XCTAssertEqual(frame(item: button, strip: bar, isVertical: false).origin, NSPoint(x: 286, y: 344))
        let notch = NSRect(x: 280, y: 350, width: 100, height: 30)
        XCTAssertEqual(frame(item: button, strip: bar, isVertical: false, obstructions: [notch]).maxY, 258)

        let top = NSRect(x: 300, y: 556, width: 200, height: 40)
        XCTAssertEqual(frame(item: button, strip: top, isVertical: false).maxY, 552, "no room above")

        let side = NSRect(x: 400, y: 200, width: 40, height: 200)
        XCTAssertEqual(frame(item: side.insetBy(dx: 4, dy: 84), strip: side, isVertical: true),
                       NSRect(x: 318, y: 290, width: 80, height: 20))
        let left = side.offsetBy(dx: -396, dy: 0)
        XCTAssertEqual(frame(item: left.insetBy(dx: 4, dy: 84), strip: left, isVertical: true).minX, 46,
                       "the strip is at the left edge")
    }

    // MARK: - The grip

    func testBothGripsAreSeparateFromButtonsAndSurviveRebuilds() {
        for orientation in [ToolbarStripView.Orientation.horizontal, .vertical] {
            let parent = NSView(frame: screen)
            let strip = ToolbarStripView(orientation: orientation)
            parent.addSubview(strip)
            let buttons = [ToolbarButton(action: .copy, sfSymbol: "doc.on.doc", tooltip: "Copy")]
            strip.setButtons(buttons)
            strip.passesThrough = true // Editor gaps must still let the grip receive events.
            let center = NSPoint(x: strip.dragHandle.frame.midX, y: strip.dragHandle.frame.midY)
            XCTAssertTrue(strip.hitTest(center) === strip.dragHandle)
            XCTAssertFalse(strip.dragHandle.frame.intersects(strip.buttonViews[0].frame))
            strip.setButtons(buttons + buttons)
            XCTAssertTrue(strip.dragHandle.superview === strip)
            XCTAssertFalse(strip.dragHandle.frame.intersects(strip.buttonViews[0].frame))
        }
    }

    func testGripDragIsStableWhenTheHandleMovesAndDoubleClickResets() {
        let grip = ToolbarDragHandleView()
        var began = 0, reset = 0
        var points: [NSPoint] = []
        grip.onBegin = { began += 1 }
        grip.onDrag = { start, current in
            XCTAssertEqual(start, NSPoint(x: 100, y: 100))
            points.append(current)
        }
        grip.onReset = { reset += 1 }
        grip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 100, y: 100)))
        XCTAssertEqual(grip.cursor, .closedHand)
        grip.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 120, y: 130)))
        grip.frame.origin = NSPoint(x: 20, y: 30)
        grip.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 140, y: 160)))
        grip.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 140, y: 160)))
        XCTAssertEqual(grip.cursor, .openHand)
        grip.mouseDragged(with: mouse(.leftMouseDragged, .zero))
        grip.mouseDown(with: mouse(.leftMouseDown, .zero, clicks: 2))
        XCTAssertEqual(began, 1)
        XCTAssertEqual(reset, 1)
        XCTAssertEqual(points, [NSPoint(x: 120, y: 130), NSPoint(x: 140, y: 160)])
    }

    func testAShakyClickDoesNotMoveTheStrip() {
        let grip = ToolbarDragHandleView()
        grip.onBegin = { XCTFail("moved") }
        grip.onDrag = { _, _ in XCTFail("moved") }
        grip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 100, y: 100)))
        grip.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 102, y: 101)))
        grip.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 102, y: 101)))
    }

    // MARK: - In the overlay

    func testBothStripsGoWhereTheyAreDraggedWithTheSelectionAtEveryEdge() throws {
        try withDefaults(toolDefaults) {
            for selection in selectionsAtEveryEdge {
                let view = makeOverlay(selection: selection)
                for target in [NSPoint(x: -300, y: -300), NSPoint(x: 900, y: 900), NSPoint(x: -300, y: 900),
                               NSPoint(x: 900, y: -300), NSPoint(x: 400, y: 300)] {
                    for orientation in [ToolbarStripView.Orientation.horizontal, .vertical] {
                        try drag(orientation, in: view, to: target)
                        let strip = try strip(orientation, in: view)
                        let row = try XCTUnwrap(optionsRow(in: view))
                        let toolStrip = try self.strip(.horizontal, in: view)
                        let place = "\(orientation) of \(selection) to \(target)"
                        XCTAssertTrue(view.bounds.contains(strip.frame), place)
                        XCTAssertTrue(view.bounds.contains(row.frame), place)
                        XCTAssertFalse(row.isHidden, place)
                        XCTAssertFalse(row.frame.intersects(toolStrip.frame), place)
                        XCTAssertEqual(min(abs(row.frame.minY - toolStrip.frame.maxY),
                                           abs(toolStrip.frame.minY - row.frame.maxY)), 2, place)
                        XCTAssertTrue(row.frame.minX <= toolStrip.frame.minX + 0.5
                                      && row.frame.maxX >= toolStrip.frame.maxX - 0.5, place)
                    }
                }
                XCTAssertEqual(view.selectionRect, selection)
                XCTAssertEqual(view.state, .selected)
                XCTAssertTrue(view.annotations.isEmpty)
                XCTAssertTrue(view.undoStack.isEmpty)
            }
        }
    }

    func testAStripFollowsThePointerExactly() throws {
        try withDefaults(toolDefaults) {
            let view = makeOverlay(selection: NSRect(x: 250, y: 200, width: 300, height: 250))
            let before = try strip(.vertical, in: view).frame
            let grip = try gripPoint(.vertical, in: view)
            try drag(.vertical, in: view, to: NSPoint(x: grip.x - 97, y: grip.y + 31))
            XCTAssertEqual(try strip(.vertical, in: view).frame, before.offsetBy(dx: -97, dy: 31))
        }
    }

    func testAMovedStripStaysWhileTheSelectionChangesAndADoubleClickPutsItBack() throws {
        try withDefaults(toolDefaults) {
            let view = makeOverlay(selection: NSRect(x: 100, y: 200, width: 300, height: 250))
            let automatic = try strip(.horizontal, in: view).frame
            let otherStrip = try strip(.vertical, in: view).frame
            try drag(.horizontal, in: view, to: NSPoint(x: 60, y: 560))
            let moved = try strip(.horizontal, in: view).frame
            XCTAssertNotEqual(moved, automatic)
            XCTAssertEqual(try strip(.vertical, in: view).frame, otherStrip, "only the dragged strip moves")

            view.applySelection(NSRect(x: 400, y: 100, width: 200, height: 150))
            view.rebuildToolbarLayout()
            XCTAssertEqual(try strip(.horizontal, in: view).frame, moved)

            view.applySelection(NSRect(x: 100, y: 200, width: 300, height: 250))
            let grip = try gripPoint(.horizontal, in: view)
            let hit = try XCTUnwrap(view.hitTest(grip))
            hit.mouseDown(with: mouse(.leftMouseDown, grip, clicks: 2))
            hit.mouseUp(with: mouse(.leftMouseUp, grip, clicks: 2))
            XCTAssertEqual(try strip(.horizontal, in: view).frame, automatic)
        }
    }

    func testTheNextCaptureStartsWithBothStripsInTheirPlaces() throws {
        try withDefaults(toolDefaults) {
            let selection = NSRect(x: 250, y: 200, width: 300, height: 250)
            let view = makeOverlay(selection: selection)
            let automatic = try strip(.vertical, in: view).frame
            // The overlay can go away while the button is still down.
            let grip = try gripPoint(.vertical, in: view)
            let hit = try XCTUnwrap(view.hitTest(grip) as? ToolbarDragHandleView)
            hit.mouseDown(with: mouse(.leftMouseDown, grip))
            hit.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 50, y: 300)))
            view.reset()
            XCTAssertFalse(hit.isPressed)
            view.screenshotImage = ImageProbe.quadrantImage(width: 800, height: 600)
            view.applySelection(selection)
            view.rebuildToolbarLayout()
            XCTAssertEqual(try strip(.vertical, in: view).frame, automatic)
        }
    }

    func testTheGripHasAHandAndTheButtonsTheArrow() throws {
        try withDefaults(toolDefaults) {
            let view = makeOverlay(selection: NSRect(x: 250, y: 200, width: 300, height: 250))
            let grip = try gripPoint(.horizontal, in: view)
            view.mouseMoved(with: mouse(.mouseMoved, grip))
            XCTAssertEqual(NSCursor.current, .openHand)
            view.mouseMoved(with: mouse(.mouseMoved, NSPoint(x: grip.x + 40, y: grip.y)))
            XCTAssertEqual(NSCursor.current, .arrow)
        }
    }

    func testARightClickOnTheGripStaysThere() throws {
        try withDefaults(toolDefaults) {
            let view = makeOverlay(selection: NSRect(x: 250, y: 200, width: 300, height: 250))
            let line = Annotation(tool: .line, startPoint: NSPoint(x: 0, y: 0), endPoint: NSPoint(x: 800, y: 600),
                                  color: .red, strokeWidth: 4)
            view.setAnnotations([line])
            try drag(.vertical, in: view, to: NSPoint(x: 400, y: 300))  // on the line
            let grip = try gripPoint(.vertical, in: view)
            view.hitTest(grip)?.rightMouseDown(with: mouse(.rightMouseDown, grip))
            XCTAssertNil(line.anchorPoints, "the canvas adds an anchor point to a line under a right click")
        }
    }

    // MARK: - In the editor

    func testInTheEditorTheStripsStayBelowTheTopBarAndFollowTheWindow() throws {
        try withDefaults(toolDefaults) {
            let editor = makeEditor(size: NSSize(width: 900, height: 600))
            let area = NSRect(x: 0, y: 0, width: 900, height: 568)
            for orientation in [ToolbarStripView.Orientation.horizontal, .vertical] {
                try drag(orientation, in: editor, to: NSPoint(x: 700, y: 900))
                XCTAssertEqual(try strip(orientation, in: editor).frame.maxY, area.maxY - 4)
            }
            let row = try XCTUnwrap(optionsRow(in: editor))
            let tools = try strip(.horizontal, in: editor)
            XCTAssertEqual(row.frame.maxY, tools.frame.minY - 2, "no room above, where it usually is")

            // The window grows by 200 x 100: the strips keep to their corner.
            let toolsBefore = tools.frame, actionsBefore = try strip(.vertical, in: editor).frame
            editor.setFrameSize(NSSize(width: 1100, height: 700))
            XCTAssertEqual(tools.frame, toolsBefore.offsetBy(dx: 200, dy: 100))
            XCTAssertEqual(try strip(.vertical, in: editor).frame, actionsBefore.offsetBy(dx: 200, dy: 100))
            XCTAssertEqual(row.frame.maxY, tools.frame.minY - 2)
            XCTAssertTrue(row.frame.minX <= tools.frame.minX && row.frame.maxX >= tools.frame.maxX)
        }
    }

    func testStripsInTheirPlacesStayCenteredWhenTheEditorWindowChangesSize() throws {
        try withDefaults(toolDefaults) {
            let editor = makeEditor(size: NSSize(width: 900, height: 600))
            let row = try XCTUnwrap(optionsRow(in: editor))
            editor.setFrameSize(NSSize(width: 1100, height: 700))
            let tools = try strip(.horizontal, in: editor), actions = try strip(.vertical, in: editor)
            XCTAssertEqual(tools.frame.midX, 550, accuracy: 0.5)
            XCTAssertEqual(row.frame.midX, 550, accuracy: 0.5)
            XCTAssertEqual(row.frame.minY, tools.frame.maxY + 2)
            XCTAssertEqual(actions.frame.maxX, 1080)
            XCTAssertEqual(actions.frame.maxY, 664)
        }
    }

    // MARK: - Helpers

    private var toolDefaults: [String: Any?] {
        ["captureSnapMode": OverlayView.SnapMode.off.rawValue, OverlayView.hideBottomToolbarKey: false,
         "enabledTools": nil]
    }

    private var selectionsAtEveryEdge: [NSRect] {
        let size = NSSize(width: 200, height: 150)
        return [0, 300, 600].flatMap { x in
            [0, 225, 450].map { y in NSRect(origin: NSPoint(x: x, y: y), size: size) }
        } + [screen, NSRect(x: 0, y: 0, width: 800, height: 40), NSRect(x: 0, y: 0, width: 30, height: 600)]
    }

    private func makeOverlay(selection: NSRect) -> OverlayView {
        let view = OverlayView(frame: screen)
        view.screenshotImage = ImageProbe.quadrantImage(width: 800, height: 600)
        view.currentTool = .rectangle  // a tool with an options row
        view.applySelection(selection)
        view.rebuildToolbarLayout()
        return view
    }

    /// The strips, the scroll view and the top bar as `DetachedEditorWindowController` puts them together.
    private func makeEditor(size: NSSize) -> NSView {
        let view = EditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
        view.currentTool = .rectangle
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height - 32))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.documentView = view
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(scrollView)
        view.chromeParentView = container
        view.applySelection(NSRect(x: 0, y: 0, width: 400, height: 300))
        view.rebuildToolbarLayout()
        return container
    }

    private func strip(_ orientation: ToolbarStripView.Orientation, in root: NSView) throws -> ToolbarStripView {
        try XCTUnwrap(root.subviews.compactMap { $0 as? ToolbarStripView }.first { $0.orientation == orientation })
    }

    private func optionsRow(in root: NSView) -> ToolOptionsRowView? {
        root.subviews.compactMap { $0 as? ToolOptionsRowView }.first
    }

    private func gripPoint(_ orientation: ToolbarStripView.Orientation, in root: NSView) throws -> NSPoint {
        let grip = try strip(orientation, in: root).dragHandle
        return grip.convert(NSPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: root)
    }

    /// Presses whatever is under the middle of the grip, as a click would.
    private func drag(_ orientation: ToolbarStripView.Orientation, in root: NSView, to target: NSPoint) throws {
        let start = try gripPoint(orientation, in: root)
        let grip = try strip(orientation, in: root).dragHandle
        XCTAssertTrue(grip.hitTest(grip.superview?.convert(start, from: root) ?? .zero) === grip)
        grip.mouseDown(with: mouse(.leftMouseDown, start))
        let middle = NSPoint(x: (start.x + target.x) / 2, y: (start.y + target.y) / 2)
        grip.mouseDragged(with: mouse(.leftMouseDragged, middle))
        grip.mouseDragged(with: mouse(.leftMouseDragged, target))
        grip.mouseUp(with: mouse(.leftMouseUp, target))
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
        else { fatalError("could not synthesize \(type)") }
        return event
    }
}
