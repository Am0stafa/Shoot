import Cocoa
import Vision
import XCTest

/// Automatic redaction from the pixels to the finished image, with the real
/// accurate model. Everything secret on these pages is written in red: where
/// red is left, a secret can be read.
@MainActor
final class AutoRedactReadingTests: XCTestCase {

    private struct Page {
        let image: NSImage
        let rows: [(rect: NSRect, text: String)]
    }

    private var random = SeededGenerator(seed: 4)

    /// The text between bars is the secret.
    private func lines() -> [String] {
        func token(_ count: Int, _ alphabet: String = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789") -> String {
            String((0..<count).map { _ in alphabet.randomElement(using: &random)! })
        }
        return [
            "export GITHUB_TOKEN=|ghp_" + token(36) + "|",
            "password: |Tr0ub4dor&3| # change me",
            "Contact |jane.doe@example.com| for access",
            "Authorization: Bearer |" + token(48) + "|",
            "ssh deploy@|192.168.10.42| -p 22",
            "card |4111 1111 1111 1111| ok",
            "call |(415) 555-0132| today",
            "SECRET_KEY=|" + token(40) + "|",
            "the build passed in 42 seconds",
        ]
    }

    /// A dark Retina screen with a block of text at each of `corners`, measured
    /// from the top left.
    private func page(_ size: NSSize, corners: [NSPoint]) -> Page {
        let font = NSFont(name: "Menlo", size: 12) ?? .systemFont(ofSize: 12)
        let red = NSColor(srgbRed: 1, green: 0.45, blue: 0.45, alpha: 1)
        var rows: [(rect: NSRect, text: String)] = []
        let image = ImageProbe.makeImage(width: Int(size.width) * 2, height: Int(size.height) * 2) { context in
            context.scaleBy(x: 2, y: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for corner in corners {
                for (index, line) in self.lines().enumerated() {
                    let text = NSMutableAttributedString()
                    for (part, string) in line.components(separatedBy: "|").enumerated() {
                        text.append(NSAttributedString(string: string, attributes: [
                            .font: font, .foregroundColor: part % 2 == 1 ? red : NSColor(white: 0.85, alpha: 1),
                        ]))
                    }
                    let origin = NSPoint(x: corner.x, y: size.height - corner.y - CGFloat(index + 1) * 21)
                    text.draw(at: origin)
                    rows.append((NSRect(origin: origin, size: text.size()).insetBy(dx: -2, dy: -2), line))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        image.size = size
        return Page(image: image, rows: rows)
    }

    /// Goes straight to the accurate model: the app reaches it through the OCR
    /// service, which unit tests don't have.
    private nonisolated static let accurately: AutoRedactor.TextReader = { image, _, completion in
        _ = VisionOCR.startTextRecognition(cgImage: image, recognitionLevel: .accurate) { result in
            AccurateTextModel.note(result)
            switch result {
            case .success(let lines): completion(lines, nil)
            case .failure(let error): completion([], error)
            }
        }
    }

    /// The page as it would be shared.
    private func redacted(_ page: Page, _ subject: AutoRedactor.Subject) throws -> NSImage {
        let bounds = NSRect(origin: .zero, size: page.image.size)
        let done = expectation(description: "redacted")
        var result: AutoRedactor.Outcome?
        AutoRedactor.run(.init(subject: subject, image: page.image, imageBounds: bounds, area: bounds, cover: .solid,
                               color: .black), readText: Self.accurately) { outcome in
            result = outcome
            done.fulfill()
        }
        // Compiling the accurate model the first time takes up to a minute.
        wait(for: [done], timeout: 120)
        switch result {
        case .found(let censors): return try XCTUnwrap(AnnotationCompositor.render(censors, over: page.image))
        case .failed: try AccurateTextModel.reportFailure("Reading the page"); return page.image
        case .nothing, nil: XCTFail("Nothing was redacted"); return page.image
        }
    }

    /// The lines with red pixels in them.
    private func readable(_ page: Page, in image: NSImage) throws -> [String] {
        let pixels = try XCTUnwrap(image.backingCGImage)
        let width = pixels.width, height = pixels.height
        let scale = CGFloat(width) / image.size.width
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes.withUnsafeBufferPointer { data in
            page.rows.filter { row in
                let area = CGRect(x: row.rect.minX * scale, y: row.rect.minY * scale, width: row.rect.width * scale,
                                  height: row.rect.height * scale).integral
                    .intersection(CGRect(x: 0, y: 0, width: width, height: height))
                for y in Int(area.minY)..<Int(area.maxY) {
                    for x in Int(area.minX)..<Int(area.maxX) {
                        let at = ((height - 1 - y) * width + x) * 4
                        if Int(data[at]) - Int(max(data[at + 1], data[at + 2])) > 40 { return true }
                    }
                }
                return false
            }.map(\.text)
        }
    }

    func testNothingSecretIsLeftOnAPage() throws {
        let page = page(NSSize(width: 620, height: 220), corners: [NSPoint(x: 12, y: 8)])
        XCTAssertEqual(try readable(page, in: page.image).count, 8, "the page has nothing to find")
        for subject in [AutoRedactor.Subject.sensitiveText, .allText] {
            XCTAssertEqual(try readable(page, in: redacted(page, subject)), [], "\(subject)")
        }
    }

    /// Vision reads nothing at all in a capture this large when it gets it whole.
    func testNothingSecretIsLeftOnALargeCapture() throws {
        let page = page(NSSize(width: 2560, height: 1440),
                        corners: [NSPoint(x: 20, y: 30), NSPoint(x: 1010, y: 640), NSPoint(x: 2050, y: 1220)])
        for subject in [AutoRedactor.Subject.sensitiveText, .allText] {
            XCTAssertEqual(try readable(page, in: redacted(page, subject)), [], "\(subject)")
        }
    }
}
