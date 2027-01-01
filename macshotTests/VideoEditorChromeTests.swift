import AppKit
import XCTest

/// Studio's buttons and keys where they are easily forgotten: in the lowest
/// window, with nothing to do, and with names of any width.
@MainActor
final class VideoEditorChromeTests: XCTestCase {

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { view in (view as? T).map { [$0] } ?? views(type, in: view) }
    }

    func testAButtonWithNothingToDoIsDimmerThanTheOthers() throws {
        func opacity(of fill: NSColor, enabled: Bool) throws -> CGFloat {
            let button = VideoPillButton(title: "Zoom", symbol: nil, target: nil, action: nil)
            button.fill = fill
            button.isEnabled = enabled
            button.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
            let rep = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
            button.cacheDisplay(in: button.bounds, to: rep)
            // Between the rounded corner and the title.
            return try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 12, y: rep.pixelsHigh / 2)).alphaComponent
        }
        for fill in [VideoEditorStyle.control, VideoEditorStyle.accent] {
            let enabled = try opacity(of: fill, enabled: true), disabled = try opacity(of: fill, enabled: false)
            XCTAssertGreaterThan(disabled, 0)
            XCTAssertLessThan(disabled, enabled * 0.6)
        }
    }

    func testEverySectionIsInReachInTheLowestWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await InsertFixture.document(in: directory)
        let panel = VideoInspectorView(document: document)
        defer {
            panel.tearDown()
            document.saveNow(synchronously: true)
        }
        let titles = VideoInspectorView.Section.allCases.map(\.title)
        // What is left for the panel in a window of the smallest size, and in a tall one.
        for (height, buttonHeight) in [(300, 24...38), (700, 38...38)] as [(CGFloat, ClosedRange<CGFloat>)] {
            panel.frame = NSRect(x: 0, y: 0, width: VideoInspectorView.railWidth + VideoInspectorView.panelWidth, height: height)
            panel.layoutSubtreeIfNeeded()
            let frames = titles.compactMap { title in
                views(VideoIconButton.self, in: panel).first { $0.toolTip == title }.map { $0.convert($0.bounds, to: panel) }
            }
            XCTAssertEqual(frames.count, titles.count)
            for (frame, title) in zip(frames, titles) {
                XCTAssertTrue(panel.bounds.contains(frame), "\(title) at \(height)")
                XCTAssertTrue(buttonHeight.contains(frame.height.rounded()), "\(title) is \(frame.height) high at \(height)")
            }
            for (above, below) in zip(frames, frames.dropFirst()) { XCTAssertGreaterThan(above.minY, below.maxY) }
        }
    }

    func testEveryKeyCanBeReadBesideWhatItDoes() throws {
        let view = VideoShortcutsView()
        view.layoutSubtreeIfNeeded()
        let grids = views(NSGridView.self, in: view)
        XCTAssertEqual(grids.map(\.numberOfRows), VideoShortcutsView.columns.joined().map(\.rows.count))
        for grid in grids {
            for row in 0..<grid.numberOfRows {
                let keys = try XCTUnwrap(grid.cell(atColumnIndex: 0, rowIndex: row).contentView)
                let title = try XCTUnwrap(grid.cell(atColumnIndex: 1, rowIndex: row).contentView)
                XCTAssertEqual(keys.frame.midY, title.frame.midY, accuracy: 1)
                XCTAssertLessThanOrEqual(keys.frame.maxX, title.frame.minX)
                for key in views(NSTextField.self, in: keys) {
                    XCTAssertGreaterThanOrEqual(key.frame.width + 0.5, key.intrinsicContentSize.width, "“\(key.stringValue)” is cut off")
                }
            }
        }
    }
}
