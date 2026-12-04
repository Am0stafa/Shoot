import AppKit
import XCTest

/// macOS 27 hides menu item images unless an item asks to keep its image. In
/// the preview and history context menus the app icons under Open With and the
/// service icons under Share are what people pick by, so they keep theirs.
@MainActor
final class ImageContextMenuTests: XCTestCase {

    private var directory: URL!
    private var fileURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-context-menu-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("capture.png")
        let image = ImageProbe.solidImage(width: 8, height: 8)
        let png = try XCTUnwrap(ImageProbe.bitmap(from: image)?.representation(using: .png, properties: [:]))
        try png.write(to: fileURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func itemsWithImages(in root: NSMenuItem) -> [NSMenuItem] {
        (root.submenu?.items ?? []).filter { $0.image != nil }
    }

    private func assertKeepsItsImage(_ item: NSMenuItem, file: StaticString = #filePath, line: UInt = #line) {
        if #available(macOS 27.0, *) {
            XCTAssertEqual(item.value(forKey: "preferredImageVisibility") as? Int, NSMenuItem.imageVisibilityVisible,
                           "\"\(item.title)\" would show no icon on macOS 27", file: file, line: line)
        }
        XCTAssertNotNil(item.image, file: file, line: line)
    }

    func testOpenWithKeepsTheAppIcons() throws {
        let root = ImageContextMenu.openWithItem(fileURL: fileURL, target: self, action: Selector(("openWith:")))
        let apps = itemsWithImages(in: root)
        guard !apps.isEmpty else { throw XCTSkip("no app on this Mac opens PNG files") }
        for app in apps { assertKeepsItsImage(app) }
    }

    func testShareKeepsTheServiceIcons() throws {
        let root = ImageContextMenu.shareItem(fileURL: fileURL, target: self, action: Selector(("share:")))
        let services = itemsWithImages(in: root)
        guard !services.isEmpty else { throw XCTSkip("no share service on this Mac takes a PNG") }
        for service in services { assertKeepsItsImage(service) }
    }
}
