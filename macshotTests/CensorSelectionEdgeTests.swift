import Cocoa
import XCTest

/// Every censor but a solid one is made from the pixels under it or around it.
/// Those can lie outside the selection, or in a part that a crop cuts away, and
/// nothing of that may get into the picture: neither smeared into a cover at
/// the edge nor as its color.
@MainActor
final class CensorSelectionEdgeTests: XCTestCase {

    private typealias Secrecy = CensorSecrecyTests
    private let selection = NSRect(x: 20, y: 15, width: 60, height: 40)
    private let screen = NSRect(origin: .zero, size: CensorSecrecyTests.size)

    // MARK: - Fixtures

    /// Censors at the edge of `selection`.
    private let places: [(String, [NSRect])] = [
        ("touching it", [NSRect(x: 20, y: 25, width: 25, height: 10)]),
        ("a pixel away", [NSRect(x: 40, y: 15.5, width: 25, height: 10)]),
        ("over it", [NSRect(x: 60.3, y: 30, width: 35, height: 12.4)]),
        ("over a corner", [NSRect(x: 5, y: 5, width: 40, height: 30)]),
        ("from edge to edge", [NSRect(x: 10, y: 28, width: 80, height: 10)]),
        ("over everything", [NSRect(x: 5, y: 5, width: 90, height: 60)]),
        ("line by line", (0..<4).map { NSRect(x: 10, y: 15 + 10 * CGFloat($0), width: 80, height: 10) }),
        ("three of four lines", (0..<3).map { NSRect(x: 10, y: 15 + 10 * CGFloat($0), width: 80, height: 10) }),
    ]

    /// Two screens that differ only outside `selection`.
    private func screens(around selection: NSRect, scale: Int = 2) -> [NSImage] {
        let outside = [
            NSRect(x: 0, y: 0, width: selection.minX, height: screen.height),
            NSRect(x: selection.maxX, y: 0, width: screen.width - selection.maxX, height: screen.height),
            NSRect(x: 0, y: 0, width: screen.width, height: selection.minY),
            NSRect(x: 0, y: selection.maxY, width: screen.width, height: screen.height - selection.maxY),
        ]
        return [UInt64(7), 8].map { Secrecy.capture(scale: scale, seed: $0, underAnyOf: outside) }
    }

    private func canvas(_ view: OverlayView, _ image: NSImage, _ selection: NSRect, _ mode: CensorMode, _ rects: [NSRect]) -> OverlayView {
        let view = Secrecy.canvas(view, image)
        view.showToolbars = false
        view.applySelection(selection)
        for rect in rects { PixelateToolHandler().commitAnnotation(Secrecy.censor(mode, rect), canvas: view) }
        return view
    }

    private func output(_ view: OverlayView) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
    }

    private func crop(_ view: OverlayView, to rect: NSRect) {
        view.currentTool = .crop
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, rect.minX, rect.minY))
        view.mouseDragged(with: event(.leftMouseDragged, rect.maxX, rect.maxY))
        view.mouseUp(with: event(.leftMouseUp, rect.maxX, rect.maxY))
    }

    /// Asserts that the pictures of `screens` are the same, for every style and place.
    private func assertNothingShows(of screens: [NSImage], line: UInt = #line,
                                    _ picture: (NSImage, CensorMode, [NSRect]) throws -> PixelGrid) throws {
        for (place, rects) in places {
            for mode in CensorMode.allCases {
                let pictures = try screens.map { try picture($0, mode, rects) }
                XCTAssertEqual(pictures[0].differences(from: pictures[1]), 0, "\(mode.label) \(place)", line: line)
            }
        }
    }

    // MARK: - The overlay

    func testWhatIsNotSelectedDoesNotGetIntoTheOutput() throws {
        // A drag rarely ends between two pixels.
        let drag = NSRect(x: 20.3, y: 15.2, width: 59.6, height: 40.4)
        try withDefaults(Secrecy.settings) {
            for scale in [1, 2] {
                let selected = OverlayView.pixelSnapped(drag, scale: CGFloat(scale))
                let screens = self.screens(around: selected, scale: scale)
                XCTAssertGreaterThan(try PixelGrid(screens[0]).differences(from: try PixelGrid(screens[1])), 0)
                let plain = try screens.map { try output(canvas(OverlayView(), $0, drag, .solid, [])) }
                XCTAssertEqual(plain[0].width, Int(selected.width * CGFloat(scale)))
                XCTAssertEqual(plain[0].differences(from: plain[1]), 0, "the selection itself is the same")
                try assertNothingShows(of: screens) { try output(canvas(OverlayView(), $0, drag, $1, $2)) }
            }
        }
    }

    /// The covers were made when all of the screen was selected.
    func testCoversChangeWithTheSelection() throws {
        try withDefaults(Secrecy.settings) {
            try assertNothingShows(of: screens(around: selection)) {
                let view = canvas(OverlayView(), $0, screen, $1, $2)
                _ = try output(view)
                view.applySelection(selection)
                return try output(view)
            }
        }
    }

    /// The overlay shows it on the dimmed part of the screen, as it was.
    func testACensorOutsideTheSelectionLooksAsBefore() throws {
        try withDefaults(Secrecy.settings) {
            let image = Secrecy.capture(scale: 2, seed: 7, underAnyOf: [])
            for mode in CensorMode.allCases {
                let view = canvas(OverlayView(), image, screen, mode, [NSRect(x: 2, y: 20, width: 15, height: 20)])
                let censor = view.annotations[0]
                _ = try output(view)
                let cover = try PixelGrid(try XCTUnwrap(censor.bakedBlurNSImage))
                view.applySelection(selection)
                _ = try output(view)
                XCTAssertEqual(try PixelGrid(try XCTUnwrap(censor.bakedBlurNSImage)).differences(from: cover), 0, mode.label)
            }
        }
    }

    /// The editor gets no more than the selection, so a cover made there can only
    /// look the same if the overlay leaves the rest out as well.
    func testCoversLookTheSameInTheEditor() throws {
        try withDefaults(Secrecy.settings) {
            let image = Secrecy.capture(scale: 2, seed: 7, underAnyOf: [])
            for (place, rects) in places {
                for mode in CensorMode.allCases {
                    let overlay = canvas(OverlayView(), image, selection, mode, rects)
                    let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: overlay, crossScreenImage: nil))
                    let editor = canvas(EditorView(), handoff.image, NSRect(origin: .zero, size: handoff.image.size), mode, [])
                    editor.setAnnotations(handoff.annotations.map(withoutCover))
                    XCTAssertEqual(try output(editor).differences(from: try output(overlay)), 0, "\(mode.label) \(place)")
                }
            }
        }
    }

    // MARK: - The editor

    func testWhatACropCutsAwayIsGoneFromTheCovers() throws {
        try withDefaults(Secrecy.settings) {
            try assertNothingShows(of: screens(around: selection)) {
                let view = canvas(EditorView(), $0, screen, $1, $2)
                _ = try output(view)
                crop(view, to: selection)
                return try output(view)
            }
        }
    }

    /// However the image changes, the covers are those that a new canvas with the
    /// same image makes, and undo brings back the ones from before.
    func testCoversFollowTheImage() throws {
        let changes: [(String, (OverlayView) -> Void)] = [
            ("cropped", { self.crop($0, to: self.selection) }),
            ("flipped", { $0.flipImageHorizontally() }),
            ("upside down", { $0.flipImageVertically() }),
            ("inverted", { $0.handleToolbarAction(.invertColors) }),
        ]
        let rects = [NSRect(x: 24, y: 10, width: 30, height: 14.5), NSRect(x: 40.3, y: 40, width: 60, height: 12)]
        try withDefaults(Secrecy.settings) {
            let screenshot = Secrecy.capture(scale: 2, seed: 7, underAnyOf: [])
            for (name, change) in changes {
                for mode in CensorMode.allCases {
                    let view = canvas(EditorView(), screenshot, screen, mode, rects)
                    let before = try output(view)
                    change(view)
                    let after = try output(view)

                    let image = try XCTUnwrap(view.screenshotImage)
                    let fresh = canvas(EditorView(), image, NSRect(origin: .zero, size: image.size), mode, [])
                    fresh.setAnnotations(view.annotations.map(withoutCover))
                    XCTAssertEqual(after.differences(from: try output(fresh)), 0, "\(mode.label) \(name)")

                    view.undo()
                    XCTAssertEqual(try output(view).differences(from: before), 0, "\(mode.label) \(name), undone")
                    view.redo()
                    XCTAssertEqual(try output(view).differences(from: after), 0, "\(mode.label) \(name) again")
                }
            }
        }
    }

    private func withoutCover(_ annotation: Annotation) -> Annotation {
        let copy = annotation.clone()
        if copy.isCensor { copy.bakedBlurNSImage = nil }
        return copy
    }
}
