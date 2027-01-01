import Cocoa
import CoreText

/// A picture as a PDF of one page, as large as the picture is on the screen.
///
/// The pixels go in as they are. The text recognized in them lies over them, invisible, so that it
/// can be selected, copied and searched for. It is read from the very pixels that are written:
/// what an output covers, cuts off or makes too small to read is not in the file.
nonisolated enum PDFImage {

    /// A word of a recognized line, or the whole line.
    struct Word: Sendable, Equatable {
        let text: String
        /// On the page: from its bottom left corner, and 1 is its whole width or height.
        let place: CGRect
        var endsLine = false
    }

    /// Acrobat shows nothing beyond this on a page, and a scroll capture can be longer. Its page is
    /// smaller then, with all of its pixels.
    static let longestSide: CGFloat = 14_400

    static func data(_ picture: CGImage, dpi: Double, words: [Word] = []) -> Data? {
        let size = CGSize(width: Double(picture.width) * 72 / dpi, height: Double(picture.height) * 72 / dpi)
        let factor = min(1, longestSide / max(size.width, size.height))
        var page = CGRect(x: 0, y: 0, width: size.width * factor, height: size.height * factor)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            return nil
        }
        context.beginPDFPage(nil)
        context.draw(whiteWhereNothingIsSeen(picture), in: page)
        context.setTextDrawingMode(.invisible)
        for word in words { draw(word, on: page.size, in: context) }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// A PDF keeps colors and alpha apart, and some readers mix the colors of neighboring pixels
    /// without asking for their alpha. Black, as it is in a bitmap, was a dark line around a hole.
    private static func whiteWhereNothingIsSeen(_ picture: CGImage) -> CGImage {
        guard picture.bitsPerComponent == 8, ImageEncoder.isSeeThrough(picture),
              let context = PictureResampler.bitmap(PictureSize(width: picture.width, height: picture.height), like: picture),
              let space = context.colorSpace, let data = context.data else { return picture }
        context.interpolationQuality = .none
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        let bytes = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * context.height)
        ImageEncoder.unpremultiplyRGBA(bytes)
        for alpha in stride(from: 3, to: bytes.count, by: 4) where bytes[alpha] == 0 {
            (bytes[alpha - 3], bytes[alpha - 2], bytes[alpha - 1]) = (255, 255, 255)
        }
        return CGDataProvider(data: Data(buffer: bytes) as CFData).flatMap {
            CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: context.bytesPerRow,
                    space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: $0, decode: nil,
                    shouldInterpolate: picture.shouldInterpolate, intent: picture.renderingIntent)
        } ?? picture
    }

    /// As wide and as high as the word in the picture, so that a selection lies over it.
    private static func draw(_ word: Word, on page: CGSize, in context: CGContext) {
        let place = word.place.applying(CGAffineTransform(scaleX: page.width, y: page.height))
        guard place.width > 0, place.height > 0 else { return }
        // Its ascent and descent together are its size. Other fonts stand in for other scripts.
        let font = CTFontCreateWithName("Helvetica" as CFString, place.height, nil)
        // Without a space in the file, some readers join the words of a line.
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: word.endsLine ? word.text : word.text + " ", attributes: [.init(kCTFontAttributeName as String): font]))
        let space = CTLineGetTrailingWhitespaceWidth(line), width = CTLineGetTypographicBounds(line, nil, nil, nil) - space
        guard width > 0, let runs = CTLineGetGlyphRuns(line) as? [CTRun], let first = runs.first else { return }
        let stretch = place.width / width
        // The space comes first in Arabic and Hebrew.
        let start = CTRunGetStatus(first).contains(.rightToLeft) ? place.minX - space * stretch : place.minX
        context.textMatrix = CGAffineTransform(scaleX: stretch, y: 1)
        context.textPosition = CGPoint(x: start, y: place.minY + CTFontGetDescent(font))
        for run in runs {
            // Emoji are pictures, which would be seen.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            if let font = attributes[kCTFontAttributeName], CTFontGetSymbolicTraits(font as! CTFont).contains(.traitColorGlyphs) { continue }
            CTRunDraw(run, context, CFRange())
        }
    }
}
