import CoreImage
import CoreText
import Foundation

/// The text of a title card, laid out for the size it is rendered at: a bold
/// title over a lighter subtitle, centred, wrapped into lines of similar
/// length and made smaller until all of it fits.
nonisolated enum VideoInsertCardText {
    struct Spec: Hashable, Sendable {
        var title: String
        var subtitle: String
        var color: VideoRGBA
        /// Canvas in pixels.
        var width: Int
        var height: Int
    }

    /// Text may use this much of the canvas in each direction.
    private static let share: CGFloat = 0.82
    /// Sizes on a canvas whose short side is 1080.
    private static let titleSize: CGFloat = 96, subtitleSize: CGFloat = 42, gap: CGFloat = 30

    private final class Box: Sendable {
        let image: CIImage?
        init(_ image: CIImage?) { self.image = image }
    }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 24
        cache.totalCostLimit = 128 << 20
        return cache
    }()

    /// Nil for a card without text.
    static func image(_ spec: Spec) -> CIImage? {
        let c = spec.color
        let key = "\(spec.width)x\(spec.height)|\(c.r),\(c.g),\(c.b),\(c.a)|\(spec.title.utf16.count)|\(spec.title)|\(spec.subtitle)" as NSString
        if let cached = cache.object(forKey: key) { return cached.image }
        let image = render(spec)
        cache.setObject(Box(image), forKey: key, cost: Int((image?.extent.width ?? 0) * (image?.extent.height ?? 0) * 4))
        return image
    }

    // MARK: Layout

    struct Block {
        let frame: CTFrame
        let size: CGSize
        let lines: Int
    }

    private static func render(_ spec: Spec) -> CIImage? {
        let title = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = spec.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !subtitle.isEmpty, spec.width > 8, spec.height > 8 else { return nil }
        let box = CGSize(width: CGFloat(spec.width) * share, height: CGFloat(spec.height) * share)
        let unit = CGFloat(min(spec.width, spec.height)) / 1080
        var scale: CGFloat = 1
        var blocks: [Block] = []
        var spacing: CGFloat = 0
        // About one point of a title per step, down to a size where even a
        // whole paragraph fits.
        for _ in 0..<60 {
            blocks = [(title, titleSize, true), (subtitle, subtitleSize, false)].compactMap { text, size, isTitle in
                block(text, size: size * unit * scale, isTitle: isTitle, color: spec.color, width: box.width)
            }
            spacing = blocks.count > 1 ? gap * unit * scale : 0
            let height = blocks.reduce(spacing) { $0 + $1.size.height }
            let fits = height <= box.height
                && widestWord(title, size: titleSize * unit * scale, isTitle: true) <= box.width
                && widestWord(subtitle, size: subtitleSize * unit * scale, isTitle: false) <= box.width
            if fits { break }
            scale *= 0.95
        }
        guard !blocks.isEmpty else { return nil }

        // Room for the parts of letters that reach past their line.
        let bleed = ceil(12 * unit)
        let width = Int(ceil(blocks.map(\.size.width).max() ?? 0) + 2 * bleed)
        let height = Int(ceil(blocks.reduce(spacing) { $0 + $1.size.height }) + 2 * bleed)
        guard width > 0, height > 0, width < 16384, height < 16384, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setShouldSmoothFonts(false)
        var top = CGFloat(height) - bleed
        for block in blocks {
            context.saveGState()
            // Each block was laid out in a frame of its own size at the origin.
            context.translateBy(x: ((CGFloat(width) - block.size.width) / 2).rounded(), y: (top - block.size.height).rounded())
            CTFrameDraw(block.frame, context)
            context.restoreGState()
            top -= block.size.height + spacing
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    private static func font(size: CGFloat, isTitle: Bool) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard isTitle else { return base }
        let traits: [CFString: Any] = [kCTFontWeightTrait: 0.4]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base),
                                                                  [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    private static func attributed(_ text: String, size: CGFloat, isTitle: Bool, color: VideoRGBA) -> CFAttributedString? {
        var alignment = CTTextAlignment.center
        var spacing = size * (isTitle ? 0.04 : 0.16)
        let paragraph = withUnsafeBytes(of: &alignment) { alignment in
            withUnsafeBytes(of: &spacing) { spacing in
                let settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: alignment.count, value: alignment.baseAddress!),
                    CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: spacing.count, value: spacing.baseAddress!),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        let shade = CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: color.a * (isTitle ? 1 : 0.75))
        return CFAttributedStringCreate(nil, text as CFString, [
            kCTFontAttributeName: font(size: size, isTitle: isTitle),
            kCTForegroundColorAttributeName: shade,
            kCTParagraphStyleAttributeName: paragraph,
        ] as CFDictionary)
    }

    static func block(_ text: String, size: CGFloat, isTitle: Bool, color: VideoRGBA, width: CGFloat) -> Block? {
        guard !text.isEmpty, size > 0.5, width > 1, let string = attributed(text, size: size, isTitle: isTitle, color: color) else { return nil }
        let setter = CTFramesetterCreateWithAttributedString(string)
        func frame(_ width: CGFloat) -> Block? {
            let fitted = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                CGSize(width: width, height: .greatestFiniteMagnitude), nil)
            let size = CGSize(width: ceil(min(width, fitted.width)) + 2, height: ceil(fitted.height) + 1)
            guard size.width > 0, size.height > 0 else { return nil }
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
                                                 CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
            return Block(frame: frame, size: size, lines: CFArrayGetCount(CTFrameGetLines(frame)))
        }
        guard let widest = frame(width), widest.lines > 1 else { return frame(width) }
        // The narrowest width that needs no more lines: "…for the new / team"
        // becomes two lines of similar length.
        var best = widest
        var low = max(widestWord(text, size: size, isTitle: isTitle), width * 0.3), high = width
        for _ in 0..<8 where high - low > size * 0.1 {
            let middle = (low + high) / 2
            if let candidate = frame(middle), candidate.lines <= widest.lines { best = candidate; high = middle } else { low = middle }
        }
        return best
    }

    /// Width of the longest word, which must fit on a line of its own.
    private static func widestWord(_ text: String, size: CGFloat, isTitle: Bool) -> CGFloat {
        var widest: CGFloat = 0
        // Knows the words of languages written without spaces, too.
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            guard let word, let string = attributed(word, size: size, isTitle: isTitle, color: .white) else { return }
            widest = max(widest, CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil))
        }
        return ceil(widest)
    }
}
