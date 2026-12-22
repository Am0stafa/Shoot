import CoreImage
import CoreText
import Foundation

/// Breaks a caption into lines and, when only so many may be on screen, into
/// pages that follow the speaker.
///
/// Everything here is measured on a canvas whose short side is 1080. Fonts are
/// spaced differently at different sizes, so a small preview would otherwise
/// break its lines at other words than the exported file.
nonisolated struct CaptionLayout {
    struct Line {
        let line: CTLine
        /// Its characters in the shown text, in UTF-16 units.
        let range: NSRange
        let width: CGFloat
    }

    static let reference: CGFloat = 1080
    /// How much of the canvas's width a caption may take up.
    private static let widest: CGFloat = 0.82
    private static let margin = reference * 0.05

    /// The text as it is shown, and the caption's words in it.
    let text: String
    let words: [NSRange]
    /// Smaller than the style's when the text wouldn't fit otherwise.
    let fontSize: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let lineHeight: CGFloat
    let lines: [Line]
    /// The lines that are on screen together.
    let pages: [Range<Int>]

    var padding: CGSize { Self.padding(fontSize) }
    private static func padding(_ fontSize: CGFloat) -> CGSize { CGSize(width: fontSize * 0.55, height: fontSize * 0.3) }

    /// - Parameter canvas: In the reference's units.
    init?(text: String, words: [NSRange], style: VideoCaptionStyle, canvas: CGSize) {
        (self.text, self.words) = style.letterCase.apply(to: text, words: words)
        guard !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, canvas.width > 40, canvas.height > 40 else { return nil }
        let wanted = CGFloat(style.fontSize)
        var size = wanted
        var best: Setting?
        // Each round makes the text a little smaller until it fits. Nobody types
        // a caption that needs more of them.
        for _ in 0..<60 {
            let setting = Setting(self.text, style: style, size: size, room: canvas.width * Self.widest - Self.padding(size).width * 2)
            best = setting
            // A word is never broken as long as it can still be read in one piece.
            if setting.widestWord > setting.room, size > wanted * 0.4 {
                size *= max(0.5, min(0.98, setting.room / setting.widestWord))
                continue
            }
            let needed = setting.count(within: setting.room)
            let shown = style.maxLines > 0 ? min(style.maxLines, needed) : needed
            guard CGFloat(shown) * setting.lineHeight + Self.padding(size).height * 2 > canvas.height - Self.margin * 2 else { break }
            size *= 0.94
        }
        guard let best else { return nil }
        fontSize = best.size
        ascent = best.ascent
        descent = best.descent
        lineHeight = best.lineHeight
        let needed = best.count(within: best.room)
        let isPaged = style.maxLines > 0 && needed > style.maxLines
        // Full pages, so that none is left with a word or two.
        let allowed = isPaged ? (needed + style.maxLines - 1) / style.maxLines * style.maxLines : needed
        lines = best.lines(within: best.narrowestRoom(for: allowed))
        guard !lines.isEmpty else { return nil }
        let count = lines.count, step = isPaged ? style.maxLines : count
        pages = stride(from: 0, to: count, by: step).map { $0..<min(count, $0 + step) }
    }

    /// The page a word is on; the first one before anything is said.
    func page(ofWord word: Int?) -> Int {
        guard let word, words.indices.contains(word) else { return 0 }
        return pages.firstIndex { page in NSMaxRange(lines[page.upperBound - 1].range) > words[word].location } ?? 0
    }

    /// The widest line of a page.
    func width(ofPage page: Int) -> CGFloat { lines[pages[page]].map(\.width).max() ?? 0 }

    /// The text at one size.
    private struct Setting {
        let size: CGFloat
        let room: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let lineHeight: CGFloat
        let widestWord: CGFloat
        private let typesetter: CTTypesetter
        private let length: Int

        init(_ text: String, style: VideoCaptionStyle, size: CGFloat, room: CGFloat) {
            self.size = size
            self.room = max(20, room)
            let font = CaptionFont.font(family: style.fontFamily, weight: style.weight, size: size)
            let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            typesetter = CTTypesetterCreateWithAttributedString(string)
            length = string.length
            // Letters the font doesn't have come from others, which can be taller.
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 0)), &ascent, &descent, &leading)
            self.ascent = max(ascent, CTFontGetAscent(font))
            self.descent = max(descent, CTFontGetDescent(font))
            // A pill needs a little room to the lines around it.
            lineHeight = (self.ascent + self.descent + max(leading, CTFontGetLeading(font))) * (style.highlight == .pill ? 1.1 : 1)
            let typesetter = typesetter
            widestWord = text.split(whereSeparator: \.isWhitespace)
                .filter { !$0.unicodeScalars.contains(where: CaptionWords.isUnspaced) }
                .map { chunk in
                    let range = NSRange(chunk.startIndex..<chunk.endIndex, in: text)
                    return CaptionLayout.width(of: CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length)))
                }.max() ?? 0
        }

        private func breaks(within room: CGFloat) -> [NSRange] {
            var ranges: [NSRange] = []
            var start = 0
            while start < length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(room)))
                ranges.append(NSRange(location: start, length: min(count, length - start)))
                start += count
            }
            return ranges
        }

        func count(within room: CGFloat) -> Int { breaks(within: room).count }

        /// How narrow the lines can get without needing more than `count`: then
        /// they are of similar length.
        func narrowestRoom(for count: Int) -> CGFloat {
            guard count > 1 else { return room }
            var low = min(room, widestWord), high = room
            guard self.count(within: low) > count else { return max(20, low) }
            for _ in 0..<14 {
                let middle = (low + high) / 2
                if self.count(within: middle) > count { low = middle } else { high = middle }
            }
            return high
        }

        func lines(within room: CGFloat) -> [Line] {
            breaks(within: room).map { range in
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
                return Line(line: line, range: range, width: CaptionLayout.width(of: line))
            }
        }
    }

    /// Without the space a line ends with.
    private static func width(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }
}

/// Fonts for captions. Looked up with Core Text, which may be called on the
/// render queue.
nonisolated enum CaptionFont {
    private nonisolated(unsafe) static let fonts = cache(of: CTFont.self)
    private nonisolated(unsafe) static let faces = cache(of: CTFontDescriptor.self)

    private static func cache<T: AnyObject>(of type: T.Type) -> NSCache<NSString, T> {
        let cache = NSCache<NSString, T>()
        cache.countLimit = 64
        return cache
    }

    static func font(family: String, weight: VideoCaptionWeight, size: CGFloat) -> CTFont {
        let face = "\(family)|\(weight.rawValue)", key = "\(face)|\(size)" as NSString
        if let font = fonts.object(forKey: key) { return font }
        let known = faces.object(forKey: face as NSString) ?? find(family, weight)
        if let known { faces.setObject(known, forKey: face as NSString) }
        let font = known.map { CTFontCreateWithFontDescriptor($0, size, nil) } ?? system(weight, size)
        fonts.setObject(font, forKey: key)
        return font
    }

    /// Whether a family is on this Mac. A look can come from another one.
    static func isInstalled(_ family: String) -> Bool {
        family == VideoCaptionStyle.systemFont || find(family, .regular) != nil
    }

    /// The upright, not condensed face of a family closest to a weight. Most
    /// families have only a few: a light weight then falls back to a lighter
    /// face and a bold one to a bolder face, as on web pages.
    private static func find(_ family: String, _ weight: VideoCaptionWeight) -> CTFontDescriptor? {
        guard family != VideoCaptionStyle.systemFont else { return nil }
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let faces = CTFontDescriptorCreateMatchingFontDescriptors(wanted, [kCTFontFamilyNameAttribute] as NSSet) as? [CTFontDescriptor] ?? []
        func distance(_ face: CTFontDescriptor) -> Double {
            let traits = CTFontDescriptorCopyAttribute(face, kCTFontTraitsAttribute) as? [CFString: Any] ?? [:]
            func value(_ key: CFString) -> Double { (traits[key] as? NSNumber)?.doubleValue ?? 0 }
            let isItalic = value(kCTFontSymbolicTrait).isFinite && Int(value(kCTFontSymbolicTrait)) & Int(CTFontSymbolicTraits.traitItalic.rawValue) != 0
            let difference = value(kCTFontWeightTrait) - weight.trait
            let isWrongWay = weight.trait < VideoCaptionWeight.semibold.trait ? difference > 0.02 : difference < -0.02
            return abs(difference) + (isWrongWay ? 2 : 0) + abs(value(kCTFontWidthTrait)) * 100 + (isItalic ? 100 : 0)
        }
        return faces.min { distance($0) < distance($1) }
    }

    private static func system(_ weight: VideoCaptionWeight, _ size: CGFloat) -> CTFont {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard weight != .regular else { return font }
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font),
            [kCTFontTraitsAttribute: [kCTFontWeightTrait: weight.trait]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}

/// Draws captions in every style but the plain one, which `OverlayTextCache`
/// draws as it always has.
nonisolated enum CaptionArtwork {
    final class Picture {
        let image: CIImage
        /// The caption without its shadow, in the image.
        let frame: CGRect

        init(image: CIImage, frame: CGRect) { self.image = image; self.frame = frame }
    }

    /// The caption as it is seen at `moment` on a canvas of `canvas` pixels.
    static func picture(of caption: VideoCaptionSegment, at moment: CaptionMoment, style: VideoCaptionStyle, canvas: CGSize) -> Picture? {
        let words = caption.timedWords
        guard let (layout, scale) = layout(of: caption, words: words, style: style, canvas: canvas) else { return nil }
        // A page stays up until the first word of the next one is said.
        let page = layout.page(ofWord: words.lastIndex { $0.start <= moment && $0.start < $0.end })
        let lit = style.highlight == .none ? nil : CaptionWords.lit(at: moment, in: words)
        let key = Key(caption.text, words: words, style: style, canvas: canvas, page: page, lit: lit)
        if let picture = pictures.object(forKey: key) { return picture }
        guard let picture = draw(layout, page: page, lit: lit, style: style, scale: scale) else { return nil }
        pictures.setObject(picture, forKey: key, cost: Int(picture.image.extent.width * picture.image.extent.height) * 4)
        return picture
    }

    /// Whether the style's font size leaves room for every word and line.
    static func fits(_ caption: VideoCaptionSegment, style: VideoCaptionStyle, canvas: CGSize) -> Bool {
        layout(of: caption, words: [], style: style, canvas: canvas).map { $0.layout.fontSize >= CGFloat(style.fontSize) } ?? true
    }

    static func layout(of caption: VideoCaptionSegment, words: [VideoCaptionWord], style: VideoCaptionStyle,
                       canvas: CGSize) -> (layout: CaptionLayout, scale: CGFloat)? {
        let scale = min(canvas.width, canvas.height) / CaptionLayout.reference
        guard scale > 0, scale.isFinite else { return nil }
        // The same for every size of the same shape, though the pixels of a small
        // preview round its shape a little.
        func measure(_ side: CGFloat) -> CGFloat { (side / scale / 8).rounded() * 8 }
        let room = CGSize(width: measure(canvas.width), height: measure(canvas.height))
        let key = Key(caption.text, words: words, style: style, canvas: room)
        if let known = layouts.object(forKey: key) { return (known.layout, scale) }
        guard let layout = CaptionLayout(text: caption.text, words: words.map(\.range), style: style, canvas: room) else { return nil }
        layouts.setObject(Layout(layout), forKey: key)
        return (layout, scale)
    }

    /// Where a caption's frame goes on the canvas, in whole pixels so that its
    /// edges stay sharp, and never past the canvas's edges.
    static func origin(for size: CGSize, style: VideoCaptionStyle, canvas: CGSize) -> CGPoint {
        let margin = min(canvas.width, canvas.height) * 0.05
        let anchor = style.position.anchor
        let x = margin + (canvas.width - size.width - 2 * margin) * anchor.x
        let top = margin + (canvas.height - size.height - 2 * margin) * anchor.y + canvas.height * CGFloat(style.offset)
        let edge = margin * 0.3
        let inside = min(max(top, edge), max(edge, canvas.height - size.height - edge))
        return CGPoint(x: x.rounded(), y: (canvas.height - inside - size.height).rounded())
    }

    // MARK: Kept

    /// What a layout or a picture is known by.
    private final class Key: NSObject {
        private struct Parts: Hashable {
            let text: String
            let words: [NSRange]
            let style: VideoCaptionStyle
            let canvas: CGSize
            let page: Int?
            let lit: Int?
        }
        private let parts: Parts

        init(_ text: String, words: [VideoCaptionWord], style: VideoCaptionStyle, canvas: CGSize, page: Int? = nil, lit: Int? = nil) {
            // Where it goes doesn't change how it looks.
            var look = style
            (look.position, look.offset) = (.bottomCenter, 0)
            parts = Parts(text: text, words: words.map(\.range), style: look, canvas: canvas, page: page, lit: lit)
        }

        override var hash: Int { parts.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.parts == parts }
    }

    private final class Layout {
        let layout: CaptionLayout
        init(_ layout: CaptionLayout) { self.layout = layout }
    }

    /// Each word that lights up makes a picture of its own.
    private nonisolated(unsafe) static let pictures: NSCache<Key, Picture> = {
        let cache = NSCache<Key, Picture>()
        cache.countLimit = 256
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// Finding where the lines break takes longer than drawing them.
    private nonisolated(unsafe) static let layouts: NSCache<Key, Layout> = {
        let cache = NSCache<Key, Layout>()
        cache.countLimit = 64
        return cache
    }()

    // MARK: Drawing

    private static func draw(_ layout: CaptionLayout, page: Int, lit: Int?, style: VideoCaptionStyle, scale: CGFloat) -> Picture? {
        let size = layout.fontSize, padding = layout.padding
        let lines = layout.lines[layout.pages[page]]
        let block = CGSize(width: layout.width(ofPage: page), height: CGFloat(lines.count) * layout.lineHeight)
        // Room around the caption for its shadow, a thick outline and a pill.
        let bleed = size * 0.4
        func pixels(_ value: CGFloat) -> CGFloat { ceil(value * scale) }
        let frame = CGRect(x: pixels(bleed), y: pixels(bleed), width: pixels(block.width + 2 * padding.width),
                           height: pixels(block.height + 2 * padding.height))
        let width = Int(frame.width + 2 * frame.minX), height = Int(frame.height + 2 * frame.minY)
        guard width > 0, height > 0, width < 16384, height < 16384, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if style.background {
            let radius = min(size * 0.35 * scale, frame.height / 2)
            context.addPath(CGPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(style.boxColor.cgColor)
            context.fillPath()
        } else {
            // Keeps light text readable on a light picture. One shadow for all
            // of it, or the pill would get one from its own word.
            context.setShadow(offset: CGSize(width: 0, height: -size * 0.05 * scale), blur: size * 0.25 * scale,
                              color: CGColor(gray: 0, alpha: 0.85))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        // The text is centered on the pixels, whatever the rounding left over.
        context.translateBy(x: frame.midX, y: frame.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: block.height / 2)
        let range = lit.flatMap { layout.words.indices.contains($0) ? layout.words[$0] : nil }
        let inset = (layout.lineHeight - layout.ascent - layout.descent) / 2
        let glyphs = lines.enumerated().map { index, line in
            Glyphs(of: line, x: -line.width / 2, baseline: -CGFloat(index) * layout.lineHeight - inset - layout.ascent, lit: range)
        }
        if style.highlight == .pill {
            context.setFillColor(style.highlightColor.cgColor)
            for line in glyphs {
                guard let span = line.lit else { continue }
                let pill = CGRect(x: span.lowerBound - size * 0.14, y: line.baseline - layout.descent,
                                  width: span.upperBound - span.lowerBound + size * 0.28, height: layout.ascent + layout.descent)
                let radius = min(size * 0.22, pill.width / 2, pill.height / 2)
                context.addPath(CGPath(roundedRect: pill, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
        }
        if style.outline > 0 {
            context.setTextDrawingMode(.stroke)
            context.setLineJoin(.round)
            // Half of it lies under the letters.
            context.setLineWidth(size * CGFloat(style.outline) * 2)
            context.setStrokeColor(style.outlineColor.cgColor)
            for line in glyphs { line.draw(in: context, isStroke: true) { _ in true } }
        }
        context.setTextDrawingMode(.fill)
        context.setFillColor(style.color.cgColor)
        for line in glyphs { line.draw(in: context) { !$0 } }
        if range != nil {
            context.setFillColor((style.highlight == .pill ? style.highlightColor.readable : style.highlightColor).cgColor)
            for line in glyphs { line.draw(in: context) { $0 } }
        }
        context.endTransparencyLayer()
        guard let image = context.makeImage() else { return nil }
        return Picture(image: CIImage(cgImage: image), frame: frame)
    }

    /// The glyphs of a line, told apart into those of the lit word and the rest.
    private struct Glyphs {
        private struct Run {
            let font: CTFont
            let matrix: CGAffineTransform
            let glyphs: [CGGlyph]
            let positions: [CGPoint]
            let isLit: [Bool]
        }

        private var runs: [Run] = []
        private let x: CGFloat
        let baseline: CGFloat
        /// From where to where the lit word reaches.
        private(set) var lit: ClosedRange<CGFloat>?

        init(of line: CaptionLayout.Line, x: CGFloat, baseline: CGFloat, lit range: NSRange?) {
            self.x = x
            self.baseline = baseline
            for run in CTLineGetGlyphRuns(line.line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0, let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { continue }
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var advances = [CGSize](repeating: .zero, count: count)
                var indices = [CFIndex](repeating: 0, count: count)
                let all = CFRange(location: 0, length: 0)
                CTRunGetGlyphs(run, all, &glyphs)
                CTRunGetPositions(run, all, &positions)
                CTRunGetAdvances(run, all, &advances)
                CTRunGetStringIndices(run, all, &indices)
                let isLit = indices.map { index in range.map { NSLocationInRange(index, $0) } ?? false }
                for index in 0..<count where isLit[index] {
                    let from = x + positions[index].x, to = from + advances[index].width
                    lit = min(lit?.lowerBound ?? from, from)...max(lit?.upperBound ?? to, to)
                }
                runs.append(Run(font: font as! CTFont, matrix: CTRunGetTextMatrix(run), glyphs: glyphs, positions: positions, isLit: isLit))
            }
        }

        func draw(in context: CGContext, isStroke: Bool = false, _ isWanted: (Bool) -> Bool) {
            for run in runs {
                // Emoji bring their colors and have no outline.
                if isStroke, CTFontGetSymbolicTraits(run.font).contains(.traitColorGlyphs) { continue }
                let wanted = run.glyphs.indices.filter { isWanted(run.isLit[$0]) }
                guard !wanted.isEmpty else { continue }
                context.saveGState()
                context.translateBy(x: x, y: baseline)
                context.textMatrix = run.matrix
                CTFontDrawGlyphs(run.font, wanted.map { run.glyphs[$0] }, wanted.map { run.positions[$0] }, wanted.count, context)
                context.restoreGState()
            }
        }
    }
}

private nonisolated extension VideoRGBA {
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    /// Black or white, whichever reads better on this color.
    var readable: VideoRGBA {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        // Where the contrast to both is the same.
        return luminance > 0.179 ? .black : .white
    }
}
