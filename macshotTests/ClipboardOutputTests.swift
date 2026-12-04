import AppKit
import ImageIO
import XCTest

@MainActor
final class ClipboardOutputTests: XCTestCase {
    private func bytes(_ image: NSImage) throws -> Data {
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let normalized = try HistoryImageSnapshot.Image.render(pixels, width: pixels.width, height: pixels.height)
        return try XCTUnwrap(normalized.dataProvider?.data) as Data
    }

    func testClipboardFlavorsKeepRedactionsWhileRawHistoryKeepsSource() throws {
        let view = EditorView(frame: CGRect(x: 0, y: 0, width: 80, height: 60))
        view.screenshotImage = ImageProbe.solidImage(width: 160, height: 120, color: NSColor.white.cgColor)
        view.screenshotImage?.size = view.bounds.size
        view.showToolbars = false
        view.applySelection(view.bounds)
        view.annotations = [Annotation(tool: .filledRectangle, startPoint: CGPoint(x: 10, y: 10),
            endPoint: CGPoint(x: 50, y: 50), color: .black, strokeWidth: 2)]
        let composite = try XCTUnwrap(view.captureSelectedRegion())
        let raw = try XCTUnwrap(view.captureSelectedRegionRaw())
        XCTAssertLessThan(try XCTUnwrap(ImageProbe.pixelColor(composite, x: 40, y: 40)).redComponent, 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(ImageProbe.pixelColor(raw, x: 40, y: 40)).redComponent, 0.99)
        let prepared = try ImageEncoder.PreparedImage(composite)
        for representation in ImageEncoder.clipboardRepresentations(for: prepared, includeConfiguredFormat: false) {
            let decoded = try XCTUnwrap(NSImage(data: representation.data))
            XCTAssertLessThan(try XCTUnwrap(ImageProbe.pixelColor(decoded, x: 40, y: 40)).redComponent, 0.01)
        }
        view.reset()
    }

    func testClipboardPNGKeepsAlphaWideGamutAndPixels() throws {
        for colorSpace in [CGColorSpace(name: CGColorSpace.sRGB)!, CGColorSpace(name: CGColorSpace.displayP3)!] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                bytesPerRow: 64 * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 0.25, 0.5, 0.4])!)
            context.fill(CGRect(x: 4, y: 6, width: 40, height: 30))
            let pixels = try XCTUnwrap(context.makeImage())
            let expected = try XCTUnwrap(ImageEncoder.encodeWithCGImageDestination(
                cgImage: pixels, type: "public.png", lossyQuality: nil))
            let actual = try XCTUnwrap(ImageEncoder.encodeClipboardPNG(pixels))
            XCTAssertEqual(try bytes(try XCTUnwrap(NSImage(data: actual))),
                           try bytes(try XCTUnwrap(NSImage(data: expected))))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(actual as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.colorSpace?.name, pixels.colorSpace?.name)
        }
    }

    func testCopyFreezesPixelsAndPublishesImmediatelyReadableFormats() throws {
        let board = NSPasteboard(name: .init("macshot.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let source = ImageProbe.quadrantImage(width: 64, height: 48)
        let expected = try bytes(source)
        let copied = expectation(description: "Copied")
        withDefaults(["imageFormat": "png", "clipboardIncludesImageFormat": false, "downscaleRetina": false]) {
            ImageEncoder.copyToClipboard(source, pasteboard: board) { success in
                XCTAssertTrue(success)
                for type in [NSPasteboard.PasteboardType.png, .tiff] {
                    do {
                        let decoded = try XCTUnwrap(NSImage(data: try XCTUnwrap(board.data(forType: type))))
                        XCTAssertEqual(try self.bytes(decoded), expected)
                    } catch { XCTFail("\(error)") }
                }
                copied.fulfill()
            }
            source.size = NSSize(width: 1, height: 1)
            source.removeRepresentation(source.representations[0])
            wait(for: [copied], timeout: 10)
        }
    }

    func testPendingCopyCannotOverwriteExternalPasteboardChange() {
        let board = NSPasteboard(name: .init("macshot.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let completed = expectation(description: "Abandoned")
        ImageEncoder.copyToClipboard(ImageProbe.quadrantImage(), pasteboard: board) { success in
            XCTAssertFalse(success)
            XCTAssertEqual(board.string(forType: .string), "newer user clipboard")
            completed.fulfill()
        }
        board.clearContents()
        board.setString("newer user clipboard", forType: .string)
        wait(for: [completed], timeout: 10)
    }

    func testLatestCopyWinsWhenRequestsOverlap() {
        let board = NSPasteboard(name: .init("macshot.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let old = expectation(description: "Superseded")
        let newest = expectation(description: "Newest")
        withDefaults(["imageFormat": "png", "clipboardIncludesImageFormat": false, "downscaleRetina": false]) {
            ImageEncoder.copyToClipboard(ImageProbe.quadrantImage(), pasteboard: board) { success in
                XCTAssertFalse(success)
                old.fulfill()
            }
            ImageEncoder.copyToClipboard(ImageProbe.solidImage(color: NSColor.black.cgColor), pasteboard: board) { success in
                XCTAssertTrue(success)
                let image = board.data(forType: .png).flatMap { NSImage(data: $0) }
                XCTAssertEqual(image.flatMap { ImageProbe.pixelColor($0, x: 2, y: 2) }?.redComponent, 0)
                newest.fulfill()
            }
            wait(for: [old, newest], timeout: 10)
        }
    }
}
