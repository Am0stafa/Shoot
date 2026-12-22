import CoreGraphics

/// Covers made from the colors around a censor. Not one of the pixels it covers
/// is read, so nobody can work out from the result what was there: captures
/// that differ only under the censor give the same cover.
nonisolated enum CensorFill {

    /// The colors at the censor's edges, fading into each other across it.
    static func erase(_ rect: CGRect, of image: CGImage, in bounds: CGRect) -> CGImage? {
        guard let border = Border(around: rect, of: image, in: bounds) else { return nil }
        return draw(border) { border.color(column: $0, row: $1) }
    }

    /// Tiles of about 8 points in the colors at the censor's edges, each a bit
    /// lighter or darker. The seed alone decides their pattern: a censor looks
    /// the same in every output and when its project is opened again.
    static func scramble(_ rect: CGRect, of image: CGImage, in bounds: CGRect, seed: UInt32) -> CGImage? {
        guard let border = Border(around: rect, of: image, in: bounds) else { return nil }
        let columns = tiles(along: rect.width, pixels: border.width)
        let rows = tiles(along: rect.height, pixels: border.height)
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

    /// At least two where there is room, so a narrow censor doesn't look solid.
    private static func tiles(along length: CGFloat, pixels: Int) -> Int {
        min(pixels, max(length >= 10 ? 2 : 1, Int((length / 8).rounded())))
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
    /// One color per covered row, from the top. Nil where the image ends.
    private let left: [Color?], right: [Color?]
    /// One color per covered column, from the left.
    private let top: [Color?], bottom: [Color?]
    private let average: Color

    /// How far out the colors are averaged, in pixels.
    private static let depth: CGFloat = 3

    init?(around rect: CGRect, of image: CGImage, in bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0, rect.width > 0, rect.height > 0 else { return nil }
        let scaleX = CGFloat(image.width) / bounds.width, scaleY = CGFloat(image.height) / bounds.height
        let covered = CensorFill.wholePixels(CGRect(x: (rect.minX - bounds.minX) * scaleX,
                                                    y: (bounds.maxY - rect.maxY) * scaleY,
                                                    width: rect.width * scaleX, height: rect.height * scaleY))
        guard covered.width.isFinite, covered.height.isFinite, covered.width * covered.height < 2.5e8 else { return nil }
        width = Int(covered.width)
        height = Int(covered.height)
        colorSpace = image.rgbaContextColorSpace

        let depth = Self.depth
        left = Self.rows(of: covered.offsetBy(dx: -depth, dy: 0).with(width: depth), in: image)
        right = Self.rows(of: covered.offsetBy(dx: covered.width, dy: 0).with(width: depth), in: image)
        top = Self.columns(of: covered.offsetBy(dx: 0, dy: -depth).with(height: depth), in: image)
        bottom = Self.columns(of: covered.offsetBy(dx: 0, dy: covered.height).with(height: depth), in: image)
        let colors = (left + right + top + bottom).compactMap { $0 }
        // A censor over the whole image has no surroundings.
        average = colors.isEmpty ? Color(repeating: 0.5) : colors.reduce(.zero, +) / Float(colors.count)
    }

    /// The color here if those on the two sides, and those above and below,
    /// faded into each other. A side past the image's edge leaves it to the others.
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

    private static func rows(of strip: CGRect, in image: CGImage) -> [Color?] {
        averages(of: strip, count: Int(strip.height), in: image) { $1 }
    }

    private static func columns(of strip: CGRect, in image: CGImage) -> [Color?] {
        averages(of: strip, count: Int(strip.width), in: image) { column, _ in column }
    }

    /// The average color of each line of `strip`. Only the strip is cut out of
    /// the image and drawn, pixel for pixel: nothing next to it can blend in.
    private static func averages(of strip: CGRect, count: Int, in image: CGImage,
                                 line: (_ column: Int, _ row: Int) -> Int) -> [Color?] {
        let inside = strip.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard inside.width >= 1, inside.height >= 1, let pixels = image.cropping(to: inside),
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                      bytesPerRow: pixels.width * 4, space: image.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return Array(repeating: nil, count: count) }
        context.interpolationQuality = .none
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))

        var sums = [SIMD4<Float>](repeating: .zero, count: count)
        let first = line(Int(inside.minX - strip.minX), Int(inside.minY - strip.minY))
        var pixel = data.assumingMemoryBound(to: UInt8.self)
        for row in 0..<pixels.height {
            for column in 0..<pixels.width {
                sums[first + line(column, row)] += SIMD4(Float(pixel[0]), Float(pixel[1]), Float(pixel[2]), Float(pixel[3]))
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
