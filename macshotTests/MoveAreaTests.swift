import Cocoa
import XCTest

/// The Move Area tool takes pixels from one place to another and fills the hole they
/// leave. What a redaction covers must not move out from under it, and must not come
/// back where it was, whatever happens to the area or to the redaction later.
@MainActor
final class MoveAreaTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests

    private let settings: [String: Any?] = Secrecy.settings.merging([
        "snapGuidesEnabled": false, "doubleClickToCopy": false, "rememberLastTool": false, "overlayToolShortcuts": nil,
        RedactedCapturePolicy.keepsEditableKey: nil,
    ]) { $1 }

    // MARK: - Fixtures

    private let frame = NSRect(x: 20, y: 15, width: 24, height: 18)
    private let secret = NSRect(x: 26, y: 20, width: 12, height: 8)
    private let step = NSPoint(x: 37, y: 23)

    /// Random pixels on 100 x 70 points. The seed decides only those under `secret`.
    private func canvas(_ view: OverlayView = OverlayView(), scale: Int = 2, seed: UInt64 = 7, secret: NSRect? = nil,
                        with annotations: [Annotation] = []) -> OverlayView {
        let image = Secrecy.capture(scale: scale, seed: seed, underAnyOf: secret.map { [$0] } ?? [])
        let view = Secrecy.canvas(view, image)
        view.showToolbars = false  // they would cover most of a canvas this small
        for annotation in annotations { PixelateToolHandler().commitAnnotation(annotation, canvas: view) }
        return view
    }

    private func shape(_ tool: AnnotationTool, _ rect: NSRect, color: NSColor = .black) -> Annotation {
        let shape = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                               color: color, strokeWidth: 0)
        shape.rectFillStyle = .fill
        return shape
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func drag(_ view: OverlayView, _ points: NSPoint...) {
        view.mouseDown(with: mouse(.leftMouseDown, points[0]))
        for point in points.dropFirst() { view.mouseDragged(with: mouse(.leftMouseDragged, point)) }
        view.mouseUp(with: mouse(.leftMouseUp, points[points.count - 1]))
    }

    /// Frames `rect` and moves what is in it.
    @discardableResult
    private func move(_ rect: NSRect, by step: NSPoint, on view: OverlayView) -> Annotation {
        let area = shape(.moveArea, rect)
        view.selectFramedArea(area)
        shift([area], by: step, on: view)
        return area
    }

    private func shift(_ annotations: [Annotation], by step: NSPoint, on view: OverlayView) {
        view.selectAnnotations(annotations)
        view.nudgeSelectedAnnotations(by: step)
        view.selectAnnotations([])
    }

    private func output(_ view: OverlayView) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    private func displayed(_ view: OverlayView) throws -> PixelGrid {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try PixelGrid(try XCTUnwrap(rep.cgImage))
    }

    /// How many pixels in `rect` differ from those of `other` that are `step` further on.
    private func differences(_ one: PixelGrid, _ other: PixelGrid, in rect: NSRect, movedBy step: NSPoint = .zero,
                             tolerance: Int = 0) -> Int {
        let scale = CGFloat(one.width) / Secrecy.size.width
        let columns = Int((rect.minX * scale).rounded())..<Int((rect.maxX * scale).rounded())
        let rows = Int(((Secrecy.size.height - rect.maxY) * scale).rounded())..<Int(((Secrecy.size.height - rect.minY) * scale).rounded())
        let dx = Int((step.x * scale).rounded()), dy = -Int((step.y * scale).rounded())
        return rows.reduce(0) { count, y in
            count + columns.filter { x in
                zip(one.rgba(x, y), other.rgba(x + dx, y + dy)).contains { abs(Int($0) - Int($1)) > tolerance }
            }.count
        }
    }

    /// What two captures give that differ only under `secret`.
    private func pair<Result>(_ make: (UInt64) throws -> Result) throws -> (Result, Result) { (try make(7), try make(8)) }

    private func assertAlike(_ make: (UInt64) throws -> PixelGrid, _ message: @autoclosure () -> String = "",
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let (one, other) = try pair(make)
        XCTAssertEqual(one.differences(from: other), 0, message(), file: file, line: line)
    }

    // MARK: - Moving

    func testPixelsMoveExactlyAndLeaveAFilledHole() throws {
        try withDefaults(settings) {
            for scale in [1, 2] {
                for rect in [frame, NSRect(x: 20.3, y: 15.6, width: 23.45, height: 17.2)] {
                    for view in [canvas(scale: scale), canvas(EditorView(), scale: scale)] {
                        let label = "\(rect) at \(scale)x, editor: \(view is EditorView)"
                        let before = try output(view)
                        let area = move(rect, by: NSPoint(x: 37.3, y: 22.8), on: view)
                        let after = try output(view)

                        let hole = try XCTUnwrap(area.hole), place = area.movedPixelsRect
                        let step = NSPoint(x: place.minX - hole.minX, y: place.minY - hole.minY)
                        XCTAssertTrue(hole.contains(rect), label)
                        XCTAssertEqual(differences(before, after, in: hole, movedBy: step), 0, "sharp and complete, \(label)")
                        XCTAssertGreaterThan(differences(before, after, in: hole), Int(hole.width * hole.height) * scale * scale / 2,
                                             "the hole is filled, \(label)")
                        let changed = differences(before, after, in: NSRect(origin: .zero, size: Secrecy.size))
                        XCTAssertEqual(changed, differences(before, after, in: hole) + differences(before, after, in: place),
                                       "nothing else changed, \(label)")
                    }
                }
            }
        }
    }

    func testTheCanvasShowsWhatOutputsGet() throws {
        try withDefaults(settings) {
            for view in [canvas(scale: 1), canvas(EditorView(), scale: 1)] {
                let line = Annotation(tool: .line, startPoint: NSPoint(x: 10, y: 60), endPoint: NSPoint(x: 90, y: 10),
                                      color: .red, strokeWidth: 3)
                view.annotations = [line]
                move(frame, by: step, on: view)
                let shown = try displayed(view)
                guard shown.width == Int(Secrecy.size.width) else { continue }  // a display with another scale
                // Clear of the selection's border and handles.
                let inside = NSRect(origin: .zero, size: Secrecy.size).insetBy(dx: 12, dy: 12)
                XCTAssertEqual(differences(shown, try output(view), in: inside, tolerance: 2), 0, "editor: \(view is EditorView)")
            }
        }
    }

    func testAFrameThatMovedNothingLeavesNoTrace() throws {
        try withDefaults(settings) {
            for view in [canvas(), canvas(EditorView())] {
                let before = try output(view)
                view.currentTool = .moveArea
                drag(view, NSPoint(x: 20, y: 15), NSPoint(x: 44, y: 33))
                XCTAssertEqual(view.annotations.map(\.tool), [.moveArea])
                XCTAssertTrue(view.undoStack.isEmpty, "nothing has changed yet")
                XCTAssertEqual(try output(view).differences(from: before), 0, "the frame isn't part of the picture")

                drag(view, NSPoint(x: 30, y: 24), NSPoint(x: 60, y: 40), NSPoint(x: 30, y: 24))
                XCTAssertTrue(view.undoStack.isEmpty, "it is back where it was")
                XCTAssertEqual(try output(view).differences(from: before), 0)

                view.selectAnnotations([])
                XCTAssertTrue(view.annotations.isEmpty, "a frame lasts as long as it is selected")
            }
        }
    }

    func testEveryMoveIsOneUndoStep() throws {
        try withDefaults(settings) {
            for view in [canvas(), canvas(EditorView())] {
                view.currentTool = .moveArea
                var outputs = [try output(view)]
                drag(view, NSPoint(x: 20, y: 15), NSPoint(x: 44, y: 33))
                for from in [NSPoint(x: 30, y: 24), NSPoint(x: 50, y: 34)] {
                    drag(view, from, NSPoint(x: from.x + 7.3, y: from.y + 4.1), NSPoint(x: from.x + 20, y: from.y + 10))
                    outputs.append(try output(view))
                }
                XCTAssertEqual(view.annotations.count, 1)
                XCTAssertEqual(view.undoStack.count, 2)
                XCTAssertGreaterThan(outputs[1].differences(from: outputs[2]), 0)

                for expected in [outputs[1], outputs[0]] {
                    view.undo()
                    XCTAssertEqual(try output(view).differences(from: expected), 0)
                }
                XCTAssertTrue(view.annotations.isEmpty)
                for expected in outputs.dropFirst() {
                    view.redo()
                    XCTAssertEqual(try output(view).differences(from: expected), 0)
                }
            }
        }
    }

    /// However often it moves, and by which parts of a pixel.
    func testMovingAgainLosesNothing() throws {
        try withDefaults(settings) {
            let view = canvas()
            let before = try output(view)
            let area = move(frame, by: NSPoint(x: 10.3, y: 3.3), on: view)
            for step in [NSPoint(x: 5.7, y: -2.4), NSPoint(x: 0.2, y: 0.2), NSPoint(x: 12.9, y: 11.1)] {
                shift([area], by: step, on: view)
            }
            let hole = try XCTUnwrap(area.hole), place = area.movedPixelsRect
            XCTAssertNotEqual(place, hole)
            let moved = NSPoint(x: place.minX - hole.minX, y: place.minY - hole.minY)
            XCTAssertEqual(differences(before, try output(view), in: hole, movedBy: moved), 0)
        }
    }

    /// Moved pixels are part of the picture. Other tools draw on them as on the rest.
    func testOtherToolsDrawOnMovedPixels() throws {
        try withDefaults(settings) {
            let view = canvas()
            let area = move(frame, by: step, on: view)
            let inside = NSPoint(x: area.boundingRect.midX, y: area.boundingRect.midY)

            view.currentTool = .rectangle
            drag(view, inside, NSPoint(x: inside.x + 8, y: inside.y + 6))
            XCTAssertEqual(view.annotations.map(\.tool), [.moveArea, .rectangle])
            XCTAssertEqual(area.boundingRect.midX, inside.x, accuracy: 1e-6, "it stayed")

            view.currentTool = .select
            let edge = NSPoint(x: area.boundingRect.minX + 2, y: area.boundingRect.minY + 2)
            drag(view, edge, NSPoint(x: edge.x - 10, y: edge.y - 5))
            XCTAssertEqual(area.boundingRect.midX, inside.x - 10, accuracy: 0.5, "Select moves it")
            XCTAssertEqual(view.annotations.count, 2)

            let around = area.boundingRect.insetBy(dx: -3, dy: -3)
            XCTAssertTrue(view.lasso(around, takes: area))
            XCTAssertFalse(view.lasso(NSRect(x: 0, y: 0, width: 60, height: 40), takes: area), "only when it is all inside")
        }
    }

    func testShapesStayOnTopOfMovedPixels() throws {
        try withDefaults(settings) {
            let view = canvas()
            let line = shape(.filledRectangle, NSRect(x: 0, y: 40, width: 100, height: 3), color: .red)
            view.annotations = [line]
            let before = try output(view)
            move(frame, by: step, on: view)
            XCTAssertEqual(differences(before, try output(view), in: line.boundingRect), 0)
        }
    }

    func testACopyShowsThePixelsAndLeavesNoHole() throws {
        try withDefaults(settings) {
            let view = canvas()
            let before = try output(view)
            for isMoved in [false, true] {
                let area = isMoved ? move(frame, by: step, on: view) : shape(.moveArea, frame)
                if !isMoved { view.selectFramedArea(area) }
                let shown = try output(view), place = area.boundingRect
                view.selectAnnotations([area])
                view.duplicateSelectedAnnotations()
                let copy = try XCTUnwrap(view.annotations.last)
                XCTAssertNil(copy.hole)
                XCTAssertEqual(view.undoStack.count, isMoved ? 2 : 1)
                XCTAssertEqual(differences(shown, try output(view), in: place, movedBy: NSPoint(x: 15, y: -15)), 0)
                view.undo()
                XCTAssertEqual(try output(view).differences(from: isMoved ? shown : before), 0)
                view.undo()
                view.selectAnnotations([])
            }
        }
    }

    func testAPastedAreaLeavesNoHole() throws {
        try withDefaults(settings) {
            let view = canvas(secret: secret, with: [Secrecy.censor(.solid, secret)])
            let area = move(frame, by: step, on: view)
            let data = try XCTUnwrap(AnnotationSerializer.encode([view.detachedCopy(of: area)]))
            let pasted = try XCTUnwrap(AnnotationSerializer.decode(data)?.first)
            XCTAssertNil(pasted.hole)
            XCTAssertFalse(pasted.isRedaction, "it hides nothing in the picture it is pasted into")
            XCTAssertEqual(try PixelGrid(try XCTUnwrap(pasted.stampImage)).differences(from: PixelGrid(try XCTUnwrap(area.stampImage))), 0)
        }
    }

    // MARK: - What redactions cover

    private var redactions: [(String, (NSRect) -> Annotation)] {
        Secrecy.secretive.map { mode in (mode.label, { Secrecy.censor(mode, $0) }) }
            + [("filled rectangle", { self.shape(.filledRectangle, $0) }), ("rectangle", { self.shape(.rectangle, $0) })]
    }

    func testCoveredPixelsNeverMoveOutFromUnderTheirRedaction() throws {
        let frames = [("around it", frame), ("inside it", secret.insetBy(dx: 3, dy: 2)),
                      ("over an edge", NSRect(x: 33.4, y: 22.3, width: 20, height: 12)), ("beside it", NSRect(x: 38, y: 18, width: 14, height: 12))]
        try withDefaults(settings) {
            for (name, redaction) in redactions {
                for (place, frame) in frames {
                    for (scale, isEditor) in [(1, false), (2, false), (2, true)] {
                        let label = "\(name) \(place) at \(scale)x, editor: \(isEditor)"
                        var moved: [PixelGrid] = []
                        try assertAlike({ seed in
                            let view = canvas(isEditor ? EditorView() : OverlayView(), scale: scale, seed: seed, secret: secret, with: [redaction(secret)])
                            let area = move(frame, by: step, on: view)
                            moved.append(try PixelGrid(try XCTUnwrap(area.stampImage)))
                            return try output(view)
                        }, label)
                        XCTAssertEqual(moved[0].differences(from: moved[1]), 0, "nor are they in what is saved, \(label)")
                    }
                }
            }
        }
    }

    /// Pixelated and blurred text too: what moves is what could be seen. Where a censor left a hole
    /// there is nothing that could move (`TransparentCoverTests`).
    func testAnAreaMovesAsItLooked() throws {
        try withDefaults(settings) {
            for mode in CensorMode.allCases where mode != .transparent {
                for view in [canvas(with: [Secrecy.censor(mode, secret)]), canvas(EditorView(), with: [Secrecy.censor(mode, secret)])] {
                    let before = try output(view)
                    let area = move(frame, by: step, on: view)
                    XCTAssertEqual(differences(before, try output(view), in: try XCTUnwrap(area.hole), movedBy: step, tolerance: 1), 0,
                                   "\(mode.label), editor: \(view is EditorView)")
                }
            }
        }
    }

    func testWhatWasCoveredStaysHiddenOnceTheRedactionIsGone() throws {
        let changes: [(String, (OverlayView, Annotation, Annotation) -> Void)] = [
            ("redaction deleted", { view, _, redaction in view.deleteAnnotations([redaction]) }),
            ("redaction moved away", { view, _, redaction in self.shift([redaction], by: NSPoint(x: 50, y: 0), on: view) }),
            ("both deleted", { view, area, redaction in view.deleteAnnotations([redaction, area]) }),
            ("redaction deleted, then the area", { view, area, redaction in
                view.deleteAnnotations([redaction])
                view.deleteAnnotations([area])
            }),
            ("area moved again", { view, area, redaction in
                view.deleteAnnotations([redaction])
                self.shift([area], by: NSPoint(x: -20, y: 4), on: view)
            }),
        ]
        try withDefaults(settings) {
            for (name, redaction) in redactions {
                for (change, apply) in changes {
                    try assertAlike({ seed in
                        let view = canvas(seed: seed, secret: secret, with: [redaction(secret)])
                        let area = move(frame, by: step, on: view)
                        apply(view, area, try XCTUnwrap(view.annotations.first))
                        return try output(view)
                    }, "\(name), \(change)")
                }
            }
        }
    }

    func testDeletingAnAreaPutsThePixelsBackUnlessTheyWereCovered() throws {
        try withDefaults(settings) {
            let view = canvas()
            let before = try output(view)
            view.deleteAnnotations([move(frame, by: step, on: view)])
            XCTAssertEqual(try output(view).differences(from: before), 0)
            XCTAssertTrue(view.annotations.isEmpty)

            let covered = canvas(secret: secret, with: [Secrecy.censor(.solid, secret)])
            let area = move(frame, by: step, on: covered)
            let steps = covered.undoStack.count, shown = try output(covered)
            covered.deleteAnnotations([area])
            XCTAssertEqual(covered.annotations.map(\.tool), [.pixelate, .pixelate], "a censor keeps the place covered")
            XCTAssertEqual(covered.annotations.last?.censorMode, .erase)
            XCTAssertEqual(covered.undoStack.count, steps + 1)
            covered.undo()
            XCTAssertTrue(covered.annotations.last === area)
            XCTAssertEqual(try output(covered).differences(from: shown), 0)
            covered.redo()
            XCTAssertEqual(covered.annotations.last?.censorMode, .erase)
        }
    }

    /// Text that was moved first and covered then.
    func testARedactionOverMovedPixelsKeepsThemCovered() throws {
        let covered = secret.offsetBy(dx: step.x, dy: step.y)
        let changes: [(String, (OverlayView, Annotation, Annotation) -> Void)] = [
            ("nothing", { _, _, _ in }),
            ("area moved", { view, area, _ in self.shift([area], by: NSPoint(x: -30.3, y: 2.2), on: view) }),
            ("area moved, redaction deleted", { view, area, redaction in
                self.shift([area], by: NSPoint(x: -30, y: 2), on: view)
                view.deleteAnnotations([redaction])
            }),
            ("both moved", { view, area, redaction in self.shift([area, redaction], by: NSPoint(x: -30.3, y: 2.7), on: view) }),
            ("area deleted", { view, area, _ in view.deleteAnnotations([area]) }),
            ("area moved, then deleted", { view, area, _ in
                self.shift([area], by: NSPoint(x: -30, y: 2), on: view)
                view.deleteAnnotations([area])
            }),
        ]
        try withDefaults(settings) {
            for (name, redaction) in redactions {
                for (change, apply) in changes {
                    try assertAlike({ seed in
                        let view = canvas(seed: seed, secret: secret)
                        let area = move(frame, by: step, on: view)
                        let cover = redaction(covered)
                        PixelateToolHandler().commitAnnotation(cover, canvas: view)
                        apply(view, area, cover)
                        return try output(view)
                    }, "\(name), \(change)")
                }
            }
        }
    }

    /// Two areas over each other, with what one of them hides.
    func testAnAreaUnderAnotherOneTakesNothingOutOfIt() throws {
        try withDefaults(settings) {
            let view = canvas()
            let first = move(frame, by: step, on: view)
            // Cut a piece out of the moved pixels and take it away.
            let piece = NSRect(x: 62, y: 43, width: 10, height: 8)
            let second = move(piece, by: NSPoint(x: -50, y: 5), on: view)
            let shown = try output(view)
            // The first one leaves without the piece, whose hole stays filled.
            shift([first], by: NSPoint(x: 5, y: -20), on: view)
            let after = try output(view)
            XCTAssertEqual(differences(shown, after, in: try XCTUnwrap(second.hole), movedBy: NSPoint(x: 5, y: -20)), 0)
            XCTAssertEqual(differences(shown, after, in: second.boundingRect), 0)
        }
    }

    /// The colors of the hole come from around it, by the same rules as those of Erase.
    func testTheHoleTellsNothing() throws {
        let hidden = frame.offsetBy(dx: step.x, dy: step.y)
        try withDefaults(settings) {
            for scale in [1, 2] {
                try assertAlike({ seed in
                    // Everything that moved is covered. The hole must not tell what that was.
                    let view = canvas(scale: scale, seed: seed, secret: frame)
                    move(frame, by: step, on: view)
                    PixelateToolHandler().commitAnnotation(Secrecy.censor(.solid, hidden), canvas: view)
                    return try output(view)
                }, "its own pixels at \(scale)x")
                try assertAlike({ seed in
                    // A censor beside the hole hides what the hole would take its colors from.
                    let beside = NSRect(x: 44, y: 10, width: 8, height: 30)
                    let view = canvas(scale: scale, seed: seed, secret: beside, with: [Secrecy.censor(.solid, beside)])
                    move(frame, by: step, on: view)
                    return try output(view)
                }, "a redaction beside it at \(scale)x")
                try assertAlike({ seed in
                    // The hole ends where the selection does.
                    let outside = NSRect(x: 44, y: 0, width: 56, height: 70)
                    let view = canvas(scale: scale, seed: seed, secret: outside)
                    view.applySelection(NSRect(x: 0, y: 0, width: 44, height: 70))
                    move(frame, by: NSPoint(x: -18, y: 30), on: view)
                    return try output(view)
                }, "outside the selection at \(scale)x")
            }
        }
    }

    /// Covers and lenses work on the picture as it looks with the area moved, the same as
    /// on an image that always looked like that.
    func testCoversAndLoupesOverMovedPixelsShowThePicture() throws {
        // Over a part of the moved pixels, and clear of the hole: that one leaves out what a
        // cover beside it hides.
        let place = NSRect(x: 62, y: 44, width: 26, height: 18)
        func loupe() -> Annotation {
            let loupe = shape(.loupe, NSRect(x: 4, y: 40, width: 26, height: 26))
            loupe.loupeSourceRect = NSRect(x: 40, y: 28, width: 14, height: 14)
            return loupe
        }
        let effects = CensorMode.allCases.map { mode in (mode.label, { Secrecy.censor(mode, place) }) } + [("loupe", loupe)]
        try withDefaults(settings) {
            for (name, effect) in effects {
                let moved = canvas()
                move(frame, by: step, on: moved)
                let flat = Secrecy.canvas(OverlayView(), try XCTUnwrap(moved.captureSelectedRegion()))
                let outputs = try [moved, flat].map { view -> PixelGrid in
                    let effect = effect()
                    if effect.tool == .loupe {
                        view.rebakeEffect(of: effect)
                        view.annotations.append(effect)
                    } else {
                        PixelateToolHandler().commitAnnotation(effect, canvas: view)
                    }
                    return try output(view)
                }
                // A lens enlarges noise here, and samples it from a picture of another size.
                XCTAssertEqual(outputs[0].differences(from: outputs[1], by: name == "loupe" ? 8 : 1), 0, name)
            }
        }
    }

    // MARK: - History and projects

    func testAnAreaSurvivesASaveAndReload() throws {
        try withDefaults(settings) {
            let view = canvas(EditorView(), with: [Secrecy.censor(.erase, secret)])
            move(frame, by: step, on: view)
            let before = try output(view)
            let saved = try XCTUnwrap(AnnotationSerializer.decode(try XCTUnwrap(AnnotationSerializer.encode(view.annotations))))
            let reopened = canvas(EditorView())
            reopened.setAnnotations(saved)
            XCTAssertEqual(try output(reopened).differences(from: before), 0)
            XCTAssertEqual(saved.map(\.isRedaction), [true, true])
        }
    }

    func testWhatIsKeptOfACaptureHasNothingThatWasCovered() throws {
        try withDefaults(settings) {
            let plain = canvas()
            move(frame, by: step, on: plain)
            XCTAssertFalse(RedactedCapturePolicy.flattens(plain.annotations), "moving alone hides nothing")

            for (name, redaction) in redactions {
                let (one, other) = try pair { seed -> (PixelGrid, [Annotation]) in
                    let view = canvas(EditorView(), seed: seed, secret: secret, with: [redaction(secret)])
                    move(frame, by: step, on: view)
                    view.deleteAnnotations([view.annotations[0]])
                    XCTAssertTrue(RedactedCapturePolicy.flattens(view.annotations), "\(name): the image still has it under the hole")
                    let flat = try XCTUnwrap(ProjectRedactions.flatten(view.annotations, into: try XCTUnwrap(view.screenshotImage)))
                    return (try PixelGrid(flat.image), flat.annotations)
                }
                XCTAssertEqual(one.0.differences(from: other.0), 0, name)
                XCTAssertTrue(one.1.isEmpty && other.1.isEmpty, "\(name): the area is in the image")
            }
        }
    }

    /// Past the edge of the picture pixels can't be seen, so nothing keeps them.
    func testPixelsMovedOffThePictureAreNotKept() throws {
        try withDefaults(settings) {
            let (one, other) = try pair { seed -> [Annotation] in
                let view = canvas(EditorView(), seed: seed, secret: NSRect(x: 34, y: 15, width: 10, height: 18))
                move(frame, by: NSPoint(x: 66, y: 10), on: view)  // 14 of its 24 points are left
                let editor = DetachedEditorWindowController(windowlessFor: view)
                let kept = try XCTUnwrap(editor.captureHistorySave()?.annotationData?.annotations)
                XCTAssertEqual(view.annotations[0].boundingRect.width, 24, "it can still be dragged back")
                let handedOver = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil)).annotations
                return kept + handedOver
            }
            for (area, twin) in zip(one, other) {
                XCTAssertEqual(area.boundingRect, NSRect(x: 86, y: 25, width: 14, height: 18))
                let pixels = try PixelGrid(try XCTUnwrap(area.stampImage))
                XCTAssertEqual([pixels.width, pixels.height], [28, 36])
                XCTAssertEqual(pixels.differences(from: try PixelGrid(try XCTUnwrap(twin.stampImage))), 0)
                XCTAssertTrue(area.isRedaction, "the hole now hides pixels that are nowhere else")
            }

            // All of it is gone: the hole stays filled.
            let view = canvas(EditorView())
            move(frame, by: NSPoint(x: 200, y: 0), on: view)
            let shown = try output(view)
            let area = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil)?.annotations.first)
            view.setAnnotations([area])
            XCTAssertEqual(try output(view).differences(from: shown), 0)
        }
    }

    // MARK: - Changing the picture

    /// An Erase censor over the moved pixels and the hole has its colors from both.
    private func editorWithAreaAndCensor() -> OverlayView {
        let view = canvas(EditorView())
        move(frame, by: step, on: view)
        PixelateToolHandler().commitAnnotation(Secrecy.censor(.erase, NSRect(x: 36, y: 26, width: 30, height: 20)), canvas: view)
        return view
    }

    func testAnAreaTurnsWithThePicture() throws {
        try withDefaults(settings) {
            for turn in QuarterTurn.allCases {
                let view = editorWithAreaAndCensor()
                let before = try XCTUnwrap(view.captureSelectedRegion())
                view.rotateImage(turn)
                XCTAssertEqual(try output(view).differences(from: try PixelGrid(try XCTUnwrap(before.turned(turn)))), 0, "\(turn)")
                view.undo()
                XCTAssertEqual(try output(view).differences(from: try PixelGrid(before)), 0, "\(turn) undone")
            }
        }
    }

    func testAnAreaIsMirroredWithThePicture() throws {
        try withDefaults(settings) {
            for flip in [{ (view: OverlayView) in view.flipImageHorizontally() }, { view in view.flipImageVertically() }] {
                let view = canvas(EditorView())
                let area = move(frame, by: step, on: view)
                let before = try output(view), place = area.movedPixelsRect
                flip(view)
                XCTAssertGreaterThan(try output(view).differences(from: before), 0)
                XCTAssertNotEqual(area.movedPixelsRect, place)
                flip(view)
                XCTAssertEqual(area.movedPixelsRect, place)
                XCTAssertEqual(try output(view).differences(from: before, by: 1), 0, "twice is where it was")
                view.undo()
                view.undo()
                XCTAssertEqual(try output(view).differences(from: before), 0)
            }
        }
    }

    func testAnAreaIsInvertedWithThePicture() throws {
        try withDefaults(settings) {
            let view = canvas(EditorView())
            let area = move(frame, by: step, on: view)
            let before = try output(view)
            view.handleToolbarAction(.invertColors)
            let after = try output(view)
            let inverted = try PixelGrid(try XCTUnwrap(OverlayView.invertedCopy(of: try XCTUnwrap(area.stampImage))))
            XCTAssertGreaterThan(differences(before, after, in: area.movedPixelsRect), 1000)
            view.undo()
            XCTAssertEqual(try output(view).differences(from: before), 0)
            view.redo()
            XCTAssertEqual(try output(view).differences(from: after), 0)
            XCTAssertGreaterThan(inverted.width, 0)
        }
    }

    func testACropKeepsOnlyWhatIsInside() throws {
        try withDefaults(settings) {
            let view = canvas(EditorView())
            let area = move(frame, by: step, on: view)
            let before = try output(view), crop = NSRect(x: 8, y: 4, width: 62, height: 60)
            view.handleToolbarAction(.tool(.crop))
            drag(view, crop.origin, NSPoint(x: crop.maxX, y: crop.maxY))
            let after = try output(view)
            XCTAssertEqual([after.width, after.height], [124, 120], "precondition: it was cropped")
            var different = 0
            for y in 0..<after.height {
                for x in 0..<after.width where after.rgba(x, y) != before.rgba(x + 16, y + 12) { different += 1 }
            }
            XCTAssertEqual(different, 0)
            XCTAssertEqual(area.boundingRect.maxX, crop.width, accuracy: 1e-6, "the rest of the pixels is gone")
            view.undo()
            XCTAssertEqual(try output(view).differences(from: before), 0)
        }
    }

    // MARK: - Reading the picture

    func testARedactionSearchesThePictureAsItIsNow() throws {
        try withDefaults(settings) {
            for view in [canvas(), canvas(EditorView())] {
                move(frame, by: step, on: view)
                var requests: [AutoRedactor.Request] = []
                var answer: ((AutoRedactor.Outcome) -> Void)?
                view.redactions.redactor = { request, completion in
                    requests.append(request)
                    answer = completion
                    return nil
                }
                view.performAutoRedact()
                let searched = try PixelGrid(try XCTUnwrap(requests.first).image)
                XCTAssertEqual(searched.differences(from: try output(view)), 0, "the hole's text is where it was moved to")

                shift([try XCTUnwrap(view.annotations.first)], by: NSPoint(x: -5, y: 0), on: view)
                try XCTUnwrap(answer)(.found([Secrecy.censor(.solid, secret)]))
                XCTAssertEqual(view.annotations.map(\.tool), [.moveArea], "it would cover the wrong place")
                XCTAssertTrue(view.overlayErrorMessage?.contains("image changed") == true)
            }
        }
    }

    func testTheHighlighterReadsMovedText() throws {
        try withDefaults(settings) {
            let view = canvas(scale: 1)
            let marker = try XCTUnwrap(view.toolHandlers[.marker] as? MarkerToolHandler)
            var read: [CGImage] = []
            marker.recognizeText = { image, completion in
                read.append(image)
                completion([])
            }
            func settle() {
                let done = expectation(description: "main queue drained")
                DispatchQueue.main.async { done.fulfill() }
                wait(for: [done], timeout: 5)
            }
            marker.ensureOCRCache(canvas: view)
            settle()
            marker.ensureOCRCache(canvas: view)
            XCTAssertEqual(read.count, 1, "the lines are known")
            move(frame, by: step, on: view)
            marker.ensureOCRCache(canvas: view)
            settle()
            XCTAssertEqual(read.count, 2, "they are somewhere else now")
            let (before, after) = (try PixelGrid(read[0]), try PixelGrid(read[1]))
            XCTAssertGreaterThan(before.differences(from: after), 500)
        }
    }

    func testMovedTextIsTranslatedWhereItIs() throws {
        try withDefaults(settings) {
            let view = canvas(EditorView())
            move(frame, by: step, on: view)
            var sent: NSImage?
            view.translator = { image, _, _, _, _, _ in sent = image }
            view.translateEnabled = true
            view.performTranslate(targetLang: "de")
            XCTAssertEqual(try PixelGrid(try XCTUnwrap(sent)).differences(from: try output(view)), 0)
        }
    }

    // MARK: - The tool

    func testAVideoFrameHasNoMoveArea() {
        withDefaults(settings) {
            func offers(_ view: OverlayView) -> Bool {
                view.showToolbars = true
                view.rebuildToolbarLayout()
                return view.bottomButtons.contains { if case .tool(.moveArea) = $0.action { return true } else { return false } }
            }
            XCTAssertTrue(offers(canvas()))
            let view = VideoFrameCanvas(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
            XCTAssertFalse(offers(view))
            view.currentTool = .arrow
            view.handleToolbarAction(.tool(.moveArea))
            XCTAssertEqual(view.currentTool, .arrow, "nor by its shortcut")
        }
    }
}
