import Cocoa
import XCTest

/// Crop is a mode of the editor, not a drawing tool: applied or cancelled, it
/// gives way to the tool that was in use before it.
@MainActor
final class EditorCropModeTests: XCTestCase {

    private let settings: [String: Any?] = [
        "rememberLastTool": false, "doubleClickToCopy": false, "overlayToolShortcuts": nil,
        "showToolShortcutsInTooltips": nil,
    ]

    private func makeEditor() -> EditorView {
        let view = EditorView()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        view.screenshotImage = ImageProbe.quadrantImage(width: 300, height: 200)
        view.applySelection(view.frame)
        return view
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private let escape = TestKeyEvent.keyDown(characters: "\u{1B}", keyCode: TestKeyEvent.Code.escape)

    func testApplyingACropGoesBackToTheToolUsedBefore() {
        withDefaults(settings) {
            let editor = makeEditor()
            editor.currentTool = .ellipse
            editor.handleToolbarAction(.tool(.crop))
            editor.mouseDown(with: mouse(.leftMouseDown, 20, 20))
            editor.mouseDragged(with: mouse(.leftMouseDragged, 120, 80))
            editor.mouseUp(with: mouse(.leftMouseUp, 120, 80))
            XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 100, height: 60), "precondition: it was cropped")
            XCTAssertEqual(editor.currentTool, .ellipse)
        }
    }

    func testEscapeAndTheCropButtonCancelTheCropNotTheEditor() {
        withDefaults(settings) {
            let editor = makeEditor()
            let delegate = RecordingOverlayDelegate()
            editor.overlayDelegate = delegate
            editor.currentTool = .pencil

            editor.handleToolbarAction(.tool(.crop))
            editor.handleToolbarAction(.tool(.crop))
            XCTAssertEqual(editor.currentTool, .pencil, "clicking Crop again cancels it")

            editor.handleToolbarAction(.tool(.crop))
            editor.keyDown(with: escape)
            XCTAssertEqual(editor.currentTool, .pencil)
            XCTAssertEqual(delegate.cancels, 0, "the first Escape only cancels the crop")

            editor.keyDown(with: escape)
            XCTAssertEqual(delegate.cancels, 1, "the next one closes the editor, as before")
        }
    }

    func testEscapeDuringTheDragLeavesTheImageAlone() {
        withDefaults(settings) {
            let editor = makeEditor()
            editor.currentTool = .line
            editor.handleToolbarAction(.tool(.crop))
            editor.mouseDown(with: mouse(.leftMouseDown, 20, 20))
            editor.mouseDragged(with: mouse(.leftMouseDragged, 120, 80))
            editor.keyDown(with: escape)
            editor.mouseDragged(with: mouse(.leftMouseDragged, 140, 90))
            editor.mouseUp(with: mouse(.leftMouseUp, 140, 90))
            XCTAssertEqual(editor.screenshotImage?.size, NSSize(width: 300, height: 200))
            XCTAssertEqual(editor.currentTool, .line)
            XCTAssertTrue(editor.annotations.isEmpty, "the rest of the drag must not draw")
        }
    }

    func testAToolPickedDuringTheCropIsTheOneItGoesBackTo() {
        withDefaults(settings) {
            let editor = makeEditor()
            editor.currentTool = .pencil
            editor.handleToolbarAction(.tool(.crop))
            editor.handleToolbarAction(.tool(.marker))
            XCTAssertEqual(editor.currentTool, .marker)
            editor.handleToolbarAction(.tool(.crop))
            editor.handleToolbarAction(.tool(.crop))
            XCTAssertEqual(editor.currentTool, .marker)
        }
    }

    /// The tooltips of the bar's buttons once the pointer is over it.
    private func tooltips(of bar: EditorTopBarView) -> [String] {
        bar.mouseEntered(with: mouse(.leftMouseDown, 0, 0))
        return bar.subviews.compactMap { ($0 as? NSButton)?.toolTip }
    }

    func testTheCropTooltipShowsItsShortcutLikeTheToolbars() {
        withDefaults(settings) {
            let editor = makeEditor()
            let bar = EditorTopBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
            bar.overlayView = editor
            ToolShortcutManager.setKey("c", for: .crop)
            defer { ToolShortcutManager.setKey("", for: .crop) }
            XCTAssertTrue(tooltips(of: bar).contains(L("Crop")), "shortcuts in tooltips are off")
            UserDefaults.standard.set(true, forKey: "showToolShortcutsInTooltips")
            XCTAssertTrue(tooltips(of: bar).contains("\(L("Crop")) (c)"), "\(tooltips(of: bar))")
        }
    }
}
