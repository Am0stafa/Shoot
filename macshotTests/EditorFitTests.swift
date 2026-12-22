import XCTest

/// Fit: the picture fills the part of the window between the toolbars exactly, whichever way it
/// is asked for.
final class EditorFitTests: XCTestCase {

    // As `DetachedEditorWindowController` lays them out.
    private let window = NSSize(width: 900, height: 600)
    private let toolbars = NSEdgeInsets(top: 0, left: 0, bottom: 84, right: 50)
    private var free: NSRect { NSRect(x: 0, y: 84, width: 850, height: 516) }

    private struct Editor {
        let view: EditorView
        let scrollView: NSScrollView
        let topBar: EditorTopBarView
        let container: NSView

        /// The picture as it lies in the window, in points from its bottom left corner.
        var picture: NSRect { view.convert(view.selectionRect, to: container) }
        var zoomLabel: String? {
            topBar.subviews.compactMap { ($0 as? NSButton)?.title }.first { $0.contains("%") }
        }
    }

    private func editor(_ width: Int, _ height: Int) throws -> Editor {
        let size = NSSize(width: width, height: height)
        let view = EditorView()
        view.screenshotImage = ImageProbe.quadrantImage(width: width, height: height)
        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: window))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 8
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = toolbars
        scrollView.contentView = CenteringClipView(frame: scrollView.contentView.frame)
        scrollView.documentView = view
        let container = NSView(frame: NSRect(x: 0, y: 0, width: window.width, height: window.height + 32))
        container.addSubview(scrollView)
        let topBar = EditorTopBarView(frame: NSRect(x: 0, y: window.height, width: window.width, height: 32))
        topBar.overlayView = view
        container.addSubview(topBar)
        view.chromeParentView = container
        view.layoutEditorDocument(forImageSize: size)
        view.applySelection(NSRect(origin: .zero, size: size))
        return Editor(view: view, scrollView: scrollView, topBar: topBar, container: container)
    }

    /// Fills the free area on one side, lies inside it on the other, and is centered in it.
    private func assertFits(_ editor: Editor, _ message: String, line: UInt = #line) {
        let picture = editor.picture
        XCTAssertEqual(picture.midX, free.midX, accuracy: 1, message, line: line)
        XCTAssertEqual(picture.midY, free.midY, accuracy: 1, message, line: line)
        XCTAssertEqual(min(free.width - picture.width, free.height - picture.height), 0, accuracy: 0.5, message, line: line)
        XCTAssertEqual(editor.zoomLabel, "\(Int(editor.scrollView.magnification * 100))% ▾", message, line: line)
    }

    private func press(_ key: String, in view: EditorView) {
        view.keyDown(with: TestKeyEvent.keyDown(characters: key, keyCode: TestKeyEvent.Code.one, modifiers: .command))
    }

    func testThePictureFillsTheWindowBetweenTheToolbars() throws {
        for (width, height) in [(1700, 1032), (2400, 300), (300, 2400), (200, 120), (846, 512), (851, 517)] {
            for zoom in [0.3, 1, 2.5] as [CGFloat] {
                let editor = try editor(width, height)
                editor.scrollView.magnification = zoom
                press("1", in: editor.view)
                assertFits(editor, "⌘1, \(width) × \(height) from \(zoom)")
                editor.scrollView.magnification = zoom
                editor.topBar.fitCanvasAction()
                assertFits(editor, "zoom menu, \(width) × \(height) from \(zoom)")
            }
        }
    }

    /// Opening a picture: a large one fits, a small one keeps its own size, both in the middle.
    func testAPictureIsNotEnlargedWhenItOpens() throws {
        let large = try editor(1700, 1032)
        large.view.fitEditorCanvasToWindow(maxMagnification: 1)
        assertFits(large, "large")
        for (width, height) in [(200, 120), (840, 500), (849, 515)] {
            let small = try editor(width, height)
            small.view.fitEditorCanvasToWindow(maxMagnification: 1)
            XCTAssertEqual(small.scrollView.magnification, 1)
            XCTAssertEqual(small.picture.midX, free.midX, accuracy: 1, "\(width) × \(height)")
            XCTAssertEqual(small.picture.midY, free.midY, accuracy: 1, "\(width) × \(height)")
        }
    }

    /// A scroll capture can be too long for the smallest zoom: it starts at its top.
    func testAPictureTooLongForTheSmallestZoomStartsAtItsTop() throws {
        let editor = try editor(100, 9000)
        editor.view.fitEditorCanvasToWindow(maxMagnification: 1)
        XCTAssertEqual(editor.scrollView.magnification, 0.1)
        XCTAssertEqual(editor.picture.maxY, free.maxY, accuracy: 1)
        XCTAssertEqual(editor.picture.midX, free.midX, accuracy: 1)
    }

    private func crop(_ editor: Editor, to rect: NSRect) {
        editor.view.handleToolbarAction(.tool(.crop))
        for (type, point) in [(NSEvent.EventType.leftMouseDown, rect.origin),
                              (.leftMouseDragged, NSPoint(x: rect.midX, y: rect.midY)),
                              (.leftMouseDragged, NSPoint(x: rect.maxX, y: rect.maxY)),
                              (.leftMouseUp, NSPoint(x: rect.maxX, y: rect.maxY))] {
            let event = NSEvent.mouseEvent(
                with: type, location: editor.view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: editor.view.mouseDown(with: event)
            case .leftMouseDragged: editor.view.mouseDragged(with: event)
            default: editor.view.mouseUp(with: event)
            }
        }
    }

    /// What is left of a crop is what is edited now: it fits, but a detail isn't blown up.
    func testACropFitsTheWindow() throws {
        let large = try editor(3000, 2000)
        press("1", in: large.view)
        crop(large, to: NSRect(x: 100, y: 100, width: 1500, height: 1000))
        XCTAssertEqual(large.view.selectionRect.size, NSSize(width: 1500, height: 1000), "the crop went through")
        assertFits(large, "after a crop")

        // Undone, the whole picture is back in view, and again cropped so is the crop.
        large.view.undo()
        XCTAssertEqual(large.view.selectionRect.size, NSSize(width: 3000, height: 2000))
        assertFits(large, "after undo")
        large.view.redo()
        assertFits(large, "after redo")

        let detail = try editor(3000, 2000)
        press("1", in: detail.view)
        crop(detail, to: NSRect(x: 100, y: 100, width: 60, height: 40))
        XCTAssertEqual(detail.view.selectionRect.size, NSSize(width: 60, height: 40))
        XCTAssertEqual(detail.scrollView.magnification, 1, "a small crop is shown at its own size")
        XCTAssertEqual(detail.picture.midX, free.midX, accuracy: 1)
        XCTAssertEqual(detail.picture.midY, free.midY, accuracy: 1)
    }

    /// Four turns end where they began, also for a small picture that was enlarged.
    func testAPictureThatFillsTheWindowFillsItTurned() throws {
        for (width, height) in [(2000, 700), (200, 120)] {
            let editor = try editor(width, height)
            press("1", in: editor.view)
            let zoom = editor.scrollView.magnification
            for _ in 0..<4 {
                editor.view.rotateImage(.right)
                assertFits(editor, "\(width) × \(height) turned")
            }
            XCTAssertEqual(editor.scrollView.magnification, zoom, accuracy: 0.0001)
        }
    }

    /// The zoom and the place are the user's while the picture keeps its size, and when only
    /// a part of it is in view.
    func testOnlyAPictureThatWasInViewIsKeptThere() throws {
        let flipped = try editor(840, 500)
        flipped.view.fitEditorCanvasToWindow(maxMagnification: 1)
        let centered = flipped.picture, clip = flipped.scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX + 12, y: clip.bounds.minY - 9))
        let scrolled = flipped.picture
        XCTAssertNotEqual(scrolled, centered, "precondition: its margin leaves room to scroll")
        flipped.view.flipImageHorizontally()
        flipped.view.undo()
        XCTAssertEqual(flipped.picture, scrolled)

        let zoomedIn = try editor(1700, 1032)
        zoomedIn.scrollView.magnification = 2
        zoomedIn.view.rotateImage(.left)
        XCTAssertEqual(zoomedIn.scrollView.magnification, 2)
        zoomedIn.view.undo()
        XCTAssertEqual(zoomedIn.scrollView.magnification, 2)
    }
}
