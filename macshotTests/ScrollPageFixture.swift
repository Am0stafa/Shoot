import CoreGraphics
import XCTest

/// A page for scroll capture tests: every row is different and always looks the
/// same at the same place, with the things real pages lay over their content.
/// All coordinates are pixels from the top left.
struct ScrollPage {

    enum Content {
        /// Lines of words, never the same twice.
        case text
        /// Rows that differ only in a small number at their end (a table, a log).
        case rows
        /// A line of text every hundred pixels, blank between.
        case sparse
        /// Pictures with a caption, as in a gallery.
        case pictures
        /// Posts of different lengths, each with the same row of buttons under it.
        case feed
    }

    var width = 360
    /// Height of what is on screen at once.
    var viewport = 300
    var length = 3000
    var content = Content.text
    /// A header that stays at the top and lets the page shine through.
    var header = 0
    /// A bar that stays at the bottom.
    var banner = 0
    /// A bar that stays at the bottom and lets the page shine through.
    var glass = 0
    /// A bar that stays at the bottom, with nothing in it.
    var plain = 0
    /// Columns at the left and right that aren't part of the text.
    var leftSide = 0
    var rightSide = 0
    /// How far the sides move for each pixel the page moves (0: they stay put).
    var sideRate = 0.0
    /// Where the sides stop, as a sidebar does that sticks to the top.
    var sideEnd = Int.max
    /// A part of the page that looks different at every `moment`.
    var video: CGRect?

    var end: Int { max(0, length - viewport) }

    /// What the screen shows with the page scrolled to `offset`. Past the end
    /// there is only background, as when a page is pulled too far.
    func frame(at offset: Int, moment: Int = 0) -> CGImage {
        Self.draw(width: width, height: viewport) { context in
            drawContent(context, offset: offset, height: viewport, moment: moment)
            drawSides(context, offset: offset, height: viewport)
            drawOverlays(context, height: viewport)
        }
    }

    /// The content column alone, from top to bottom, without header, sides and
    /// banner: what a capture has to show between them.
    func whole(rows: Int? = nil, moment: Int = 0) -> CGImage {
        let rows = rows ?? length
        return Self.draw(width: width, height: rows) { drawContent($0, offset: 0, height: rows, moment: moment) }
    }

    var contentColumns: Range<Int> { leftSide..<(width - rightSide) }

    static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        body(context)
        return context.makeImage()!
    }

    // MARK: - Drawing

    private struct Words {
        var seed: UInt64
        init(_ value: Int) { seed = UInt64(bitPattern: Int64(value)) &* 6364136223846793005 &+ 1442695040888963407 }
        mutating func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33)
        }
    }

    private static func words(_ context: CGContext, line: Int, y: Int, columns: Range<Int>, height: Int = 11) {
        var random = Words(line)
        var x = columns.lowerBound + 8 + random.next() % 14
        while x < columns.upperBound - 14 {
            let w = min(8 + random.next() % 34, columns.upperBound - 8 - x)
            context.setFillColor(CGColor(gray: CGFloat(random.next() % 70) / 255, alpha: 1))
            context.fill(CGRect(x: x, y: y, width: w, height: height))
            x += w + 5 + random.next() % 9
        }
    }

    private func drawContent(_ context: CGContext, offset: Int, height: Int, moment: Int) {
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: width, height: max(0, min(height, length - offset))))
        let columns = contentColumns
        let lineHeight = content == .sparse ? 100 : content == .pictures ? 170 : 22
        for line in max(0, offset / lineHeight - 1)...((offset + height) / lineHeight + 1) {
            let y = line * lineHeight - offset
            switch content {
            case .feed:
                var post = Words(line / 7)
                let isButtons = line % 7 == 3 + post.next() % 4
                Self.words(context, line: isButtons ? 5 : line, y: y + 6, columns: columns)
            case .text, .sparse:
                Self.words(context, line: line, y: y + 6, columns: columns)
            case .rows:
                Self.words(context, line: 3, y: y + 6, columns: columns.lowerBound..<(columns.upperBound - 34))
                Self.words(context, line: line, y: y + 6, columns: (columns.upperBound - 44)..<columns.upperBound)
            case .pictures:
                var random = Words(line)
                for tile in 0..<48 {
                    let side = (columns.count - 16) / 8
                    context.setFillColor(CGColor(srgbRed: CGFloat(random.next() % 255) / 255, green: CGFloat(random.next() % 255) / 255,
                                                 blue: CGFloat(random.next() % 255) / 255, alpha: 1))
                    context.fill(CGRect(x: columns.lowerBound + 8 + tile % 8 * side, y: y + 8 + tile / 8 * 22, width: side, height: 22))
                }
                Self.words(context, line: line, y: y + 146, columns: columns)
            }
        }
        if let video {
            var random = Words(moment + 9_001)
            context.setFillColor(CGColor(gray: 0.2, alpha: 1))
            context.fill(video.offsetBy(dx: 0, dy: CGFloat(-offset)))
            for row in 0..<Int(video.height / 16) {
                for column in 0..<Int(video.width / 16) {
                    context.setFillColor(CGColor(gray: CGFloat(random.next() % 255) / 255, alpha: 1))
                    context.fill(CGRect(x: video.minX + CGFloat(column * 16), y: video.minY + CGFloat(row * 16 - offset), width: 16, height: 16))
                }
            }
        }
        context.restoreGState()
    }

    private func drawSides(_ context: CGContext, offset: Int, height: Int) {
        let own = min(sideEnd, Int((Double(offset) * sideRate).rounded()))
        for (columns, first) in [(0..<leftSide, 40_000), ((width - rightSide)..<width, 70_000)] where !columns.isEmpty {
            for line in max(0, own / 26 - 1)...((own + height) / 26 + 1) {
                Self.words(context, line: first + line, y: line * 26 - own + 7, columns: columns, height: 10)
            }
        }
    }

    private func drawOverlays(_ context: CGContext, height: Int) {
        if header > 0 {
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.12, blue: 0.25, alpha: 0.85))
            context.fill(CGRect(x: 0, y: 0, width: width, height: header))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 14, y: header / 2 - 5, width: 60, height: 10))
        }
        if glass > 0 {
            context.setFillColor(CGColor(gray: 0.95, alpha: 0.7))
            context.fill(CGRect(x: 0, y: height - glass, width: width, height: glass))
        }
        if plain > 0 {
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 0, y: height - plain, width: width, height: plain))
        }
        if banner > 0 {
            context.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: 1))
            context.fill(CGRect(x: 0, y: height - banner, width: width, height: banner))
            for line in 0..<max(1, banner / 24) {
                Self.words(context, line: 90_000 + line, y: height - banner + 8 + line * 24, columns: 0..<width)
            }
        }
    }
}

/// Exact comparison of images, with a message that names the first row that differs.
@MainActor
func assertSamePixels(_ actual: CGImage, _ expected: CGImage, rows: Range<Int>, columns: Range<Int>? = nil,
                      tolerance: Int = 0, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let a = ScrollFrameAnalyzer.frame(for: actual), let b = ScrollFrameAnalyzer.frame(for: expected) else {
        return XCTFail("no pixels \(message)", file: file, line: line)
    }
    guard rows.upperBound <= actual.height, rows.upperBound <= expected.height, rows.lowerBound >= 0 else {
        return XCTFail("rows \(rows) outside \(actual.height) or \(expected.height) \(message)", file: file, line: line)
    }
    let columns = columns ?? 0..<min(actual.width, expected.width)
    for y in rows {
        for x in columns {
            guard let i = a.offset(x: x, y: y), let j = b.offset(x: x, y: y) else {
                return XCTFail("(\(x), \(y)) is outside \(message)", file: file, line: line)
            }
            let difference = max(abs(Int(a.bytes[i + a.redOffset]) - Int(b.bytes[j + b.redOffset])),
                                 abs(Int(a.bytes[i + a.greenOffset]) - Int(b.bytes[j + b.greenOffset])),
                                 abs(Int(a.bytes[i + a.blueOffset]) - Int(b.bytes[j + b.blueOffset])))
            guard difference <= tolerance else {
                return XCTFail("differs by \(difference) at (\(x), \(y)) \(message)", file: file, line: line)
            }
        }
    }
}
