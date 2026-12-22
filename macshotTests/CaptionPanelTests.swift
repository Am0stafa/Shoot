import AppKit
import XCTest

/// The Captions panel in a window of its own, for a take with captions.
@MainActor
struct CaptionPanelFixture {
    let document: VideoEditorDocument
    let window: NSWindow
    let panel: VideoInspectorView

    /// - Parameter given: A document instead of one that has no sound.
    static func open(_ captions: [VideoCaptionSegment], of given: VideoEditorDocument? = nil, in directory: URL,
                     for test: XCTestCase) async throws -> CaptionPanelFixture {
        var document = given
        if document == nil { document = try await InsertFixture.document(in: directory, frames: 180) }
        return try open(captions, of: XCTUnwrap(document), for: test)
    }

    private static func open(_ captions: [VideoCaptionSegment], of document: VideoEditorDocument, for test: XCTestCase) throws -> CaptionPanelFixture {
        document.edit([.render, .segments]) { $0.captions = captions }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700), styleMask: .titled, backing: .buffered, defer: true)
        let panel = VideoInspectorView(document: document)
        panel.frame = window.contentLayoutRect
        window.contentView?.addSubview(panel)
        panel.show(section: .captions)
        window.layoutIfNeeded()
        test.addTeardownBlock { @MainActor in
            window.makeFirstResponder(nil)
            panel.tearDown()
            document.saveNow(synchronously: true)
        }
        return CaptionPanelFixture(document: document, window: window, panel: panel)
    }

    /// A caption whose words share its time evenly.
    static func caption(_ start: Double, _ end: Double, _ text: String) -> VideoCaptionSegment {
        let words = CaptionWords.even(CaptionWords.ranges(in: text), from: CaptionMoment(source: start), to: CaptionMoment(source: end))
        return VideoCaptionSegment(startTime: start, endTime: end, text: text, words: words)
    }

    var style: VideoCaptionStyle { document.project.look.captions }

    func find<T: NSView>(_ type: T.Type, _ isWanted: (T) -> Bool = { _ in true }) -> T? { all(type).first(where: isWanted) }

    func all<T: NSView>(_ type: T.Type) -> [T] {
        func look(in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(look) }
        return look(in: panel)
    }

    func button(_ name: String) throws -> NSButton { try XCTUnwrap(find(NSButton.self) { $0.toolTip == name || $0.title == name }, name) }

    /// The row whose label says `name`.
    func row<T: NSView>(_ type: T.Type, _ name: String) throws -> T {
        try XCTUnwrap(find(type) { $0.subviews.contains { ($0 as? NSTextField)?.stringValue == name } }, name)
    }
}

/// Styling captions in their panel.
@MainActor
final class CaptionPanelTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func open(_ change: (inout VideoCaptionStyle) -> Void = { _ in }) async throws -> CaptionPanelFixture {
        let shown = try await CaptionPanelFixture.open([CaptionPanelFixture.caption(0, 2, "Hello world")], in: directory, for: self)
        shown.document.edit([.render]) { change(&$0.look.captions) }
        shown.panel.rebuild()
        return shown
    }

    func testReadyMadeStyles() async throws {
        let shown = try await open(), tiles = shown.all(CaptionStyleTile.self)
        XCTAssertEqual(tiles.map(\.preset), VideoCaptionPreset.allCases)
        XCTAssertEqual(tiles.map(\.isChosen), [true, false, false, false])
        let size = try shown.row(InspectorSliderRow.self, L("Size")).slider
        try XCTUnwrap(tiles.first { $0.preset == .boldSocial }).performClick(nil)
        XCTAssertEqual(shown.style, VideoCaptionPreset.boldSocial.style)
        XCTAssertEqual(tiles.map(\.isChosen), [false, true, false, false])
        XCTAssertEqual(size.doubleValue, 76, "the controls follow")
        size.doubleValue = 60
        size.sendAction(size.action, to: size.target)
        XCTAssertEqual(tiles.map(\.isChosen), [false, false, false, false], "changed by hand it is nobody's")
        // Undo builds the panel again.
        shown.document.undo()
        XCTAssertEqual(shown.all(CaptionStyleTile.self).map(\.isChosen), [false, true, false, false])
        shown.document.undo()
        XCTAssertEqual(shown.style, VideoCaptionStyle())

        // Each tile shows what its style looks like.
        let pictures = try tiles.map { tile -> Data in
            tile.frame.size = NSSize(width: 130, height: 70)
            tile.isChosen = false
            let picture = try XCTUnwrap(tile.bitmapImageRepForCachingDisplay(in: tile.bounds))
            // Without the name below it.
            tile.cacheDisplay(in: NSRect(x: 0, y: 0, width: 130, height: 50), to: picture)
            return try XCTUnwrap(picture.tiffRepresentation)
        }
        XCTAssertEqual(Set(pictures).count, 4)
    }

    func testOnlyRowsThatDoSomethingAreShown() async throws {
        let shown = try await open()
        func isShown(_ name: String) throws -> Bool { try !shown.row(NSStackView.self, name).isHidden }
        XCTAssertEqual(try ["Background color", "Outline color", "Highlight color"].map { try isShown(L($0)) }, [true, false, false])
        shown.document.edit([.render]) {
            $0.look.captions.background = false
            $0.look.captions.outline = 0.05
            $0.look.captions.highlight = .pill
        }
        XCTAssertEqual(try ["Background color", "Outline color", "Highlight color"].map { try isShown(L($0)) }, [false, true, true])
    }

    func testMovingCaptionsFromTheirPlace() async throws {
        let shown = try await open(), slider = try shown.row(InspectorSliderRow.self, L("Move up or down")).slider
        func drag(to value: Double) {
            slider.doubleValue = value
            slider.sendAction(slider.action, to: slider.target)
        }
        drag(to: 0.2)
        XCTAssertEqual(shown.style.offset, -0.2, accuracy: 0.0001, "up is to the right")
        XCTAssertEqual(slider.doubleValue, 0.2, accuracy: 0.0001)
        drag(to: 0.01)
        XCTAssertEqual(shown.style.offset, 0, "easy to put back")
    }

    func testAFontFromAnotherMac() async throws {
        let shown = try await open { $0.fontFamily = "Nowhere Sans" }
        let fonts = try shown.row(InspectorPopupRow.self, L("Font")).popupButton
        XCTAssertEqual(fonts.titleOfSelectedItem, String(format: L("%@ (not installed)"), "Nowhere Sans"))
        fonts.selectItem(withTitle: "Helvetica")
        fonts.sendAction(fonts.action, to: fonts.target)
        XCTAssertEqual(shown.style.fontFamily, "Helvetica")
        XCTAssertEqual(fonts.itemTitle(at: 0), L("System"))
    }
}
