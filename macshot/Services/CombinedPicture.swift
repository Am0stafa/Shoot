import Cocoa

/// Several captures in one picture: side by side, one below the other, or in a grid.
///
/// They keep the size they had on the screen. The picture has as many pixels per point as the
/// sharpest of them, so none loses any, and the others are enlarged to match.
nonisolated struct CombinedPicture: Equatable, Sendable {

    enum Arrangement: Int, CaseIterable, Sendable {
        case sideBySide = 0
        case stacked = 1
        case grid = 2
    }

    /// What the layout needs to know about a capture.
    struct Part: Equatable, Sendable {
        /// In pixels.
        let size: PictureSize
        /// Pixels per point.
        let density: CGFloat
    }

    /// Where the captures go, in pixels.
    struct Layout: Equatable, Sendable {
        let size: PictureSize
        /// From the bottom left, in the order of the captures.
        let places: [CGRect]
        /// Pixels per point.
        let density: CGFloat

        /// In points.
        var pointSize: CGSize { CGSize(width: CGFloat(size.width) / density, height: CGFloat(size.height) / density) }

        /// Whether macshot can save the picture, also with a margin of so many points around it.
        func isSavable(margin: CGFloat = 0) -> Bool {
            let margin = margin * density * 2
            return (CGFloat(size.width) + margin) * (CGFloat(size.height) + margin)
                <= CGFloat(SavedCaptureValidation.maximumImagePixels)
        }

        /// The same with fewer pixels, for a preview: at most `side` in width and height.
        func reduced(to side: Int) -> Layout {
            let factor = CGFloat(side) / CGFloat(size.longSide)
            guard factor < 1 else { return self }
            func reduced(_ length: CGFloat) -> CGFloat { (length * factor).rounded() }
            return Layout(size: PictureSize(width: max(1, Int(reduced(CGFloat(size.width)))),
                                            height: max(1, Int(reduced(CGFloat(size.height))))),
                          places: places.map {
                              CGRect(x: reduced($0.minX), y: reduced($0.minY),
                                     width: max(1, reduced($0.width)), height: max(1, reduced($0.height)))
                          }, density: density * factor)
        }
    }

    var arrangement = Arrangement.sideBySide
    /// Between two captures, in points.
    var spacing: CGFloat = 16
    /// Around all of them, in points.
    var margin: CGFloat = 0
    /// Side by side all become as high as the lowest one, otherwise as wide as the narrowest.
    /// Never larger: enlarged text is blurred.
    var matchesSizes = false

    func layout(of parts: [Part]) -> Layout? {
        guard let density = parts.map(\.density).max(), density > 0 else { return nil }
        var sizes = parts.map { part in
            CGSize(width: max(1, (CGFloat(part.size.width) * density / part.density).rounded()),
                   height: max(1, (CGFloat(part.size.height) * density / part.density).rounded()))
        }
        if matchesSizes, arrangement == .sideBySide {
            let height = sizes.map(\.height).min() ?? 1
            sizes = sizes.map { CGSize(width: max(1, ($0.width * height / $0.height).rounded()), height: height) }
        } else if matchesSizes {
            let width = sizes.map(\.width).min() ?? 1
            sizes = sizes.map { CGSize(width: width, height: max(1, ($0.height * width / $0.width).rounded())) }
        }

        // A row and a column are grids too.
        let columns: Int
        switch arrangement {
        case .sideBySide: columns = sizes.count
        case .stacked: columns = 1
        case .grid: columns = Int(Double(sizes.count).squareRoot().rounded(.up))
        }
        let indices = sizes.indices
        let gap = (spacing * density).rounded(), edge = (margin * density).rounded()
        func offsets(_ lengths: [CGFloat]) -> (starts: [CGFloat], end: CGFloat) {
            var starts: [CGFloat] = [], next = edge
            for length in lengths {
                starts.append(next)
                next += length + gap
            }
            return (starts, next - gap + edge)
        }
        let (lefts, width) = offsets((0..<columns).map { column in
            indices.filter { $0 % columns == column }.map { sizes[$0].width }.max() ?? 0
        })
        let (tops, height) = offsets((0...(sizes.count - 1) / columns).map { row in
            indices.filter { $0 / columns == row }.map { sizes[$0].height }.max() ?? 0
        })
        return Layout(size: PictureSize(width: Int(width), height: Int(height)), places: indices.map {
            CGRect(x: lefts[$0 % columns], y: height - tops[$0 / columns] - sizes[$0].height,
                   width: sizes[$0].width, height: sizes[$0].height)
        }, density: density)
    }

    /// The captures at their places. `pixels` is asked for one after the other: only one of them
    /// has to be in memory. Nil when one is missing or there isn't enough memory.
    static func render(_ layout: Layout, cornerRadius: CGFloat = 0, color: CGColor? = nil, in space: CGColorSpace,
                       pixels: (Int) -> CGImage?) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: layout.size.width, height: layout.size.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let color {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: layout.size.width, height: layout.size.height))
        }
        for (index, place) in layout.places.enumerated() {
            let isDrawn = autoreleasepool { () -> Bool in
                guard let original = pixels(index) else { return false }
                let size = PictureSize(width: Int(place.width), height: Int(place.height))
                // Twice or three times as many pixels: every one of the original stays as sharp.
                let isMultiple = size.width % original.width == 0 && size.height % original.height == 0
                guard let picture = isMultiple ? original : PictureResampler.resample(original, to: size)?.makeImage()
                else { return false }
                context.saveGState()
                let corner = min(cornerRadius * layout.density, place.width / 2, place.height / 2)
                if corner > 0 {
                    context.addPath(CGPath(roundedRect: place, cornerWidth: corner, cornerHeight: corner, transform: nil))
                    context.clip()
                }
                context.interpolationQuality = .none
                context.draw(picture, in: place)
                context.restoreGState()
                return true
            }
            guard isDrawn else { return nil }
        }
        return context.makeImage()
    }

    /// The color space for pictures in `spaces`: their own when it is the same for all.
    static func commonSpace(of spaces: [CGColorSpace]) -> CGColorSpace {
        if let first = spaces.first, spaces.allSatisfy({ CFEqual($0, first) }) { return first }
        let isWide = spaces.contains(where: \.isWideGamutRGB)
        return CGColorSpace(name: isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }
}
