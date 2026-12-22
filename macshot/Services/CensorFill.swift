import CoreGraphics

/// Covers made from the colors around a censor. Not one of the pixels it covers
/// is read, and none that another redaction hides, so nobody can work out from
/// the result what was there: captures that differ only under redactions give
/// the same cover.
nonisolated enum CensorFill {

    /// What is around a censor and must not get into its cover.
    struct Surroundings: Equatable {
        /// Covered by other redactions: this cover would show their colors.
        var hidden: [CGRect] = []
        /// The part of the canvas that is in the picture. Nil when the censor isn't
        /// near its edge.
        var visible: CGRect?
        /// Pixels that were moved here or away: the picture isn't the image's own there.
        var moved: [Moved] = []
    }

    /// The colors at the censor's edges, fading into each other across it.
    static func erase(_ rect: CGRect, of image: CGImage, in bounds: CGRect,
                      surroundings: Surroundings = Surroundings()) -> CGImage? {
        guard let border = Border(around: rect, of: image, in: bounds, surroundings) else { return nil }
        return draw(border) { border.color(column: $0, row: $1) }
    }

    /// Tiles of about 8 points in the colors at the censor's edges, each a bit
    /// lighter or darker. The seed alone decides their pattern: a censor looks
    /// the same in every output and when its project is opened again.
    static func scramble(_ rect: CGRect, of image: CGImage, in bounds: CGRect, tile: CGFloat = 8, seed: UInt32,
                         surroundings: Surroundings = Surroundings()) -> CGImage? {
        guard let border = Border(around: rect, of: image, in: bounds, surroundings) else { return nil }
        let columns = tiles(along: rect.width, size: tile, pixels: border.width)
        let rows = tiles(along: rect.height, size: tile, pixels: border.height)
        let colors = (0..<rows * columns).map { index -> Border.Color in
            let (row, column) = index.quotientAndRemainder(dividingBy: columns)
            let color = border.color(column: (2 * column + 1) * border.width / (2 * columns),
                                     row: (2 * row + 1) * border.height / (2 * rows))
            return color + shade(on: color, column: column, row: row, seed: seed)
        }
        return draw(border) { column, row in
            colors[row * rows / border.height * columns + column * columns / border.width]
        }
    }

    /// The part of `image` that Pixelate and Blur are made from: the pixels around
    /// `rect` that are in the picture, with everything hidden erased. They spread
    /// what they are made from, and would bring back what others hide.
    static func source(for rect: CGRect, of image: CGImage, in bounds: CGRect,
                       surroundings: Surroundings) -> AutoRedactor.Region? {
        // A rounding error must not let in a pixel from outside the picture.
        let visible = (surroundings.visible ?? bounds).insetBy(dx: 1e-6, dy: 1e-6)
        let area = rect.insetBy(dx: -4, dy: -4).intersection(visible)
        guard !area.isEmpty, let part = AutoRedactor.Region(image: image, rect: bounds).cropped(to: area) else { return nil }
        let hidden = surroundings.hidden.map { $0.intersection(part.rect) }.filter { !$0.isEmpty }
        if hidden.isEmpty { return part }
        guard let context = CGContext(data: nil, width: part.image.width, height: part.image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: image.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(part.image, in: CGRect(x: 0, y: 0, width: part.image.width, height: part.image.height))
        context.scaleBy(x: CGFloat(part.image.width) / part.rect.width, y: CGFloat(part.image.height) / part.rect.height)
        context.translateBy(x: -part.rect.minX, y: -part.rect.minY)
        for area in hidden {
            guard let cover = erase(area, of: image, in: bounds, surroundings: surroundings) else { return nil }
            context.draw(cover, in: context.wholePixels(touchedBy: area))
        }
        return context.makeImage().map { AutoRedactor.Region(image: $0, rect: part.rect) }
    }

    /// At least two where there is room, so a narrow censor doesn't look solid.
    private static func tiles(along length: CGFloat, size: CGFloat, pixels: Int) -> Int {
        min(pixels, max(length >= size * 1.25 ? 2 : 1, Int((length / size).rounded())))
    }

    /// How much lighter a tile is than its surroundings, or darker if those are
    /// light: hardly for one in four, clearly for the others.
    private static func shade(on color: Border.Color, column: Int, row: Int, seed: UInt32) -> Border.Color {
        // SplitMix64's mixer, over the tile's place.
        var bits = (UInt64(seed) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(row) &* 0xBF58_476D_1CE4_E5B9)
            ^ (UInt64(column) &* 0x94D0_49BB_1331_11EB) ^ 0xD6E8_FEB8_6659_FD93
        bits = (bits ^ (bits >> 30)) &* 0xBF58_476D_1CE4_E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D0_49BB_1331_11EB
        bits ^= bits >> 31
        let random = SIMD3<Float>(Float(bits & 0xFFFF), Float((bits >> 16) & 0xFFFF), Float((bits >> 32) & 0xFFFF)) / 65535
        let strength = random.x < 0.28 ? 0.025 + 0.060 * random.y : 0.090 + 0.300 * random.y
        let luminance = (color * Border.Color(0.2126, 0.7152, 0.0722)).sum()
        return Border.Color(repeating: (luminance >= 0.48 ? -strength : strength) + 0.04 * (random.z - 0.5))
    }

    /// An image of the covered pixels. It has no alpha channel, so there is
    /// nothing the original could show through.
    private static func draw(_ border: Border, color: (_ column: Int, _ row: Int) -> Border.Color) -> CGImage? {
        guard let context = CGContext(data: nil, width: border.width, height: border.height, bitsPerComponent: 8,
                                      bytesPerRow: border.width * 4, space: border.colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              var pixel = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for row in 0..<border.height {
            for column in 0..<border.width {
                let value = (color(column, row) * 255).rounded(.toNearestOrAwayFromZero)
                    .clamped(lowerBound: .zero, upperBound: .init(repeating: 255))
                pixel[0] = UInt8(value.x)
                pixel[1] = UInt8(value.y)
                pixel[2] = UInt8(value.z)
                pixel[3] = 255
                pixel += 4
            }
        }
        return context.makeImage()
    }

    /// `rect` grown to whole pixels. The slack is for a rectangle that ends
    /// between two pixels but for a rounding error.
    static func wholePixels(_ rect: CGRect) -> CGRect {
        let slack = 1e-6
        let minX = (rect.minX + slack).rounded(.down), minY = (rect.minY + slack).rounded(.down)
        return CGRect(x: minX, y: minY,
                      width: max(1, (rect.maxX - slack).rounded(.up) - minX),
                      height: max(1, (rect.maxY - slack).rounded(.up) - minY))
    }
}

/// The colors right outside a rectangle of an image.
private nonisolated struct Border {
    typealias Color = SIMD3<Float>

    /// The covered pixels: every one that the rectangle touches.
    let width: Int, height: Int
    let colorSpace: CGColorSpace
    /// One color per covered row, from the top. Nil where the picture ends.
    private let left: [Color?], right: [Color?]
    /// One color per covered column, from the left.
    private let top: [Color?], bottom: [Color?]
    private let average: Color

    /// How far out the colors are averaged, in pixels.
    private static let depth: CGFloat = 3

    /// The pixels that may be read: those in `area` which nothing hides.
    private struct Source {
        let image: CGImage
        let area: CGRect
        let hidden: [CGRect]
    }

    init?(around rect: CGRect, of image: CGImage, in bounds: CGRect, _ surroundings: CensorFill.Surroundings) {
        guard bounds.width > 0, bounds.height > 0, rect.width > 0, rect.height > 0 else { return nil }
        let scaleX = CGFloat(image.width) / bounds.width, scaleY = CGFloat(image.height) / bounds.height
        func pixels(_ rect: CGRect) -> CGRect {
            CensorFill.wholePixels(CGRect(x: (rect.minX - bounds.minX) * scaleX, y: (bounds.maxY - rect.maxY) * scaleY,
                                          width: rect.width * scaleX, height: rect.height * scaleY))
        }
        let covered = pixels(rect)
        guard covered.width.isFinite, covered.height.isFinite, covered.width * covered.height < 2.5e8 else { return nil }
        width = Int(covered.width)
        height = Int(covered.height)
        colorSpace = image.rgbaContextColorSpace

        var area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        if let visible = surroundings.visible { area = area.intersection(pixels(visible)) }
        let hidden = surroundings.hidden.map { pixels($0).intersection(area) }.filter { !$0.isEmpty }
        let source = Source(image: image, area: area, hidden: hidden)
        let sides = Self.sides(of: covered, in: source)
        (left, right, top, bottom) = sides
        var colors = (left + right + top + bottom).compactMap { $0 }
        // With other redactions on every side, the closest colors are beyond them.
        var outer = covered
        while colors.isEmpty {
            let around = outer.insetBy(dx: -Self.depth, dy: -Self.depth)
            let larger = hidden.filter { $0.intersects(around) }.reduce(outer) { $0.union($1) }
            guard larger != outer else { break }
            outer = larger
            let sides = Self.sides(of: outer, in: source)
            colors = (sides.left + sides.right + sides.top + sides.bottom).compactMap { $0 }
        }
        // A censor over the whole picture has no surroundings.
        average = colors.isEmpty ? Color(repeating: 0.5) : colors.reduce(.zero, +) / Float(colors.count)
    }

    private static func sides(of rect: CGRect, in source: Source)
        -> (left: [Color?], right: [Color?], top: [Color?], bottom: [Color?]) {
        (rows(of: rect.offsetBy(dx: -depth, dy: 0).with(width: depth), in: source),
         rows(of: rect.offsetBy(dx: rect.width, dy: 0).with(width: depth), in: source),
         columns(of: rect.offsetBy(dx: 0, dy: -depth).with(height: depth), in: source),
         columns(of: rect.offsetBy(dx: 0, dy: rect.height).with(height: depth), in: source))
    }

    /// The color here if those on the two sides, and those above and below,
    /// faded into each other. A side without a color, past the picture's edge or
    /// under another redaction, leaves it to the others.
    func color(column: Int, row: Int) -> Color {
        let across = Self.fade(left[row], right[row], Float(column) / Float(max(1, width - 1)))
        let down = Self.fade(top[column], bottom[column], Float(row) / Float(max(1, height - 1)))
        if let across, let down { return (across + down) / 2 }
        return across ?? down ?? average
    }

    private static func fade(_ start: Color?, _ end: Color?, _ position: Float) -> Color? {
        guard let start, let end else { return start ?? end }
        return start + (end - start) * position
    }

    private static func rows(of strip: CGRect, in source: Source) -> [Color?] {
        averages(of: strip, count: Int(strip.height), in: source) { $1 }
    }

    private static func columns(of strip: CGRect, in source: Source) -> [Color?] {
        averages(of: strip, count: Int(strip.width), in: source) { column, _ in column }
    }

    /// The average color of each line of `strip`. Only the strip is cut out of
    /// the image and drawn, pixel for pixel: nothing next to it can blend in.
    private static func averages(of strip: CGRect, count: Int, in source: Source,
                                 line: (_ column: Int, _ row: Int) -> Int) -> [Color?] {
        let inside = strip.intersection(source.area)
        guard inside.width >= 1, inside.height >= 1, let pixels = source.image.cropping(to: inside),
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                      bytesPerRow: pixels.width * 4, space: source.image.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return Array(repeating: nil, count: count) }
        context.interpolationQuality = .none
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))

        let hidden = source.hidden.map { $0.intersection(inside) }.filter { !$0.isEmpty }
        var sums = [SIMD4<Float>](repeating: .zero, count: count)
        let first = line(Int(inside.minX - strip.minX), Int(inside.minY - strip.minY))
        var pixel = data.assumingMemoryBound(to: UInt8.self)
        for row in 0..<pixels.height {
            for column in 0..<pixels.width {
                let place = CGPoint(x: inside.minX + CGFloat(column) + 0.5, y: inside.minY + CGFloat(row) + 0.5)
                if !hidden.contains(where: { $0.contains(place) }) {
                    sums[first + line(column, row)] += SIMD4(Float(pixel[0]), Float(pixel[1]), Float(pixel[2]), Float(pixel[3]))
                }
                pixel += 4
            }
        }
        // The colors are multiplied by their alpha, so a see-through pixel (a
        // window's shadow) counts for less and an empty one not at all.
        return sums.map { $0.w > 0 ? Color($0.x, $0.y, $0.z) / $0.w : nil }
    }
}

private nonisolated extension CGRect {
    func with(width: CGFloat? = nil, height: CGFloat? = nil) -> CGRect {
        CGRect(x: minX, y: minY, width: width ?? self.width, height: height ?? self.height)
    }
}

extension CGContext {
    /// `rect` grown to whole pixels of this context. A censor's edge rarely
    /// falls between two pixels, and one that is covered only in part keeps
    /// part of the original.
    nonisolated func wholePixels(touchedBy rect: CGRect) -> CGRect {
        let device = convertToDeviceSpace(rect)
        guard device.width.isFinite, device.height.isFinite, device.minX.isFinite, device.minY.isFinite else { return rect }
        return convertToUserSpace(CensorFill.wholePixels(device))
    }
}
