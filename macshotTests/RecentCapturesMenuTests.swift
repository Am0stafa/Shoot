import Cocoa
import XCTest

/// Recent Captures in the menu bar menu, driven through the real menu: rows
/// are clicked with `performActionForItem`.
@MainActor
final class RecentCapturesMenuTests: XCTestCase {

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared  // sends the rows' actions
    }

    /// Stands in for the app delegate and looks the clicked row up in
    /// `history`, as it is at the time of the click.
    private final class Clicks: NSObject {
        var history: [HistoryEntry] = []
        private(set) var copied: [String?] = []
        private(set) var openedPanel = 0
        @objc func copyEntry(_ sender: NSMenuItem) {
            copied.append(RecentCapturesMenu.entry(for: sender, in: history)?.id)
        }
        @objc func showPanel() { openedPanel += 1 }
        @objc func clear() {}
    }

    private func entry(_ id: String) -> HistoryEntry {
        HistoryEntry(id: id, fileExtension: "png", timestamp: Date(), pixelWidth: 80, pixelHeight: 60, thumbnail: nil)
    }

    private func menu(of clicks: Clicks, thumbnail: @escaping (HistoryEntry) -> NSImage? = { _ in nil }) -> NSMenu {
        let menu = NSMenu()
        RecentCapturesMenu.fill(menu, with: clicks.history, target: clicks,
                                actions: .init(copy: #selector(Clicks.copyEntry(_:)), showPanel: #selector(Clicks.showPanel),
                                               clear: #selector(Clicks.clear)),
                                thumbnail: thumbnail)
        return menu
    }

    /// The history gained a capture while the menu was open: the rows kept
    /// their place on screen, but every entry moved down by one.
    func testARowCopiesTheCaptureItShows() {
        let clicks = Clicks()
        clicks.history = [entry("b"), entry("a")]
        let menu = menu(of: clicks)

        clicks.history.insert(entry("c"), at: 0)
        menu.performActionForItem(at: 0)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(clicks.copied, ["b", "a"])

        clicks.history = [entry("c"), entry("a")]
        menu.performActionForItem(at: 0)
        XCTAssertEqual(clicks.copied.last, .some(nil), "a deleted capture must not turn into the one next to it")
    }

    func testALongHistoryEndsInTheHistoryPanel() throws {
        let clicks = Clicks()
        clicks.history = (0..<500).map { entry("\($0)") }
        var thumbnails = 0
        let menu = menu(of: clicks) { _ in thumbnails += 1; return nil }
        let limit = RecentCapturesMenu.maximumEntries
        XCTAssertEqual(menu.items.filter { $0.action == #selector(Clicks.copyEntry(_:)) }.count, limit)
        XCTAssertEqual(thumbnails, limit, "no thumbnail is read for a capture that isn't listed")

        let panelRow = try XCTUnwrap(menu.items.firstIndex { $0.action == #selector(Clicks.showPanel) })
        menu.performActionForItem(at: panelRow)
        XCTAssertEqual(clicks.openedPanel, 1)

        clicks.history = Array(clicks.history.prefix(limit))
        XCTAssertFalse(self.menu(of: clicks).items.contains { $0.action == #selector(Clicks.showPanel) },
                       "nothing was left out")
    }

    func testRowsShowTheirThumbnailOnEveryMacOS() throws {
        let clicks = Clicks()
        clicks.history = [entry("a")]
        let thumbnail = ImageProbe.solidImage(width: 36, height: 24)
        let row = try XCTUnwrap(menu(of: clicks) { _ in thumbnail }.items.first)
        XCTAssertIdentical(row.image, thumbnail)
        if #available(macOS 27.0, *) {
            XCTAssertEqual(row.value(forKey: "preferredImageVisibility") as? Int, NSMenuItem.imageVisibilityVisible)
        }
    }

    func testAnEmptyHistorySaysSo() {
        let menu = menu(of: Clicks())
        XCTAssertEqual(menu.items.map(\.isEnabled), [false])
        XCTAssertNil(menu.items.first?.action)
    }
}
