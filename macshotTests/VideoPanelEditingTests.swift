import AppKit
import XCTest

/// The panel's fields, switches and colors while other things happen: undo, a
/// question that is cancelled, and work that finishes in the background.
@MainActor
final class VideoPanelEditingTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var window: Window!
    private var panel: VideoInspectorView!

    /// Never on the screen: a question is answered without being shown.
    private final class Window: NSWindow {
        var question: ((NSApplication.ModalResponse) -> Void)?
        override func beginSheet(_ sheet: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) { question = completionHandler }
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory, frames: 30)
        window = Window(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        panel = VideoInspectorView(document: document)
        panel.frame = window.contentLayoutRect
        window.contentView?.addSubview(panel)
    }

    override func tearDown() async throws {
        panel?.tearDown()
        document?.saveNow(synchronously: true)
        panel = nil
        window = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Fixtures

    private func all<T: NSView>(_ type: T.Type) -> [T] {
        func below(_ view: NSView) -> [T] { view.subviews.flatMap { ($0 as? T).map { [$0] } ?? below($0) } }
        return below(panel)
    }

    /// Lets everything run that waits for the main queue.
    private func settle() async throws {
        for _ in 0..<5 { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    private var editor: NSTextView? { window.firstResponder as? NSTextView }

    private func type(_ text: String) throws {
        let editor = try XCTUnwrap(editor)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func addCard() -> VideoInsertSegment {
        let card = InsertFixture.card(.gray, title: "Title", at: 0.5, for: 1)
        document.edit([.segments, .timing, .render]) { $0.inserts = [card] }
        document.select(.insert(card.id))
        return card
    }

    // MARK: Colors

    /// Drags through the picker's color field and back: what is chosen is the last color.
    private func drag(in picker: ColorPickerView) throws {
        let holder = NSWindow(contentRect: picker.frame, styleMask: .borderless, backing: .buffered, defer: true)
        holder.isReleasedWhenClosed = false
        holder.contentView?.addSubview(picker)
        // It lays itself out while it draws.
        picker.cacheDisplay(in: picker.bounds, to: try XCTUnwrap(picker.bitmapImageRepForCachingDisplay(in: picker.bounds)))
        func event(_ type: NSEvent.EventType, _ place: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: picker.convert(place, to: nil), modifierFlags: [], timestamp: 0, windowNumber: holder.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let start = NSPoint(x: picker.bounds.midX, y: 110)
        picker.mouseDown(with: try event(.leftMouseDown, start))
        for step in 0..<250 {
            picker.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: start.x + CGFloat(step % 60), y: start.y - CGFloat(step % 40))))
        }
        picker.mouseUp(with: try event(.leftMouseUp, start))
        picker.removeFromSuperview()
    }

    /// Every move of the mouse was a step to undo, and only 200 are kept: one
    /// color pushed out everything that was done before it.
    func testAColorIsOneStep() async throws {
        let text = VideoTextSegment(startTime: 0.2, endTime: 0.8)
        // Black has no colors to drag through.
        (text.bgColor, text.outlineColor) = (.init(r: 0.2, g: 0.4, b: 0.9, a: 1), .init(r: 0.9, g: 0.4, b: 0.2, a: 1))
        defer { VideoTextSegment(startTime: 0, endTime: 1).rememberStyle() }
        let card = InsertFixture.card(.gray, title: "Title", at: 0.5, for: 1)
        document.edit([.segments, .timing, .render]) { project in
            project.texts = [text]
            project.inserts = [card]
            project.look.frame.enabled = true
            project.look.frame.background.kind = .color
            project.look.frame.border = true
        }
        let gradient = {
            self.document.edit([.render]) { project in
                project.look.frame.background.kind = .gradient
                project.look.frame.background.gradientID = VideoCustomGradient.id
                project.look.frame.background.customGradient = project.look.frame.background.ownGradient
            }
            self.panel.rebuild()
        }
        for show in [{ self.panel.show(section: .background) }, gradient, { self.document.select(.text(text.id)) },
                     { self.document.select(.insert(card.id)) }] {
            show()
            try await settle()
            let count = all(ColorSwatchButton.self).count
            XCTAssertGreaterThan(count, 0)
            for index in 0..<count {
                let swatch = all(ColorSwatchButton.self)[index], name = "\(panel.titleLabel.stringValue): \(swatch.accessibilityLabel() ?? "") \(index)"
                let before = document.project.encoded()
                try drag(in: swatch.makePicker())
                XCTAssertNotEqual(document.project.encoded(), before, name)
                XCTAssertFalse(document.isInGesture, "\(name): an open step can't be undone")
                document.undo()
                XCTAssertEqual(document.project.encoded(), before, name)
                try await settle()
            }
        }
        XCTAssertTrue(document.canUndo, "what was done before the colors")
        document.undo()
        XCTAssertEqual(document.project.look.frame.background.kind, .color)
        document.undo()
        XCTAssertTrue(document.project.texts.isEmpty)
    }

    /// The picker stays open when the panel is rebuilt behind it.
    func testAColorIsStillSetWhenThePanelWasRebuilt() async throws {
        _ = addCard()
        let picker = try XCTUnwrap(all(ColorSwatchButton.self).first).makePicker(), before = document.project.encoded()
        panel.rebuild()
        try drag(in: picker)
        XCTAssertNotEqual(document.project.encoded(), before)
        document.undo()
        XCTAssertEqual(document.project.encoded(), before)
    }

    // MARK: Typing

    /// Captions, a pause search or an import that finished took the field away.
    /// The next letters were shortcuts then: C cut the video.
    func testTypingGoesOnWhenSomethingFinishes() async throws {
        let card = addCard()
        panel.editCardTitle()
        try type("Wel")
        let field = try XCTUnwrap(editor?.delegate as? NSTextField)
        XCTAssertTrue(panel.isInUse)
        panel.rebuildWhenFree()
        try await settle()
        XCTAssertTrue(field.currentEditor() === editor && field.window != nil, "still there")
        try type("come")
        XCTAssertEqual(document.project.inserts[0].card.title, "Welcome")

        // From one field to the next, as Tab goes, it still waits.
        let next = try XCTUnwrap(all(NSTextField.self).first { $0.isEditable && $0 !== field })
        window.makeFirstResponder(next)
        try await settle()
        XCTAssertTrue(next.currentEditor() === editor && next.window != nil)
        try type("Hello")

        window.makeFirstResponder(nil)
        XCTAssertFalse(panel.isInUse)
        try await settle()
        XCTAssertNil(next.window, "the panel shows now what finished")
        XCTAssertEqual(document.project.inserts[0].card.subtitle, "Hello")
        XCTAssertEqual(document.selection, .insert(card.id))

        let shown = all(NSTextField.self).first { $0.isEditable }
        panel.rebuildWhenFree()
        XCTAssertNil(shown?.window, "at once when nobody types")
    }

    /// A marker's name got into the project only when its field was left. Closed
    /// or quit before that, it was lost.
    func testAMarkersNameIsSavedWhileItIsTyped() throws {
        let marker = VideoMarker(time: 0.5)
        document.edit([.segments]) { $0.markers = [marker] }
        document.select(.marker(marker.id))
        window.makeFirstResponder(try XCTUnwrap(all(NSTextField.self).first { $0.isEditable }))
        try type("Intro ")
        XCTAssertEqual(document.project.markers.map(\.title), ["Intro"])
        XCTAssertEqual(editor?.string, "Intro ", "what is typed stays as it is")
        try type("two")
        panel.endTyping()
        XCTAssertEqual(document.project.markers.map(\.title), ["Intro two"])
        document.undo()
        XCTAssertEqual(document.project.markers.map(\.title), [""], "typed in one go, undone in one")
    }

    // MARK: Switches

    private func animateSwitch() throws -> NSSwitch {
        try XCTUnwrap(all(NSSwitch.self).first { $0.accessibilityLabel() == L("Animate") })
    }

    private var navigatorIsShown: Bool { all(VideoIconButton.self).contains { $0.toolTip == L("Next Keyframe") } }

    private func answer(_ response: NSApplication.ModalResponse) async throws {
        try XCTUnwrap(window.question)(response)
        window.question = nil
        try await settle()
    }

    /// After Cancel the switch showed off. Switched on again, it wrote the place
    /// the item has without its keyframes at the playhead: the item jumped.
    func testTheAnimateSwitchShowsWhatIsTrue() async throws {
        let frames = [(0.0, 0.1), (0.4, 0.3)].map { VideoKeyframe(time: $0.0, value: VideoTransformValue(offset: CGPoint(x: $0.1, y: 0))) }
        let drawing = VideoAnnotationSegment(startTime: 0.1, endTime: 0.9, canvasSize: CGSize(width: 320, height: 180),
            annotationData: try XCTUnwrap(AnnotationSerializer.encode([Annotation(tool: .line, startPoint: .zero, endPoint: NSPoint(x: 90, y: 60), color: .red, strokeWidth: 4)])))
        let overlay = VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a.png", startTime: 0.1, duration: 0.8, mediaDuration: 0,
                                          mediaSize: CGSize(width: 200, height: 100), rect: CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2))
        for selection in [VideoSelection.annotation(drawing.id), .overlay(overlay.id)] {
            func keyframes() -> [VideoKeyframe] {
                if case .overlay = selection { return document.project.overlays[0].keyframes }
                return document.project.annotations[0].keyframes
            }
            document.edit([.segments, .render]) { project in
                (drawing.keyframes, overlay.keyframes) = (frames, frames)
                (project.annotations, project.overlays) = ([drawing], [overlay])
            }
            document.select(selection)
            try await settle()
            XCTAssertEqual(try animateSwitch().state, .on)

            try animateSwitch().performClick(nil)
            try await answer(.alertSecondButtonReturn)
            XCTAssertEqual(try animateSwitch().state, .on, "\(selection): cancelled")
            XCTAssertEqual(keyframes(), frames)

            // The last keyframe deleted on the timeline, and back.
            document.edit([.render]) { $0.annotations[0].keyframes = []; $0.overlays[0].keyframes = [] }
            try await settle()
            XCTAssertEqual(try animateSwitch().state, .off, "\(selection): no keyframes left")
            XCTAssertFalse(navigatorIsShown)
            document.undo()
            try await settle()
            XCTAssertEqual(try animateSwitch().state, .on)
            XCTAssertTrue(navigatorIsShown)

            try animateSwitch().performClick(nil)
            try await answer(.alertFirstButtonReturn)
            XCTAssertEqual(try animateSwitch().state, .off)
            XCTAssertTrue(keyframes().isEmpty)
        }
    }
}
