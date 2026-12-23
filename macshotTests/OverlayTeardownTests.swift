import Cocoa
import XCTest

/// In the app, a class without a deinitializer of its own gets one from the compiler that goes
/// through the Swift runtime. The one of macOS 15 can crash there when a capture's objects are
/// released (swiftlang/swift#88036). It happens on that system only, so this reads the sources.
@MainActor
final class OverlayTeardownTests: XCTestCase {

    /// The Swift objects a value holds that aren't AppKit's.
    private func plainObjects(in value: Any) -> [AnyObject] {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .optional, .collection, .dictionary, .tuple: return mirror.children.flatMap { plainObjects(in: $0.value) }
        case .class: return value is NSObject ? [] : [value as AnyObject]
        default: return []
        }
    }

    func testWhatAnOverlayOwnsHasADeinitializerOfItsOwn() throws {
        let view = OverlayView()
        _ = view.toolHandlers
        let owned = Mirror(reflecting: view).children.flatMap { plainObjects(in: $0.value) }
        var names = Set(owned.map { String(describing: type(of: $0)) })
        XCTAssertTrue(names.isSuperset(of: ["TextEditingController", "PresetSession", "ArrowToolHandler", "MoveAreaToolHandler"]), "\(names)")
        // The view has these only while a page is captured.
        names.formUnion(["ScrollCaptureControls", "ScrollCaptureController", "ScrollCapturePreviewPanel", "PointerMovementHold"])
        names.formUnion(["Annotation", "OverlayWindowController"])

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent("macshot"), includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                guard let range = line.range(of: #"\bclass \w+"#, options: .regularExpression),
                      let name = names.remove(String(line[range].dropFirst("class ".count))) else { continue }
                let end = String(line.prefix { $0 == " " }) + "}"
                let body = lines[index...].prefix { $0 != end }
                XCTAssertTrue(body.contains { $0.contains("deinit {") }, "\(name) needs `deinit {}`, see Annotation")
            }
        }
        XCTAssertEqual(names, [], "not found in the sources")
    }
}
