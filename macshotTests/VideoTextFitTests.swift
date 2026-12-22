import AppKit
import XCTest

/// A text in a picture that is narrower than the one it was made for: it wraps
/// and gets smaller before a word is broken or cut off.
@MainActor
final class VideoTextFitTests: XCTestCase {
    private func spec(_ text: String, size: Double = 64, width: Int, height: Int, reference: Int = 1080, wraps: Bool = true) -> VideoTextRasterizer.Spec {
        let segment = VideoTextSegment(startTime: 0, endTime: 1, text: text, fontSize: size, bgStyle: .none)
        return VideoTextRasterizer.spec(for: segment, pixelWidth: width, pixelHeight: height, renderHeight: reference, wraps: wraps)
    }

    private func font(_ spec: VideoTextRasterizer.Spec, _ size: CGFloat) -> NSFont {
        VideoTextRasterizer.font(family: spec.fontFamily, size: size, bold: spec.bold, italic: spec.italic)
    }

    /// The rows of the picture that have something on them.
    private func lines(_ spec: VideoTextRasterizer.Spec) throws -> [Range<Int>] {
        let picture = try XCTUnwrap(VideoTextRasterizer.render(spec))
        var bytes = [UInt8](repeating: 0, count: picture.width * picture.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: picture.width * 4,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        var lines: [Range<Int>] = [], start: Int?
        for y in 0..<picture.height {
            let isDrawn = (0..<picture.width).contains { bytes[(y * picture.width + $0) * 4 + 3] > 60 }
            if isDrawn, start == nil { start = y }
            if !isDrawn, let from = start { lines.append(from..<y); start = nil }
        }
        if let from = start { lines.append(from..<picture.height) }
        return lines
    }

    func testATextThatFitsKeepsItsSize() {
        XCTAssertEqual(VideoTextRasterizer.fittedSize(spec("Title", width: 600, height: 120), upTo: 64), 64)
        XCTAssertEqual(VideoTextRasterizer.fittedSize(spec("", width: 600, height: 120), upTo: 64), 64)
        // Two lines, where there is room for them.
        XCTAssertEqual(VideoTextRasterizer.fittedSize(spec("Open settings", width: 300, height: 200), upTo: 64), 64)
    }

    func testNoWordIsBroken() {
        // A word that is wider than the box at the size that was asked for.
        for text in ["Internationalization", "Set up Internationalization now", "Benutzerkontensteuerung aktivieren"] {
            let spec = spec(text, width: 400, height: 300), size = VideoTextRasterizer.fittedSize(spec, upTo: 90)
            XCTAssertLessThan(size, 90, text)
            for word in text.split(separator: " ") {
                let width = (String(word) as NSString).size(withAttributes: [.font: font(spec, size)]).width
                XCTAssertLessThanOrEqual(width, 400 - 2 * 0.18 * size + 0.01, "\(word) in \(text)")
            }
            // And it isn't smaller than it has to be.
            let longest = text.split(separator: " ").map { (String($0) as NSString).size(withAttributes: [.font: font(spec, size + 1)]).width }.max() ?? 0
            XCTAssertGreaterThan(longest, 400 - 2 * 0.18 * (size + 1) - 1, text)
        }
    }

    func testALanguageWithoutSpacesWrapsAtItsOwnBreaks() {
        let spec = spec("録画した動画を縦長のクリップにして共有します", width: 300, height: 400)
        // As one word it would have to be tiny.
        XCTAssertGreaterThan(VideoTextRasterizer.fittedSize(spec, upTo: 48), 40)
    }

    func testAllOfItShows() throws {
        let text = "What is new in this release and where to find it"
        let cut = try lines(spec(text, width: 480, height: 110, wraps: false)), all = try lines(spec(text, width: 480, height: 110))
        XCTAssertEqual(cut.count, 1, "on a background it is cut off, as it always was")
        XCTAssertGreaterThanOrEqual(all.count, 2)
        // Every line is whole: they are about as high as each other.
        let heights = all.map(\.count)
        XCTAssertGreaterThan(try XCTUnwrap(heights.min()), try XCTUnwrap(heights.max()) / 2, "\(all)")
        XCTAssertGreaterThan(all[0].lowerBound, 0)
        XCTAssertLessThan(all[all.count - 1].upperBound, 110)
    }

    func testTheSameTextIsTheSameAtEverySize() throws {
        // The preview is smaller than the file: both wrap at the same words, although
        // the system font is wider for its size when it is small.
        for text in ["Three steps to a faster start", "What is new in this release and where to find it", "Internationalization"] {
            let small = try lines(spec(text, width: 243, height: 86, reference: 304)), large = try lines(spec(text, width: 864, height: 307, reference: 1080))
            XCTAssertEqual(small.count, large.count, text)
            for (a, b) in zip(small, large) {
                XCTAssertEqual(CGFloat(a.lowerBound), CGFloat(b.lowerBound) / 1080 * 304, accuracy: 1.5, text)
                XCTAssertEqual(CGFloat(a.upperBound), CGFloat(b.upperBound) / 1080 * 304, accuracy: 1.5, text)
            }
        }
    }
}
