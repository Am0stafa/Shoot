import CoreGraphics

/// The size of a picture in pixels, and the others it can be given: always in the same
/// proportions, down to one pixel and no larger than what macshot can save.
nonisolated struct PictureSize: Equatable, Sendable {
    let width: Int
    let height: Int

    /// Long sides of common screens: 4K, 1440p, Full HD and 720p.
    static let commonLongSides = [3840, 2560, 1920, 1280]

    /// The common ones that make this picture smaller.
    var smallerLongSides: [Int] { Self.commonLongSides.filter { $0 < longSide } }

    var longSide: Int { max(width, height) }

    func scaled(toWidth pixels: Int) -> PictureSize? {
        scaled(by: Double(pixels) / Double(width), width: pixels)
    }

    func scaled(toHeight pixels: Int) -> PictureSize? {
        scaled(by: Double(pixels) / Double(height), height: pixels)
    }

    func scaled(toLongSide pixels: Int) -> PictureSize? {
        width >= height ? scaled(toWidth: pixels) : scaled(toHeight: pixels)
    }

    func scaled(toPercent percent: Double) -> PictureSize? { scaled(by: percent / 100) }

    /// How large this is beside `original`, from the side that rounding changed least.
    func percent(of original: PictureSize) -> Double {
        original.width >= original.height
            ? Double(width) / Double(original.width) * 100
            : Double(height) / Double(original.height) * 100
    }

    /// `width` or `height` is the side that was asked for: it is met to the pixel.
    private func scaled(by factor: Double, width: Int? = nil, height: Int? = nil) -> PictureSize? {
        guard factor.isFinite, factor > 0 else { return nil }
        let columns = width.map(Double.init) ?? max(1, (Double(self.width) * factor).rounded())
        let rows = height.map(Double.init) ?? max(1, (Double(self.height) * factor).rounded())
        // A picture can be larger than the limit already. It can still be made smaller.
        let limit = max(Double(SavedCaptureValidation.maximumImagePixels), Double(self.width) * Double(self.height))
        guard columns * rows <= limit, columns <= limit, rows <= limit else { return nil }
        return PictureSize(width: Int(columns), height: Int(rows))
    }
}
