import CoreGraphics

/// What a window showed when the screen was frozen, in the shape of its own
/// capture. The frozen screen has the content the user saw. Only the window's
/// own capture tells where its corners are clear and how its shadow falls.
nonisolated struct FrozenContent {
    private let capture: CGImage
    private let hasShadow: Bool
    private let scale: CGFloat
    private let outline: WindowOutline
    /// The frozen screen under the window's frame.
    private let screen: CGImage
    /// The window's frame in the overlay's view, and in the capture's bitmap
    /// (whole pixels from the bottom left).
    private let viewFrame: CGRect
    private let frame: CGRect

    /// Nil when the two don't fit pixel on pixel: the window reaches off the
    /// display, isn't on its pixel grid, or was captured at another scale or
    /// size. Nil as well when its corners can't be told.
    init?(of capture: ScreenCaptureManager.WindowCapture, frame viewFrame: CGRect,
          in overlay: SnappedWindowCompositor.Overlay) {
        let scale = capture.scale, bounds = overlay.bounds
        func pixels(_ length: CGFloat) -> Int? {
            let pixels = length * scale
            return abs(pixels - pixels.rounded()) < 0.01 ? Int(pixels.rounded()) : nil
        }
        guard let frozen = overlay.frozenScreen, bounds.contains(viewFrame),
              pixels(bounds.width) == frozen.width, pixels(bounds.height) == frozen.height,
              let left = pixels(viewFrame.minX - bounds.minX), let top = pixels(bounds.maxY - viewFrame.maxY),
              let width = pixels(viewFrame.width), let height = pixels(viewFrame.height),
              let screen = frozen.cropping(to: CGRect(x: left, y: top, width: width, height: height))
        else { return nil }
        let insets = capture.shadowInsets.scaled(by: scale)
        let frame = WindowOutline.frame(in: capture.image, shadowInsets: insets)
        guard frame.size == CGSize(width: width, height: height),
              let outline = WindowOutline(of: capture.image, shadowInsets: insets)
        else { return nil }
        self.capture = capture.image
        self.hasShadow = !insets.isZero
        self.scale = scale
        self.outline = outline
        self.screen = screen
        self.viewFrame = viewFrame
        self.frame = frame
    }

    /// Whether the desktop shows in the window. Some have a gap or a hole, like
    /// the one between a simulated phone and its title bar. Every second pixel
    /// is enough: a gap is at least a point wide.
    var hasClearParts: Bool {
        WindowShadowGeometry.withAlpha(of: capture) { alpha, bytesPerRow -> Bool? in
            // The window's shadow falls into a gap, but is never as dense as
            // `windowMask` asks for. Without one, even a window that is nearly
            // clear is told from nothing at all.
            let least: UInt8 = hasShadow ? 192 : 8
            return outline.inside.contains { rect in
                stride(from: Int(rect.minY), to: Int(rect.maxY), by: 2).contains { y in
                    let row = alpha + (capture.height - 1 - y) * bytesPerRow
                    return stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2).contains { row[$0] < least }
                }
            }
        } ?? true
    }

    // MARK: - Is it the window that shows?

    /// Whether the frozen screen shows this window in `rect` (view coordinates)
    /// and nothing on it: the same pixels, plus at most what can shine through
    /// where the window is see-through.
    func showsOnlyTheWindow(in rect: CGRect) -> Bool {
        let area = CGRect(x: frame.minX + (rect.minX - viewFrame.minX) * scale,
                          y: frame.minY + (rect.minY - viewFrame.minY) * scale,
                          width: rect.width * scale, height: rect.height * scale).integral.intersection(frame)
        // In bands: a window on it usually shows in the first one.
        return stride(from: area.minY, to: area.maxY, by: 256).allSatisfy {
            looksTheSame(in: area.intersection(CGRect(x: area.minX, y: $0, width: area.width, height: 256)))
        }
    }

    /// The two captures may differ in their color space, and a shadow this
    /// faint can't be seen.
    private static let tolerance = 8

    private func looksTheSame(in area: CGRect) -> Bool {
        let space = screen.rgbaContextColorSpace
        guard let own = Self.bitmap(of: capture, area: area, in: space),
              let shown = Self.bitmap(of: screen, area: area.offsetBy(dx: -frame.minX, dy: -frame.minY), in: space),
              let ownBytes = own.data?.assumingMemoryBound(to: UInt8.self),
              let shownBytes = shown.data?.assumingMemoryBound(to: UInt8.self)
        else { return false }
        // One pixel for every point: a window shows more than a hairline.
        let step = max(1, Int(scale))
        return withExtendedLifetime((own, shown)) {
            outline.inside.allSatisfy { rect in
                let part = rect.intersection(area)
                guard !part.isEmpty else { return true }
                return stride(from: Int(area.maxY - part.maxY), to: Int(area.maxY - part.minY), by: step).allSatisfy { row in
                    let ownRow = ownBytes + row * own.bytesPerRow, shownRow = shownBytes + row * shown.bytesPerRow
                    return stride(from: Int(part.minX - area.minX) * 4, to: Int(part.maxX - area.minX) * 4, by: 4 * step)
                        .allSatisfy { Self.isSame(ownRow + $0, shownRow + $0) }
                }
            }
        }
    }

    private static func isSame(_ own: UnsafePointer<UInt8>, _ shown: UnsafePointer<UInt8>) -> Bool {
        let light = 255 - Int(own[3])
        // More than half clear, anything could be on it.
        guard light < 128 else { return false }
        return (0..<3).allSatisfy {
            let added = Int(shown[$0]) - Int(own[$0])
            return added >= -tolerance && added <= light + tolerance
        }
    }

    /// `area` of an image, from its bottom left, as RGBA.
    private static func bitmap(of image: CGImage, area: CGRect, in space: CGColorSpace) -> CGContext? {
        guard let part = image.cropping(to: CGRect(x: area.minX, y: CGFloat(image.height) - area.maxY,
                                                   width: area.width, height: area.height)),
              let context = CGContext(
                data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        return context
    }

    // MARK: - The picture

    /// The frozen screen inside the window's outline, `own` around it: the
    /// window's capture, or that with its sheets and menus on it.
    func picture(around own: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: capture.width, height: capture.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: screen.rgbaContextColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        for (image, rect, area) in [(own, CGRect(x: 0, y: 0, width: own.width, height: own.height), outline.outside),
                                    (screen, frame, outline.inside)] {
            context.saveGState()
            context.clip(to: area)
            context.draw(image, in: rect)
            context.restoreGState()
        }
        return context.makeImage()
    }
}
