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

    /// A block of text at each of `corners`.
    private func page(_ size: NSSize, corners: [NSPoint]) -> Page {
        page(size, texts: corners.flatMap { corner in
            lines().enumerated().map { ($0.element, NSPoint(x: corner.x, y: corner.y + CGFloat($0.offset + 1) * 21)) }
        })
    }

    /// A dark Retina screen with each text at its place, measured from the top left.
    private func page(_ size: NSSize, texts: [(text: String, place: NSPoint)]) -> Page {
        let font = NSFont(name: "Menlo", size: 12) ?? .systemFont(ofSize: 12)
        let red = NSColor(srgbRed: 1, green: 0.45, blue: 0.45, alpha: 1)
        var rows: [(rect: NSRect, text: String)] = []
        let image = ImageProbe.makeImage(width: Int(size.width) * 2, height: Int(size.height) * 2) { context in
            context.scaleBy(x: 2, y: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (line, place) in texts {
                let text = NSMutableAttributedString()
                for (part, string) in line.components(separatedBy: "|").enumerated() {
                    text.append(NSAttributedString(string: string, attributes: [
                        .font: font, .foregroundColor: part % 2 == 1 ? red : NSColor(white: 0.85, alpha: 1),
                    ]))
                }
                let origin = NSPoint(x: place.x, y: size.height - place.y)
                text.draw(at: origin)
                rows.append((NSRect(origin: origin, size: text.size()).insetBy(dx: -2, dy: -2), line))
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
            completion(result.map { OCRReading(lines: $0, isAccurate: true) })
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
        case .nothing, .incomplete, nil: XCTFail("Nothing was redacted"); return page.image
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

    /// Nothing about these says that they are secrets, only the names beside and
    /// above them. Where those are, and what counts as one line, is up to Vision.
    func testNothingSecretIsLeftInFormsAndTables() throws {
        func column(_ x: CGFloat, _ y: CGFloat, spacing: CGFloat = 21, _ texts: String...) -> [(text: String, place: NSPoint)] {
            texts.enumerated().map { ($0.element, NSPoint(x: x, y: y + CGFloat($0.offset) * spacing)) }
        }
        let texts = [
            column(20, 30, spacing: 24, "Email", "jane", "Password", "|swordfish|", "Remember me"),
            column(300, 30, spacing: 26, "Server", "Database password", "API key", "Port"),
            column(470, 30, spacing: 26, "db1", "|hunter2|", "|k3y-9f22-ab|", "5432"),
            column(640, 30, spacing: 26, "    User:", "Password:"), column(730, 30, spacing: 26, "jane", "|Winter 2024!|"),
            column(20, 190, spacing: 24, "User", "jane", "joe", "anna"),
            column(180, 190, spacing: 24, "Password", "|hunter2|", "|swordfish|", "|Winter2024!|"),
            column(340, 190, spacing: 24, "Role", "Admin", "Editor", "Viewer"),
            column(20, 330, spacing: 17, " id │ email │ password", "────┼───────┼───────────", "  1 │ jane  │ |swordfish|",
                   "  2 │ joe   │ |open sesame|"),
            column(500, 190, "- name: DB_PASSWORD", "  value: |swordfish|"),
            column(500, 260, "machine api.test", "  login jane", "  password |swordfish|"),
            column(500, 350, "$ docker login -u jane --password |hunter2|", "$ mysql -h db1 -u root -p|hunter2| shop",
                   "$ sshpass -p |hunter2| ssh db1"),
        ].flatMap { $0 }
        let page = page(NSSize(width: 860, height: 440), texts: texts)
        let secrets = texts.filter { $0.text.contains("|") }.map(\.text)
        XCTAssertEqual(try readable(page, in: page.image), secrets)
        XCTAssertEqual(try readable(page, in: redacted(page, .sensitiveText)), [])
    }
}
