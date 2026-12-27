import Cocoa
import XCTest

/// With ⌥ held, a drag moves a copy and leaves the annotation itself where it is. With a drawing
/// tool ⌥ has to come after the drag has begun: ⌥-clicking with one draws over what is there.
@MainActor
final class OptionDragTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests

    private let settings: [String: Any?] = Secrecy.settings.merging([
        "snapGuidesEnabled": false, "doubleClickToCopy": false, "rememberLastTool": false, "overlayToolShortcuts": nil,
    ]) { $1 }

    /// The overlay's canvas and the editor's, 100 × 70 points of random pixels. The seed decides
    /// only those under `secret`.
    private func canvases(seed: UInt64 = 7, secret: NSRect = .zero) -> [OverlayView] {
        [OverlayView(), EditorView()].map { view in
            let view = Secrecy.canvas(view, Secrecy.capture(scale: 2, seed: seed, under: secret))
            view.showToolbars = false  // they would cover most of a canvas this small
            view.currentTool = .select
            return view
        }
    }

    private func box(_ rect: NSRect, _ tool: AnnotationTool = .filledRectangle) -> Annotation {
        Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .red, strokeWidth: 0)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func press(_ view: OverlayView, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: mouse(.leftMouseDown, point, modifiers))
    }

    private func drag(_ view: OverlayView, to point: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) {
        view.mouseDragged(with: mouse(.leftMouseDragged, point, modifiers))
    }

    private func release(_ view: OverlayView, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) {
        view.mouseUp(with: mouse(.leftMouseUp, point, modifiers))
    }

    private func change(_ view: OverlayView, to modifiers: NSEvent.ModifierFlags) {
        view.flagsChanged(with: NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!)
    }

    private func displayed(_ view: OverlayView) throws -> PixelGrid {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try PixelGrid(try XCTUnwrap(rep.cgImage))
    }

    private let rect = NSRect(x: 20, y: 15, width: 24, height: 18)
    private let start = NSPoint(x: 30, y: 22), end = NSPoint(x: 55, y: 42)
    private var moved: NSRect { rect.offsetBy(dx: end.x - start.x, dy: end.y - start.y) }

    func testACopyMovesAndTheOriginalStays() {
        withDefaults(settings) {
            for (tool, modifiers) in [(.select, .option), (.select, []), (.arrow, [])] as [(AnnotationTool, NSEvent.ModifierFlags)] {
                for view in canvases() {
                    let label = "\(tool), ⌥ from the start: \(!modifiers.isEmpty), editor: \(view is EditorView)"
                    let original = box(rect)
                    view.annotations = [original]
                    view.currentTool = tool
                    press(view, start, modifiers)
                    drag(view, to: NSPoint(x: 40, y: 30), modifiers)
                    drag(view, to: end, .option)
                    release(view, end, .option)

                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, moved], label)
                    XCTAssertTrue(view.annotations.first === original, label)
                    XCTAssertEqual(view.selectedAnnotations.map(\.boundingRect), [moved], "the copy is selected, \(label)")
                    XCTAssertEqual(view.undoStack.count, 1, label)
                    view.undo()
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect], label)
                    view.redo()
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, moved], label)
                }
            }
        }
    }

    func testSeveralAreCopiedTogetherInOneStep() {
        withDefaults(settings) {
            for view in canvases() {
                let other = NSRect(x: 50, y: 5, width: 10, height: 8), step = NSPoint(x: 25, y: 20)
                let originals = [box(rect), box(other, .ellipse)]
                originals.forEach { $0.groupID = UUID() }
                view.annotations = originals
                view.selectAnnotations(originals)
                press(view, start, .option)
                drag(view, to: end, .option)
                release(view, end, .option)
                let all = [rect, other, moved, other.offsetBy(dx: step.x, dy: step.y)]
                XCTAssertEqual(view.annotations.map(\.boundingRect), all)
                XCTAssertEqual(view.selectedAnnotations.count, 2)
                view.undo()
                XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, other], "one step")
                XCTAssertTrue(view.undoStack.isEmpty)
                view.redo()
                XCTAssertEqual(view.annotations.map(\.boundingRect), all)
            }
        }
    }

    /// What counts is the key when the button is released. It can change its mind on the way.
    func testReleasingOptionFirstMovesTheOriginal() {
        withDefaults(settings) {
            for view in canvases() {
                let original = box(rect)
                view.annotations = [original]
                press(view, start, .option)
                drag(view, to: NSPoint(x: 40, y: 30), .option)
                XCTAssertEqual(view.annotations.count, 2)
                change(view, to: [])
                XCTAssertEqual(view.annotations.map(\.boundingRect), [rect.offsetBy(dx: 10, dy: 8)], "at once")
                change(view, to: .option)
                XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, rect.offsetBy(dx: 10, dy: 8)], "and back")
                drag(view, to: end)
                release(view, end)
                XCTAssertEqual(view.annotations.map(\.boundingRect), [moved])
                XCTAssertTrue(view.annotations.first === original)
                XCTAssertEqual(view.undoStack.count, 1)
                view.undo()
                XCTAssertEqual(view.annotations.map(\.boundingRect), [rect], "moved back, not deleted")
            }
        }
    }

    private func press(_ view: OverlayView, key: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        let event = TestKeyEvent.keyDown(characters: characters, keyCode: key, modifiers: modifiers)
        if !view.performKeyEquivalent(with: event) { view.keyDown(with: event) }
    }

    /// The copies stayed on the picture, and no step could take them away again.
    func testEscapeCallsTheDragOff() {
        withDefaults(settings) {
            for modifiers in [.option, []] as [NSEvent.ModifierFlags] {
                for view in canvases() {
                    let label = "⌥: \(!modifiers.isEmpty), editor: \(view is EditorView)"
                    let other = NSRect(x: 50, y: 5, width: 10, height: 8), originals = [box(rect), box(other, .ellipse)]
                    view.annotations = originals
                    view.selectAnnotations(originals)
                    press(view, start)
                    drag(view, to: NSPoint(x: 40, y: 30))
                    drag(view, to: end, modifiers)
                    press(view, key: TestKeyEvent.Code.escape, "\u{1b}")
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, other], label)
                    // The button is still down.
                    drag(view, to: NSPoint(x: 60, y: 45), modifiers)
                    change(view, to: modifiers.isEmpty ? .option : [])
                    release(view, NSPoint(x: 60, y: 45), modifiers)
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, other], label)
                    XCTAssertTrue(zip(view.annotations, originals).allSatisfy { $0 === $1 }, label)
                    XCTAssertEqual(view.selectedAnnotations.count, 2, "still selected, \(label)")
                    XCTAssertTrue(view.undoStack.isEmpty, label)
                    press(view, key: TestKeyEvent.Code.escape, "\u{1b}")
                    XCTAssertTrue(view.selectedAnnotations.isEmpty, "nothing is dragged now, \(label)")
                }
            }
        }
    }

    func testEscapePutsAFramedAreaBack() throws {
        try withDefaults(settings) {
            for modifiers in [.option, []] as [NSEvent.ModifierFlags] {
                for view in canvases() {
                    let before = try PixelGrid(XCTUnwrap(view.captureSelectedRegion())), area = box(rect, .moveArea)
                    view.selectFramedArea(area)
                    press(view, start)
                    drag(view, to: NSPoint(x: 40, y: 30))
                    drag(view, to: end, modifiers)
                    press(view, key: TestKeyEvent.Code.escape, "\u{1b}")
                    release(view, end, modifiers)
                    XCTAssertTrue(area.isUncutArea)
                    XCTAssertEqual(area.boundingRect, rect)
                    XCTAssertEqual(try PixelGrid(XCTUnwrap(view.captureSelectedRegion())).differences(from: before), 0)
                    XCTAssertTrue(view.undoStack.isEmpty)
                }
            }
        }
    }

    /// ⌘Z took away what was under the hand, and Delete left copies that Undo brought back.
    func testNoOtherKeyChangesWhatIsDragged() {
        withDefaults(settings) {
            for (key, characters, keyModifiers) in [(TestKeyEvent.Code.z, "z", .command), (2, "d", .command), (51, "\u{7f}", [])]
                as [(UInt16, String, NSEvent.ModifierFlags)] {
                for view in canvases() {
                    let original = box(rect)
                    view.annotations = [original]
                    view.undoStack = [.added(original)]
                    press(view, start)
                    drag(view, to: end, .option)
                    press(view, key: key, characters, keyModifiers)
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, moved], characters)
                    release(view, end, .option)
                    XCTAssertEqual(view.undoStack.count, 2, characters)
                    view.undo()
                    XCTAssertEqual(view.annotations.map(\.boundingRect), [rect], characters)
                }
            }
        }
    }

    func testAClickLeavesNoCopyOnTopOfTheOriginal() {
        withDefaults(settings) {
            for view in canvases() {
                view.annotations = [box(rect)]
                press(view, start, .option)
                drag(view, to: NSPoint(x: start.x + 1, y: start.y - 1), .option)  // a hand is never quite still
                release(view, NSPoint(x: start.x + 1, y: start.y - 1), .option)
                XCTAssertEqual(view.annotations.map(\.boundingRect), [rect])
                XCTAssertTrue(view.undoStack.isEmpty)
            }
        }
    }

    /// A redaction that is moved shows what it covered until it is dropped. One that is copied
    /// stays, so it has to cover all the time.
    func testARedactionCoversWhileItsCopyIsDragged() throws {
        try withDefaults(settings) {
            for mode in Secrecy.secretive {
                for (index, name) in ["overlay", "editor"].enumerated() {
                    var pictures: [[PixelGrid]] = [[], [], []]
                    for seed in [2, 3] as [UInt64] {
                        let view = canvases(seed: seed, secret: rect)[index]
                        let censor = Secrecy.censor(mode, rect)
                        censor.randomSeed = 7
                        view.setAnnotations([censor])
                        view.sealCensors()
                        press(view, start)
                        drag(view, to: NSPoint(x: 38, y: 27), .option)  // half over the original
                        pictures[0].append(try displayed(view))
                        drag(view, to: end, .option)
                        release(view, end, .option)
                        XCTAssertEqual(view.annotations.map(\.boundingRect), [rect, moved])
                        pictures[1].append(try displayed(view))
                        pictures[2].append(try PixelGrid(XCTUnwrap(view.captureSelectedRegion())))
                    }
                    for (pair, moment) in zip(pictures, ["during the drag", "afterwards", "in the output"]) {
                        XCTAssertEqual(pair[0].differences(from: pair[1]), 0, "\(mode) \(moment), \(name)")
                    }
                }
            }
        }
    }

    func testAFramedAreaIsCopiedWithoutAHole() throws {
        try withDefaults(settings) {
            for view in canvases() {
                let before = try PixelGrid(XCTUnwrap(view.captureSelectedRegion()))
                let area = box(rect, .moveArea)
                view.selectFramedArea(area)
                press(view, start)
                drag(view, to: NSPoint(x: 40, y: 30))
                drag(view, to: end, .option)
                release(view, end, .option)
                XCTAssertEqual(view.annotations.count, 1)
                XCTAssertNil(view.annotations.first?.hole)
                XCTAssertEqual(view.annotations.first?.boundingRect, moved)

                let after = try PixelGrid(XCTUnwrap(view.captureSelectedRegion()))
                // Two pixels per point, counted from the top.
                let top = Int(Secrecy.size.height - rect.maxY) * 2, left = Int(rect.minX) * 2
                for y in stride(from: top, to: top + Int(rect.height) * 2, by: 5) {
                    for x in stride(from: left, to: left + Int(rect.width) * 2, by: 5) {
                        XCTAssertEqual(after.rgba(x + 50, y - 40), before.rgba(x, y), "copied, \(x), \(y)")
                        if !NSRect(x: left + 50, y: top - 40, width: 48, height: 36).contains(NSPoint(x: x, y: y)) {
                            XCTAssertEqual(after.rgba(x, y), before.rgba(x, y), "and left, \(x), \(y)")
                        }
                    }
                }
                XCTAssertEqual(view.undoStack.count, 1)
                view.undo()
                XCTAssertTrue(view.annotations.isEmpty)
                XCTAssertEqual(try PixelGrid(XCTUnwrap(view.captureSelectedRegion())).differences(from: before), 0)
            }
        }
    }
}
