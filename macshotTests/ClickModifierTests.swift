import Cocoa
import XCTest

/// A click's modifiers come from the click itself. The canvas used to read
/// the keyboard's state at the moment it handled the click instead, so a
/// key held down elsewhere (another app, a probe posting events) turned a
/// Text-tool click into a lasso and made every click-driven test flaky.
@MainActor
final class ClickModifierTests: XCTestCase {

    private let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue,
        "doubleClickToCopy": false,
        "lastUsedTool": nil,
    ]

    private func makeOverlay() -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.screenshotImage = ImageProbe.quadrantImage(width: 400, height: 300)
        view.applySelection(NSRect(x: 20, y: 20, width: 360, height: 260))
        return view
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint,
                       modifiers: NSEvent.ModifierFlags) -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else {
            fatalError("could not synthesize \(type)")
        }
        return event
    }

    private func drag(_ view: OverlayView, from start: NSPoint, to end: NSPoint,
                      modifiers: NSEvent.ModifierFlags) {
        view.mouseDown(with: mouse(.leftMouseDown, at: start, modifiers: modifiers))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: end, modifiers: modifiers))
        view.mouseUp(with: mouse(.leftMouseUp, at: end, modifiers: modifiers))
    }

    func testControlOnTheClickSelectsInsteadOfPlacingText() {
        withDefaults(settings) {
            let view = makeOverlay()
            view.currentTool = .text
            let point = NSPoint(x: 120, y: 160)

            drag(view, from: point, to: point, modifiers: .control)
            XCTAssertNil(view.textEditView, "Control-click starts a selection, not a text box")

            drag(view, from: point, to: point, modifiers: [])
            XCTAssertNotNil(view.textEditView, "a plain click places text")
        }
    }

    func testOptionOnTheClickDrawsThroughAnExistingArrow() {
        withDefaults(settings) {
            let onTheArrow = NSPoint(x: 175, y: 150)
            for modifiers: NSEvent.ModifierFlags in [.option, []] {
                let view = makeOverlay()
                view.currentTool = .arrow
                let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 100, y: 100),
                                       endPoint: NSPoint(x: 250, y: 200), color: .red, strokeWidth: 4)
                view.annotations = [arrow]

                drag(view, from: onTheArrow, to: NSPoint(x: 300, y: 120), modifiers: modifiers)
                if modifiers.contains(.option) {
                    XCTAssertEqual(view.annotations.count, 2, "Option draws a new arrow over the existing one")
                    XCTAssertEqual(arrow.startPoint, NSPoint(x: 100, y: 100), "the existing arrow stays put")
                } else {
                    XCTAssertEqual(view.annotations.count, 1, "without Option the click picks the arrow up")
                    XCTAssertNotEqual(arrow.startPoint, NSPoint(x: 100, y: 100), "and drags it")
                }
            }
        }
    }
}
